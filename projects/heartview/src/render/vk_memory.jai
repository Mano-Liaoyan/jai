// GPU memory: big device-local blocks for mesh data, host-visible buffers for per-frame
// data, staging of uploads, and frees deferred until the GPU is done with a range.
//
// Each block is one VkDeviceMemory with one VkBuffer (vertex | index | transfer dst) over
// all of it; meshes are ranges inside it. Ranges come from a first-fit free list with
// coalescing (a bump allocator that can also take space back, so editing a mesh every
// frame doesn't eat the block).

BLOCK_SIZE      :: 32 * 1024 * 1024;
RANGE_ALIGNMENT :: 256;

Gpu_Range :: struct {
    offset: u64;
    size:   u64;
}

Gpu_Block :: struct {
    memory: VkDeviceMemory;
    buffer: VkBuffer;
    size:   u64;
    free:   [..] Gpu_Range;   // sorted by offset, never adjacent
}

Gpu_Alloc :: struct {
    block:  s32 = -1;
    offset: u64;
    size:   u64;
}

Deferred_Free :: struct {
    alloc:         Gpu_Alloc;
    retire_serial: u64;       // free once the frame with this serial has completed
}

Host_Buffer :: struct {
    buffer:   VkBuffer;
    memory:   VkDeviceMemory;
    mapped:   *void;
    capacity: u64;
}

Gpu_Image :: struct {
    image:  VkImage;
    memory: VkDeviceMemory;
    view:   VkImageView;
}

gfx_alloc :: (size: u64) -> Gpu_Alloc, bool {
    size = align_up(max(size, 1), RANGE_ALIGNMENT);

    for * block, block_index: gfx.blocks {
        for range, range_index: block.free {
            if range.size < size continue;
            result := Gpu_Alloc.{block = cast(s32) block_index, offset = range.offset, size = size};
            if range.size == size {
                array_ordered_remove_by_index(*block.free, range_index);
            } else {
                block.free[range_index].offset += size;
                block.free[range_index].size   -= size;
            }
            return result, true;
        }
    }

    // No room: add a block (bigger than usual if this one allocation needs it).
    block_size := max(cast(u64) BLOCK_SIZE, align_up(size, 1024 * 1024));
    block: Gpu_Block;
    block.size = block_size;

    buffer_info: VkBufferCreateInfo;
    buffer_info.size        = block_size;
    buffer_info.usage       = .VERTEX_BUFFER_BIT | .INDEX_BUFFER_BIT | .TRANSFER_DST_BIT;
    buffer_info.sharingMode = .EXCLUSIVE;
    if vkCreateBuffer(gfx.device, *buffer_info, null, *block.buffer) != .SUCCESS return .{}, false;

    requirements: VkMemoryRequirements;
    vkGetBufferMemoryRequirements(gfx.device, block.buffer, *requirements);
    type_index, found := gfx_find_memory_type(requirements.memoryTypeBits, .DEVICE_LOCAL_BIT);
    if !found {
        vkDestroyBuffer(gfx.device, block.buffer, null);
        return .{}, false;
    }
    alloc_info: VkMemoryAllocateInfo;
    alloc_info.allocationSize  = requirements.size;
    alloc_info.memoryTypeIndex = type_index;
    if vkAllocateMemory(gfx.device, *alloc_info, null, *block.memory) != .SUCCESS {
        vkDestroyBuffer(gfx.device, block.buffer, null);
        return .{}, false;
    }
    vkBindBufferMemory(gfx.device, block.buffer, block.memory, 0);

    if size < block_size array_add(*block.free, .{offset = size, size = block_size - size});
    array_add(*gfx.blocks, block);
    return .{block = cast(s32) (gfx.blocks.count - 1), offset = 0, size = size}, true;
}

gfx_free_now :: (alloc: Gpu_Alloc) {
    if alloc.block < 0 || alloc.size == 0 return;
    block := *gfx.blocks[alloc.block];

    // Insert in offset order, then merge with the neighbours.
    insert_at := block.free.count;
    for block.free if it.offset > alloc.offset { insert_at = it_index; break; }
    array_insert_at(*block.free, .{alloc.offset, alloc.size}, insert_at);

    if insert_at + 1 < block.free.count {
        a := *block.free[insert_at];
        b := block.free[insert_at + 1];
        if a.offset + a.size == b.offset {
            a.size += b.size;
            array_ordered_remove_by_index(*block.free, insert_at + 1);
        }
    }
    if insert_at > 0 {
        a := *block.free[insert_at - 1];
        b := block.free[insert_at];
        if a.offset + a.size == b.offset {
            a.size += b.size;
            array_ordered_remove_by_index(*block.free, insert_at);
        }
    }
}

// Frees the range once every frame that may use it (including the one being recorded
// now, which may also carry its upload) has completed on the GPU.
gfx_defer_free :: (alloc: Gpu_Alloc) {
    if alloc.block < 0 return;
    array_add(*gfx.deferred_frees, .{alloc, gfx.submit_serial});
}

gfx_process_deferred_frees :: () {
    i := 0;
    while i < gfx.deferred_frees.count {
        it := gfx.deferred_frees[i];
        if it.retire_serial <= gfx.completed_serial {
            gfx_free_now(it.alloc);
            array_unordered_remove_by_index(*gfx.deferred_frees, i);
        } else {
            i += 1;
        }
    }
}

gfx_destroy_all_mesh_memory :: () {
    for * gfx.blocks {
        vkDestroyBuffer(gfx.device, it.buffer, null);
        vkFreeMemory(gfx.device, it.memory, null);
        array_reset(*it.free);
    }
    array_reset(*gfx.blocks);
    array_reset(*gfx.deferred_frees);
    array_reset(*gfx.pending_meshes);
}

// Copies every mesh's pending bytes into this frame's staging buffer (its previous use
// has completed: begin_frame waited on the fence) and records the buffer copies.
gfx_record_pending_uploads :: (frame: *Frame_Resources, cmd: VkCommandBuffer) {
    if !gfx.pending_meshes.count return;

    total: u64;
    for gfx.pending_meshes {
        slot := *gfx.meshes[it];
        if slot.has_pending total += align_up(cast(u64) slot.pending_data.count, 16);
    }
    if total && !gfx_host_buffer_ensure(*frame.staging, total, .TRANSFER_SRC_BIT) {
        log_error("Could not allocate % bytes of staging memory; retrying next frame.", total);
        return;
    }

    offset: u64;
    for gfx.pending_meshes {
        slot := *gfx.meshes[it];
        if !slot.has_pending continue;
        slot.has_pending = false;
        if !slot.alive || slot.alloc.block < 0 continue;

        size := cast(u64) slot.pending_data.count;
        memcpy(frame.staging.mapped + offset, slot.pending_data.data, cast(s64) size);
        region := VkBufferCopy.{srcOffset = offset, dstOffset = slot.alloc.offset, size = size};
        vkCmdCopyBuffer(cmd, frame.staging.buffer, gfx.blocks[slot.alloc.block].buffer, 1, *region);
        offset += align_up(size, 16);
        slot.pending_data.count = 0;   // keep the capacity for the next update
    }
    gfx.pending_meshes.count = 0;
    if !offset return;

    barrier: VkMemoryBarrier;
    barrier.srcAccessMask = .TRANSFER_WRITE_BIT;
    barrier.dstAccessMask = .VERTEX_ATTRIBUTE_READ_BIT | .INDEX_READ_BIT;
    vkCmdPipelineBarrier(cmd, .TRANSFER_BIT, .VERTEX_INPUT_BIT, 0, 1, *barrier, 0, null, 0, null);
}

gfx_find_memory_type :: (type_bits: u32, wanted: VkMemoryPropertyFlags) -> u32, bool {
    for i: 0..gfx.memory_props.memoryTypeCount - 1 {
        if !(type_bits & (1 << i)) continue;
        if (gfx.memory_props.memoryTypes[i].propertyFlags & wanted) == wanted return i, true;
    }
    return 0, false;
}

// Makes sure the host-visible, persistently mapped buffer holds at least 'size' bytes.
// The caller guarantees the GPU no longer uses the old buffer (its frame's fence passed).
gfx_host_buffer_ensure :: (b: *Host_Buffer, size: u64, usage: VkBufferUsageFlags) -> bool {
    if b.buffer && b.capacity >= size return true;
    gfx_host_buffer_destroy(b);

    capacity := max(align_up(size + size / 2, 4096), 64 * 1024);   // grow with slack
    buffer_info: VkBufferCreateInfo;
    buffer_info.size        = capacity;
    buffer_info.usage       = usage;
    buffer_info.sharingMode = .EXCLUSIVE;
    if vkCreateBuffer(gfx.device, *buffer_info, null, *b.buffer) != .SUCCESS return false;

    requirements: VkMemoryRequirements;
    vkGetBufferMemoryRequirements(gfx.device, b.buffer, *requirements);
    type_index, found := gfx_find_memory_type(requirements.memoryTypeBits, .HOST_VISIBLE_BIT | .HOST_COHERENT_BIT);
    if !found {
        gfx_host_buffer_destroy(b);
        return false;
    }
    alloc_info: VkMemoryAllocateInfo;
    alloc_info.allocationSize  = requirements.size;
    alloc_info.memoryTypeIndex = type_index;
    if vkAllocateMemory(gfx.device, *alloc_info, null, *b.memory) != .SUCCESS {
        gfx_host_buffer_destroy(b);
        return false;
    }
    vkBindBufferMemory(gfx.device, b.buffer, b.memory, 0);
    if vkMapMemory(gfx.device, b.memory, 0, VK_WHOLE_SIZE, 0, *b.mapped) != .SUCCESS {
        gfx_host_buffer_destroy(b);
        return false;
    }
    b.capacity = capacity;
    return true;
}

gfx_host_buffer_destroy :: (b: *Host_Buffer) {
    if b.buffer vkDestroyBuffer(gfx.device, b.buffer, null);
    if b.memory vkFreeMemory(gfx.device, b.memory, null);   // unmaps implicitly
    b.* = .{};
}

gfx_create_image :: (img: *Gpu_Image, width: u32, height: u32, format: VkFormat, samples: VkSampleCountFlagBits,
                     usage: VkImageUsageFlags, aspect: VkImageAspectFlags, transient := false) -> bool {
    info: VkImageCreateInfo;
    info.imageType     = ._2D;
    info.format        = format;
    info.extent        = .{width, height, 1};
    info.mipLevels     = 1;
    info.arrayLayers   = 1;
    info.samples       = samples;
    info.tiling        = .OPTIMAL;
    info.usage         = usage;
    info.sharingMode   = .EXCLUSIVE;
    info.initialLayout = .UNDEFINED;
    if vkCreateImage(gfx.device, *info, null, *img.image) != .SUCCESS return false;

    requirements: VkMemoryRequirements;
    vkGetImageMemoryRequirements(gfx.device, img.image, *requirements);
    type_index, found := gfx_find_memory_type(requirements.memoryTypeBits, .DEVICE_LOCAL_BIT | .LAZILY_ALLOCATED_BIT);
    if !transient || !found {
        type_index, found = gfx_find_memory_type(requirements.memoryTypeBits, .DEVICE_LOCAL_BIT);
    }
    if !found return false;

    alloc_info: VkMemoryAllocateInfo;
    alloc_info.allocationSize  = requirements.size;
    alloc_info.memoryTypeIndex = type_index;
    if vkAllocateMemory(gfx.device, *alloc_info, null, *img.memory) != .SUCCESS return false;
    vkBindImageMemory(gfx.device, img.image, img.memory, 0);

    view_info: VkImageViewCreateInfo;
    view_info.image    = img.image;
    view_info.viewType = ._2D;
    view_info.format   = format;
    view_info.subresourceRange = .{aspectMask = aspect, levelCount = 1, layerCount = 1};
    if vkCreateImageView(gfx.device, *view_info, null, *img.view) != .SUCCESS return false;
    return true;
}

gfx_destroy_image :: (img: *Gpu_Image) {
    if img.view   vkDestroyImageView(gfx.device, img.view, null);
    if img.image  vkDestroyImage(gfx.device, img.image, null);
    if img.memory vkFreeMemory(gfx.device, img.memory, null);
    img.* = .{};
}

// An image for sampling, filled with `bytes` (tightly packed rows) through a staging
// buffer; waits for the upload. False if anything failed (img is then empty).
gfx_create_texture :: (img: *Gpu_Image, width: u32, height: u32, format: VkFormat, bytes: *u8, count: s64) -> bool {
    if !gfx_create_image(img, width, height, format, ._1_BIT, .SAMPLED_BIT | .TRANSFER_DST_BIT, .COLOR_BIT) {
        gfx_destroy_image(img);
        return false;
    }
    staging: Host_Buffer;
    if !gfx_host_buffer_ensure(*staging, cast(u64) count, .TRANSFER_SRC_BIT) {
        gfx_destroy_image(img);
        return false;
    }
    memcpy(staging.mapped, bytes, count);

    cmd := gfx_begin_one_shot();
    range := VkImageSubresourceRange.{aspectMask = .COLOR_BIT, levelCount = 1, layerCount = 1};

    to_transfer: VkImageMemoryBarrier;
    to_transfer.dstAccessMask       = .TRANSFER_WRITE_BIT;
    to_transfer.oldLayout           = .UNDEFINED;
    to_transfer.newLayout           = .TRANSFER_DST_OPTIMAL;
    to_transfer.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    to_transfer.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    to_transfer.image               = img.image;
    to_transfer.subresourceRange    = range;
    vkCmdPipelineBarrier(cmd, .TOP_OF_PIPE_BIT, .TRANSFER_BIT, 0, 0, null, 0, null, 1, *to_transfer);

    region: VkBufferImageCopy;
    region.imageSubresource = .{aspectMask = .COLOR_BIT, layerCount = 1};
    region.imageExtent      = .{width, height, 1};
    vkCmdCopyBufferToImage(cmd, staging.buffer, img.image, .TRANSFER_DST_OPTIMAL, 1, *region);

    to_shader := to_transfer;
    to_shader.srcAccessMask = .TRANSFER_WRITE_BIT;
    to_shader.dstAccessMask = .SHADER_READ_BIT;
    to_shader.oldLayout     = .TRANSFER_DST_OPTIMAL;
    to_shader.newLayout     = .SHADER_READ_ONLY_OPTIMAL;
    vkCmdPipelineBarrier(cmd, .TRANSFER_BIT, .FRAGMENT_SHADER_BIT, 0, 0, null, 0, null, 1, *to_shader);
    uploaded := gfx_end_one_shot(cmd);
    gfx_host_buffer_destroy(*staging);
    if !uploaded {
        gfx_destroy_image(img);
        return false;
    }
    return true;
}

// For init-time work (texture uploads): record, submit and wait.
gfx_begin_one_shot :: () -> VkCommandBuffer {
    alloc_info: VkCommandBufferAllocateInfo;
    alloc_info.commandPool        = gfx.command_pool;
    alloc_info.level              = .PRIMARY;
    alloc_info.commandBufferCount = 1;
    cmd: VkCommandBuffer;
    vkAllocateCommandBuffers(gfx.device, *alloc_info, *cmd);

    begin_info: VkCommandBufferBeginInfo;
    begin_info.flags = .ONE_TIME_SUBMIT_BIT;
    vkBeginCommandBuffer(cmd, *begin_info);
    return cmd;
}

// True when the commands were submitted and have completed.
gfx_end_one_shot :: (cmd: VkCommandBuffer) -> bool {
    vkEndCommandBuffer(cmd);
    submit: VkSubmitInfo;
    submit.commandBufferCount = 1;
    submit.pCommandBuffers    = *cmd;
    ok := vkQueueSubmit(gfx.queue, 1, *submit, null) == .SUCCESS;
    ok  = vkQueueWaitIdle(gfx.queue) == .SUCCESS && ok;
    vkFreeCommandBuffers(gfx.device, gfx.command_pool, 1, *cmd);
    return ok;
}

#scope_file

#import "Vulkan";
