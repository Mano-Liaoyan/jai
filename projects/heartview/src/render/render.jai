// heartview renderer: the only code that touches Vulkan or the ImGui renderer backend.
// Public API: docs/design.md §4 "Renderer API". Details: §9.
//
// Usage from main (one frame):
//     update_window_events();                 // Input module
//     for get_window_resizes() renderer_resize(it.width, it.height);
//     imgui_new_frame(dt);                    // feeds this frame's Input events to ImGui
//     ... build ImGui UI; use imgui_wants_mouse()/imgui_wants_keyboard() to gate 3D input ...
//     if begin_frame(view, clear) {           // false while minimized: skip drawing
//         draw_mesh(...); draw_lines(...);
//         end_frame();                        // ImGui is rendered on top, then present
//     }
//
// Conventions:
//   - Frame_View.proj is an OpenGL-style projection (Math's make_projection_matrix with the
//     default depth_range_01 = false: y up, depth -1..1). The renderer applies the Vulkan
//     clip-space fix-up itself, so picking code can unproject with the same matrix.
//   - Frame_View.light_dir points from the surface toward the light (world space).
//   - Colors are written to a UNORM swapchain as-is (no sRGB conversion), so vertex colors,
//     tints and ImGui colors appear on screen with exactly the values given.
//
// This file pulls in the rest of src/render/.

#load "vk_device.jai";
#load "vk_memory.jai";
#load "pipelines.jai";
#load "imgui_impl.jai";

// The ImGui bindings, shared with the UI code (src/ui/). Don't declare another
// "ImGui :: #import" elsewhere in the program; use this one.
ImGui :: #import "ImGui";

Mesh_Handle :: struct { index: u32; generation: u32; }   // zero value is "no mesh"
Material    :: enum u8 { OPAQUE; TRANSLUCENT; }   // translucent: alpha blend, no depth write, drawn after opaque, back faces first then front faces
Frame_View  :: struct { view: Matrix4; proj: Matrix4; camera_pos: Vector3; light_dir: Vector3; }

renderer_init :: (window: Window_Type, width: s32, height: s32) -> ok: bool, error: string {
    if gfx.initialized return true, "";

    gfx.window         = window;
    gfx.wanted_width   = width;
    gfx.wanted_height  = height;

    ok, error := gfx_create_instance();
    if !ok return false, error;
    ok, error = gfx_create_surface(window);
    if !ok return false, error;
    ok, error = gfx_pick_device();
    if !ok return false, error;
    ok, error = gfx_create_device();
    if !ok return false, error;
    ok, error = gfx_create_render_pass();
    if !ok return false, error;
    ok, error = gfx_create_frame_resources();
    if !ok return false, error;
    ok, error = gfx_create_pipelines();
    if !ok return false, error;
    ok, error = gfx_imgui_init();
    if !ok return false, error;

    status := gfx_create_swapchain();
    if status == .FAILED return false, "Could not create the Vulkan swapchain.";
    // .MINIMIZED is fine: begin_frame retries until the window has a size.

    gfx.initialized = true;
    return true, "";
}

renderer_shutdown :: () {
    if !gfx.device {
        gfx_destroy_instance();
        return;
    }
    vkDeviceWaitIdle(gfx.device);

    gfx_imgui_shutdown();
    gfx_destroy_swapchain(destroy_handle = true);
    gfx_destroy_pipelines();
    gfx_destroy_frame_resources();
    gfx_destroy_all_mesh_memory();
    if gfx.render_pass vkDestroyRenderPass(gfx.device, gfx.render_pass, null);
    vkDestroyDevice(gfx.device, null);
    gfx.device = null;
    gfx_destroy_instance();

    for * gfx.meshes array_reset(*it.pending_data);
    array_reset(*gfx.meshes);
    array_reset(*gfx.free_mesh_slots);
    array_reset(*gfx.opaque_draws);
    array_reset(*gfx.translucent_draws);
    array_reset(*gfx.line_vertices);
    gfx.initialized = false;
}

renderer_resize :: (width: s32, height: s32) {
    if width == gfx.wanted_width && height == gfx.wanted_height && !gfx.swapchain_dirty return;
    gfx.wanted_width    = width;
    gfx.wanted_height   = height;
    gfx.swapchain_dirty = true;
}

mesh_upload :: (m: *Mesh_Data) -> Mesh_Handle {
    if !gfx.initialized return .{};

    slot_index: u32;
    if gfx.free_mesh_slots.count {
        slot_index = pop(*gfx.free_mesh_slots);
    } else {
        slot_index = cast(u32) gfx.meshes.count;
        slot := array_add(*gfx.meshes);
        slot.generation = 1;
    }

    slot := *gfx.meshes[slot_index];
    slot.alive = true;
    gfx_mesh_write(slot_index, m);
    return .{index = slot_index, generation = slot.generation};
}

mesh_update :: (h: Mesh_Handle, m: *Mesh_Data) {
    if !gfx_mesh_slot(h) return;
    gfx_mesh_write(h.index, m);
}

mesh_free :: (h: Mesh_Handle) {
    slot := gfx_mesh_slot(h);
    if !slot return;
    gfx_release_alloc(slot);
    array_reset(*slot.pending_data);
    slot.* = .{generation = slot.generation + 1};
    array_add(*gfx.free_mesh_slots, h.index);
}

begin_frame :: (fv: Frame_View, clear: Vector4) -> bool {
    if !gfx.initialized return false;
    if gfx.in_frame {
        log_error("begin_frame called twice without end_frame.");
        return false;
    }
    gfx.stats.fence_wait_ms, gfx.stats.acquire_ms, gfx.stats.record_ms, gfx.stats.submit_ms, gfx.stats.present_ms = 0, 0, 0, 0, 0;
    gfx.stats.gpu_ms = -1;
    if IsIconic(gfx.window) return false;   // minimized

    t0 := seconds_since_init();
    if gfx.swapchain_dirty || !gfx.swapchain {
        status := gfx_recreate_swapchain();
        if status != .OK return false;
    }

    frame := *gfx.frames[gfx.frame_slot];
    t1 := seconds_since_init();
    vkWaitForFences(gfx.device, 1, *frame.fence, VK_TRUE, U64_MAX);
    t2 := seconds_since_init();
    if frame.submitted_serial > gfx.completed_serial gfx.completed_serial = frame.submitted_serial;
    gfx_process_deferred_frees();
    gfx_read_timestamps(frame);

    image_index: u32;
    result := vkAcquireNextImageKHR(gfx.device, gfx.swapchain, U64_MAX, frame.image_available, null, *image_index);
    if result == .ERROR_OUT_OF_DATE_KHR {
        gfx.swapchain_dirty = true;
        if gfx_recreate_swapchain() != .OK return false;
        result = vkAcquireNextImageKHR(gfx.device, gfx.swapchain, U64_MAX, frame.image_available, null, *image_index);
    }
    if result == .SUBOPTIMAL_KHR {
        gfx.swapchain_dirty = true;   // still usable this frame; recreate next frame
    } else if result != .SUCCESS {
        gfx.swapchain_dirty = true;
        return false;
    }

    vkResetFences(gfx.device, 1, *frame.fence);
    t3 := seconds_since_init();
    gfx.stats.fence_wait_ms = cast(float) ((t2 - t1) * 1000);
    gfx.stats.acquire_ms    = cast(float) ((t3 - t2 + t1 - t0) * 1000);

    gfx.image_index = image_index;
    gfx.view        = fv;
    gfx.clear_color = clear;
    gfx.in_frame    = true;
    gfx.opaque_draws.count      = 0;
    gfx.translucent_draws.count = 0;
    gfx.line_vertices.count     = 0;
    return true;
}

draw_mesh :: (h: Mesh_Handle, model: Matrix4, tint: Vector4, material: Material) {
    if !gfx.in_frame return;
    slot := gfx_mesh_slot(h);
    if !slot || slot.index_count == 0 return;

    item: Draw_Item;
    item.mesh  = h.index;
    item.model = model;
    item.tint  = tint;
    if material == .TRANSLUCENT {
        center := Vector3.{model._14, model._24, model._34};
        item.sort_key = length(center - gfx.view.camera_pos);
        array_add(*gfx.translucent_draws, item);
    } else {
        array_add(*gfx.opaque_draws, item);
    }
}

draw_lines :: (points: [] Vector3, color: Vector4) {
    if !gfx.in_frame return;
    count := points.count & ~1;   // line list: pairs of points
    for i: 0..count-1 {
        array_add(*gfx.line_vertices, .{points[i], color});
    }
}

end_frame :: () {
    if !gfx.in_frame return;
    gfx.in_frame = false;

    t0 := seconds_since_init();
    frame := *gfx.frames[gfx.frame_slot];
    cmd   := frame.cmd;

    // Frame constants.
    {
        data: Frame_Ubo;
        data.view       = gfx.view.view;
        data.proj       = VULKAN_CLIP_FIX * gfx.view.proj;
        data.camera_pos = gfx.view.camera_pos;
        data.time       = cast(float) seconds_since_init();
        data.light_dir  = gfx.view.light_dir;
        memcpy(frame.ubo.mapped, *data, size_of(Frame_Ubo));
    }

    vkResetCommandBuffer(cmd, 0);
    begin_info: VkCommandBufferBeginInfo;
    begin_info.flags = .ONE_TIME_SUBMIT_BIT;
    vkBeginCommandBuffer(cmd, *begin_info);

    query_base := cast(u32) gfx.frame_slot * 2;
    if gfx.query_pool {
        vkCmdResetQueryPool(cmd, gfx.query_pool, query_base, 2);
        vkCmdWriteTimestamp(cmd, .TOP_OF_PIPE_BIT, gfx.query_pool, query_base);
    }

    gfx_record_pending_uploads(frame, cmd);

    // Lines go to this frame's host-visible vertex buffer.
    line_count := gfx.line_vertices.count;
    if line_count {
        bytes := cast(u64) (line_count * size_of(Line_Vertex));
        if gfx_host_buffer_ensure(*frame.lines, bytes, .VERTEX_BUFFER_BIT) {
            memcpy(frame.lines.mapped, gfx.line_vertices.data, cast(s64) bytes);
        } else {
            line_count = 0;
        }
    }

    // ImGui draw data (vertex/index upload happens before the render pass starts).
    imgui_draw_data: *ImGui.ImDrawData;
    if gfx.imgui_frame_open {
        ImGui.Render();
        gfx.imgui_frame_open = false;
        imgui_draw_data = ImGui.GetDrawData();
        if !gfx_imgui_upload(frame, imgui_draw_data) imgui_draw_data = null;
    }

    clear_values: [3] VkClearValue;
    clear_values[0].color._float32 = gfx.clear_color.component;
    clear_values[1].depthStencil   = .{depth = 1, stencil = 0};
    clear_values[2].color._float32 = gfx.clear_color.component;

    pass_info: VkRenderPassBeginInfo;
    pass_info.renderPass        = gfx.render_pass;
    pass_info.framebuffer       = gfx.framebuffers[gfx.image_index];
    pass_info.renderArea.extent = gfx.extent;
    pass_info.clearValueCount   = gfx.attachment_count;
    pass_info.pClearValues      = clear_values.data;
    vkCmdBeginRenderPass(cmd, *pass_info, .INLINE);

    viewport := VkViewport.{0, 0, cast(float) gfx.extent.width, cast(float) gfx.extent.height, 0, 1};
    scissor: VkRect2D;
    scissor.extent = gfx.extent;
    vkCmdSetViewport(cmd, 0, 1, *viewport);
    vkCmdSetScissor(cmd, 0, 1, *scissor);

    vkCmdBindDescriptorSets(cmd, .GRAPHICS, gfx.scene_layout, 0, 1, *frame.ubo_set, 0, null);

    if gfx.background_enabled {
        push: Background_Push;
        push.top    = gfx.background_top;
        push.bottom = gfx.background_bottom;
        vkCmdBindPipeline(cmd, .GRAPHICS, gfx.pipe_background);
        vkCmdPushConstants(cmd, gfx.scene_layout, .VERTEX_BIT | .FRAGMENT_BIT, 0, size_of(Background_Push), *push);
        vkCmdDraw(cmd, 3, 1, 0, 0);
    }

    if gfx.opaque_draws.count {
        vkCmdBindPipeline(cmd, .GRAPHICS, gfx.pipe_mesh_opaque);
        for gfx.opaque_draws gfx_record_mesh_draw(cmd, it, translucent = false);
    }

    if gfx.translucent_draws.count {
        // Far to near, and for each mesh its back faces before its front faces.
        quick_sort(gfx.translucent_draws, (a: Draw_Item, b: Draw_Item) -> s64 {
            if a.sort_key > b.sort_key return -1;
            if a.sort_key < b.sort_key return 1;
            return 0;
        });
        for gfx.translucent_draws {
            vkCmdBindPipeline(cmd, .GRAPHICS, gfx.pipe_mesh_translucent_back);
            gfx_record_mesh_draw(cmd, it, translucent = true);
            vkCmdBindPipeline(cmd, .GRAPHICS, gfx.pipe_mesh_translucent_front);
            gfx_record_mesh_draw(cmd, it, translucent = true);
        }
    }

    if line_count {
        offset: VkDeviceSize = 0;
        vkCmdBindPipeline(cmd, .GRAPHICS, gfx.pipe_lines);
        vkCmdBindVertexBuffers(cmd, 0, 1, *frame.lines.buffer, *offset);
        vkCmdDraw(cmd, cast(u32) line_count, 1, 0, 0);
    }

    if imgui_draw_data gfx_imgui_record(frame, cmd, imgui_draw_data);

    vkCmdEndRenderPass(cmd);
    if gfx.query_pool  vkCmdWriteTimestamp(cmd, .BOTTOM_OF_PIPE_BIT, gfx.query_pool, query_base + 1);
    frame.timestamps_written = gfx.query_pool != null;
    vkEndCommandBuffer(cmd);
    t1 := seconds_since_init();

    wait_stage := VkPipelineStageFlags.COLOR_ATTACHMENT_OUTPUT_BIT;
    render_finished := gfx.render_finished[gfx.image_index];
    submit: VkSubmitInfo;
    submit.waitSemaphoreCount   = 1;
    submit.pWaitSemaphores      = *frame.image_available;
    submit.pWaitDstStageMask    = *wait_stage;
    submit.commandBufferCount   = 1;
    submit.pCommandBuffers      = *cmd;
    submit.signalSemaphoreCount = 1;
    submit.pSignalSemaphores    = *render_finished;
    result := vkQueueSubmit(gfx.queue, 1, *submit, frame.fence);
    if result != .SUCCESS {
        log_error("vkQueueSubmit failed: %", result);
    }
    t2 := seconds_since_init();
    frame.submitted_serial = gfx.submit_serial;
    gfx.submit_serial += 1;

    present: VkPresentInfoKHR;
    present.waitSemaphoreCount = 1;
    present.pWaitSemaphores    = *render_finished;
    present.swapchainCount     = 1;
    present.pSwapchains        = *gfx.swapchain;
    present.pImageIndices      = *gfx.image_index;
    result = vkQueuePresentKHR(gfx.queue, *present);
    if result == .ERROR_OUT_OF_DATE_KHR || result == .SUBOPTIMAL_KHR gfx.swapchain_dirty = true;
    t3 := seconds_since_init();
    gfx.stats.record_ms  = cast(float) ((t1 - t0) * 1000);
    gfx.stats.submit_ms  = cast(float) ((t2 - t1) * 1000);
    gfx.stats.present_ms = cast(float) ((t3 - t2) * 1000);
    gfx.stats.presents  += 1;
    gfx.stats.last_present_time = t3;

    gfx.frame_slot = (gfx.frame_slot + 1) % FRAMES_IN_FLIGHT;
}

// Additive helpers (not in §4).

// §6 background gradient, painted over the clear color at the start of each frame.
// Off until called. Pass enabled = false to go back to the plain clear color.
renderer_set_background_gradient :: (top: Vector4, bottom: Vector4, enabled := true) {
    gfx.background_top     = top;
    gfx.background_bottom  = bottom;
    gfx.background_enabled = enabled;
}

// Name of the GPU in use, e.g. for an "about" line in the UI.
renderer_device_name :: () -> string {
    return gfx.device_name;
}

// CPU time spent inside the renderer during the last begin_frame / end_frame, and the
// GPU time of the most recently completed frame (for --bench). Milliseconds.
Frame_Stats :: struct {
    fence_wait_ms: float;   // begin_frame: waiting for this slot's previous frame
    acquire_ms:    float;   // begin_frame: vkAcquireNextImageKHR (+ swapchain recreation)
    record_ms:     float;   // end_frame: uploads, ImGui.Render, command recording
    submit_ms:     float;   // vkQueueSubmit
    present_ms:    float;   // vkQueuePresentKHR
    gpu_ms:        float = -1;   // GPU span of the frame whose fence was just waited on; -1 if unknown
    swapchain_recreates: int;    // since startup
    presents:            int;    // since startup
    last_present_time:   float64;   // seconds_since_init() when the last vkQueuePresentKHR returned
    present_mode:  string;
}

renderer_frame_stats :: () -> Frame_Stats {
    return gfx.stats;
}

// True when ImGui wants the mouse / keyboard this frame (valid after imgui_new_frame):
// the 3D camera and picking should then ignore mouse / key input.
imgui_wants_mouse :: () -> bool {
    if !gfx.imgui_ready return false;
    return ImGui.GetIO().WantCaptureMouse;
}

imgui_wants_keyboard :: () -> bool {
    if !gfx.imgui_ready return false;
    return ImGui.GetIO().WantCaptureKeyboard;
}

//
// Internals shared by the src/render/ files.
//

FRAMES_IN_FLIGHT :: 2;
WANTED_MSAA      :: 4;

// Maps OpenGL clip space (y up, z -1..1) to Vulkan (y down, z 0..1): y' = -y, z' = (z + w) / 2.
VULKAN_CLIP_FIX :: Matrix4.{
    _11 = 1,
    _22 = -1,
    _33 = 0.5, _34 = 0.5,
    _44 = 1,
};

// Must match Frame_Data in shaders/common.hlsli.
Frame_Ubo :: struct {
    view:       Matrix4;
    proj:       Matrix4;
    camera_pos: Vector3;
    time:       float;
    light_dir:  Vector3;
    _pad0:      float;
}

// Must match Draw_Push in shaders/common.hlsli.
Draw_Push :: struct {
    model:  Matrix4;
    tint:   Vector4;
    params: Vector4;   // x: 1 = translucent
}
#assert size_of(Draw_Push) == 96;

Background_Push :: struct {
    top:    Vector4;
    bottom: Vector4;
}

Line_Vertex :: struct {
    position: Vector3;
    color:    Vector4;
}

Draw_Item :: struct {
    mesh:     u32;
    model:    Matrix4;
    tint:     Vector4;
    sort_key: float;
}

Mesh_Slot :: struct {
    generation:   u32;
    alive:        bool;
    alloc:        Gpu_Alloc;   // vertices, then indices at index_offset
    alloc_serial: u64;         // gfx.submit_serial when alloc was made
    index_offset: u64;
    index_count:  u32;

    // Bytes waiting to be copied into alloc by the next recorded frame (same layout).
    // Only the latest contents are kept, so updating a mesh many times between two
    // submitted frames (e.g. while minimized) costs nothing extra.
    pending_data: [..] u8;
    has_pending:  bool;
}

Frame_Resources :: struct {
    cmd:              VkCommandBuffer;
    fence:            VkFence;
    image_available:  VkSemaphore;
    submitted_serial: u64;

    ubo:              Host_Buffer;
    ubo_set:          VkDescriptorSet;
    staging:          Host_Buffer;
    lines:            Host_Buffer;
    imgui_vertices:   Host_Buffer;
    imgui_indices:    Host_Buffer;
    timestamps_written: bool;   // the last submission wrote this slot's two GPU timestamps
}

Renderer :: struct {
    initialized: bool;
    window:      Window_Type;
    device_name: string;

    instance:         VkInstance;
    debug_messenger:  VkDebugUtilsMessengerEXT;
    surface:          VkSurfaceKHR;
    physical_device:  VkPhysicalDevice;
    memory_props:     VkPhysicalDeviceMemoryProperties;
    queue_family:     u32;
    device:           VkDevice;
    queue:            VkQueue;
    command_pool:     VkCommandPool;
    descriptor_pool:  VkDescriptorPool;

    samples:          VkSampleCountFlagBits = ._1_BIT;
    color_format:     VkFormat;
    color_space:      VkColorSpaceKHR;
    depth_format:     VkFormat;
    render_pass:      VkRenderPass;
    attachment_count: u32;

    // Swapchain and the targets sized with it.
    swapchain:        VkSwapchainKHR;
    extent:           VkExtent2D;
    swap_images:      [] VkImage;
    swap_views:       [..] VkImageView;
    framebuffers:     [..] VkFramebuffer;
    render_finished:  [..] VkSemaphore;    // one per swapchain image
    msaa_color:       Gpu_Image;
    depth:            Gpu_Image;
    swapchain_dirty:  bool;
    wanted_width:     s32;
    wanted_height:    s32;

    frames:           [FRAMES_IN_FLIGHT] Frame_Resources;
    frame_slot:       s32;
    image_index:      u32;
    submit_serial:    u64 = 1;   // serial the next submitted frame gets
    completed_serial: u64;       // every frame with serial <= this has finished on the GPU

    // Pipelines.
    frame_set_layout:            VkDescriptorSetLayout;
    scene_layout:                VkPipelineLayout;
    imgui_set_layout:            VkDescriptorSetLayout;
    imgui_layout:                VkPipelineLayout;
    pipe_background:             VkPipeline;
    pipe_mesh_opaque:            VkPipeline;
    pipe_mesh_translucent_back:  VkPipeline;
    pipe_mesh_translucent_front: VkPipeline;
    pipe_lines:                  VkPipeline;
    pipe_imgui:                  VkPipeline;

    // Mesh memory.
    blocks:           [..] Gpu_Block;
    deferred_frees:   [..] Deferred_Free;
    pending_meshes:   [..] u32;   // slot indices with has_pending (may repeat; has_pending dedups)
    meshes:           [..] Mesh_Slot;
    free_mesh_slots:  [..] u32;

    // Current frame.
    in_frame:           bool;
    view:               Frame_View;
    clear_color:        Vector4;
    opaque_draws:       [..] Draw_Item;
    translucent_draws:  [..] Draw_Item;
    line_vertices:      [..] Line_Vertex;
    background_enabled: bool;
    background_top:     Vector4;
    background_bottom:  Vector4;

    // ImGui.
    imgui_ready:        bool;
    imgui_frame_open:   bool;
    imgui_font:         Gpu_Image;
    imgui_sampler:      VkSampler;
    imgui_font_set:     VkDescriptorSet;

    // GPU timestamps (two per frame slot) and frame stats for --bench.
    query_pool:         VkQueryPool;
    timestamp_period:   float;   // ns per tick
    timestamp_mask:     u64;
    stats:              Frame_Stats;
}

gfx: Renderer;

// The GPU span (top of pipe to bottom of pipe) of the frame that last used this slot.
// Called right after its fence was waited on, so the results are available.
gfx_read_timestamps :: (frame: *Frame_Resources) {
    gfx.stats.gpu_ms = -1;
    if !gfx.query_pool || !frame.timestamps_written return;
    frame.timestamps_written = false;
    ticks: [2] u64;
    base := cast(u32) gfx.frame_slot * 2;
    if vkGetQueryPoolResults(gfx.device, gfx.query_pool, base, 2, size_of(type_of(ticks)), ticks.data, size_of(u64), ._64_BIT) != .SUCCESS return;
    delta := (ticks[1] - ticks[0]) & gfx.timestamp_mask;
    gfx.stats.gpu_ms = cast(float) (cast(float64) delta * gfx.timestamp_period / 1000000.0);
}

gfx_mesh_slot :: (h: Mesh_Handle) -> *Mesh_Slot {
    if h.generation == 0 || h.index >= cast(u32) gfx.meshes.count return null;
    slot := *gfx.meshes[h.index];
    if !slot.alive || slot.generation != h.generation return null;
    return slot;
}

// Gives the mesh GPU space for m and queues the copy for the next recorded frame.
gfx_mesh_write :: (slot_index: u32, m: *Mesh_Data) {
    slot := *gfx.meshes[slot_index];
    slot.index_count = 0;

    if !m || m.indices.count == 0 || m.vertices.count == 0 {
        gfx_release_alloc(slot);
        slot.pending_data.count = 0;
        slot.has_pending = false;
        return;
    }

    vertex_bytes := cast(u64) (m.vertices.count * size_of(Vertex));
    index_bytes  := cast(u64) (m.indices.count * size_of(u32));
    index_offset := align_up(vertex_bytes, 16);
    total        := index_offset + index_bytes;

    // A range no submitted frame has seen yet can simply be reused if it fits.
    reusable := slot.alloc.block >= 0 && slot.alloc_serial == gfx.submit_serial && slot.alloc.size >= total;
    if !reusable {
        gfx_release_alloc(slot);
        alloc, ok := gfx_alloc(total);
        if !ok {
            log_error("Out of GPU memory for a mesh of % vertices.", m.vertices.count);
            return;
        }
        slot.alloc        = alloc;
        slot.alloc_serial = gfx.submit_serial;
    }
    slot.index_offset = index_offset;
    slot.index_count  = cast(u32) m.indices.count;

    array_resize(*slot.pending_data, cast(s64) total, initialize = false);
    memcpy(slot.pending_data.data, m.vertices.data, cast(s64) vertex_bytes);
    memcpy(slot.pending_data.data + index_offset, m.indices.data, cast(s64) index_bytes);
    if !slot.has_pending {
        slot.has_pending = true;
        array_add(*gfx.pending_meshes, slot_index);
    }
}

// Gives the slot's GPU range back: at once if no submitted frame can be using it,
// otherwise after those frames complete.
gfx_release_alloc :: (slot: *Mesh_Slot) {
    if slot.alloc.block < 0 return;
    if slot.alloc_serial == gfx.submit_serial gfx_free_now(slot.alloc);
    else                                      gfx_defer_free(slot.alloc);
    slot.alloc = .{};
}

gfx_record_mesh_draw :: (cmd: VkCommandBuffer, item: Draw_Item, translucent: bool) {
    slot  := *gfx.meshes[item.mesh];
    block := *gfx.blocks[slot.alloc.block];

    push: Draw_Push;
    push.model  = item.model;
    push.tint   = item.tint;
    push.params = .{ifx translucent then 1.0 else 0.0, 0, 0, 0};
    vkCmdPushConstants(cmd, gfx.scene_layout, .VERTEX_BIT | .FRAGMENT_BIT, 0, size_of(Draw_Push), *push);

    vertex_offset: VkDeviceSize = slot.alloc.offset;
    vkCmdBindVertexBuffers(cmd, 0, 1, *block.buffer, *vertex_offset);
    vkCmdBindIndexBuffer(cmd, block.buffer, slot.alloc.offset + slot.index_offset, .UINT32);
    vkCmdDrawIndexed(cmd, slot.index_count, 1, 0, 0, 0);
}

align_up :: (value: u64, alignment: u64) -> u64 {
    return (value + alignment - 1) & ~(alignment - 1);
}

#scope_file

#import "Vulkan";
#import "Sort";
#import "Windows";
#import "Window_Creation";

user32_lib :: #library,system "user32";
IsIconic :: (hwnd: HWND) -> BOOL #foreign user32_lib;
