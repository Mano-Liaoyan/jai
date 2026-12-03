// Dear ImGui (bundled ImGui module, 1.89.6) backend: a Vulkan renderer written in Jai,
// and platform input fed from Jai's Input module.
//
// Platform side: imgui_new_frame(dt) reads Input's events_this_frame, so call it once per
// frame *after* update_window_events(). Input events stay available to the rest of the
// program; check imgui_wants_mouse() / imgui_wants_keyboard() before using them for 3D.

imgui_new_frame :: (dt: float) {
    if !gfx.imgui_ready return;

    // A frame that was built but never rendered (e.g. begin_frame returned false while
    // minimized) is closed here so ImGui's frame bookkeeping stays balanced.
    if gfx.imgui_frame_open {
        ImGui.EndFrame();
        gfx.imgui_frame_open = false;
    }

    io := ImGui.GetIO();
    _, _, width, height, ok := get_dimensions(gfx.window, false);
    if ok io.DisplaySize = .{cast(float) width, cast(float) height};
    io.DisplayFramebufferScale = .{1, 1};
    io.DeltaTime = ifx dt > 0.00001 then dt else 0.00001;

    for event: events_this_frame {
        if event.type == {
          case .KEYBOARD;
            down := event.key_pressed != 0;
            if event.key_code == {
              case .MOUSE_BUTTON_LEFT;   io.AddMouseButtonEvent(io, 0, down);
              case .MOUSE_BUTTON_RIGHT;  io.AddMouseButtonEvent(io, 1, down);
              case .MOUSE_BUTTON_MIDDLE; io.AddMouseButtonEvent(io, 2, down);
              case;
                key := imgui_key_from_input(event.key_code);
                if key != .None io.AddKeyEvent(io, key, down);
            }

          case .TEXT_INPUT;
            // WM_CHAR delivers UTF-16 code units; ImGui joins surrogate pairs.
            if event.utf32 <= 0xFFFF io.AddInputCharacterUTF16(io, cast(u16) event.utf32);
            else                     io.AddInputCharacter(io, event.utf32);

          case .MOUSE_WHEEL;
            typical := ifx event.typical_wheel_delta then event.typical_wheel_delta else 120;
            io.AddMouseWheelEvent(io, 0, cast(float) event.wheel_delta / cast(float) typical);

          case .WINDOW;
            if event.window_event_type == .GAINED_FOCUS io.AddFocusEvent(io, true);
            if event.window_event_type == .LOST_FOCUS   io.AddFocusEvent(io, false);
        }
    }

    // Modifiers from Input's held-key state (ImGui drops repeated identical events).
    io.AddKeyEvent(io, .Mod_Ctrl,  (input_button_states[Key_Code.CTRL]  & .DOWN) != 0);
    io.AddKeyEvent(io, .Mod_Shift, (input_button_states[Key_Code.SHIFT] & .DOWN) != 0);
    io.AddKeyEvent(io, .Mod_Alt,   (input_button_states[Key_Code.ALT]   & .DOWN) != 0);

    mx, my, mouse_ok := get_mouse_pointer_position(gfx.window, false);
    if mouse_ok io.AddMousePosEvent(io, cast(float) mx, cast(float) my);

    ImGui.NewFrame();
    gfx.imgui_frame_open = true;
}

gfx_imgui_init :: () -> bool, string {
    ImGui.CreateContext();
    io := ImGui.GetIO();
    io.IniFilename   = null;                       // no imgui.ini in the working directory
    io.BackendFlags_ |= .RendererHasVtxOffset;
    ImGui.StyleColorsDark();

    // Font atlas -> RGBA8 texture.
    pixels: *u8;
    width, height: s32;
    io.Fonts.GetTexDataAsRGBA32(io.Fonts, *pixels, *width, *height);
    size := cast(u64) (width * height * 4);

    if !gfx_create_image(*gfx.imgui_font, cast(u32) width, cast(u32) height, .R8G8B8A8_UNORM, ._1_BIT,
                         .SAMPLED_BIT | .TRANSFER_DST_BIT, .COLOR_BIT) return false, "Could not create the ImGui font texture.";

    staging: Host_Buffer;
    if !gfx_host_buffer_ensure(*staging, size, .TRANSFER_SRC_BIT) return false, "Could not create the ImGui staging buffer.";
    memcpy(staging.mapped, pixels, cast(s64) size);

    cmd := gfx_begin_one_shot();
    range := VkImageSubresourceRange.{aspectMask = .COLOR_BIT, levelCount = 1, layerCount = 1};

    to_transfer: VkImageMemoryBarrier;
    to_transfer.dstAccessMask       = .TRANSFER_WRITE_BIT;
    to_transfer.oldLayout           = .UNDEFINED;
    to_transfer.newLayout           = .TRANSFER_DST_OPTIMAL;
    to_transfer.srcQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    to_transfer.dstQueueFamilyIndex = VK_QUEUE_FAMILY_IGNORED;
    to_transfer.image               = gfx.imgui_font.image;
    to_transfer.subresourceRange    = range;
    vkCmdPipelineBarrier(cmd, .TOP_OF_PIPE_BIT, .TRANSFER_BIT, 0, 0, null, 0, null, 1, *to_transfer);

    region: VkBufferImageCopy;
    region.imageSubresource = .{aspectMask = .COLOR_BIT, layerCount = 1};
    region.imageExtent      = .{cast(u32) width, cast(u32) height, 1};
    vkCmdCopyBufferToImage(cmd, staging.buffer, gfx.imgui_font.image, .TRANSFER_DST_OPTIMAL, 1, *region);

    to_shader := to_transfer;
    to_shader.srcAccessMask = .TRANSFER_WRITE_BIT;
    to_shader.dstAccessMask = .SHADER_READ_BIT;
    to_shader.oldLayout     = .TRANSFER_DST_OPTIMAL;
    to_shader.newLayout     = .SHADER_READ_ONLY_OPTIMAL;
    vkCmdPipelineBarrier(cmd, .TRANSFER_BIT, .FRAGMENT_SHADER_BIT, 0, 0, null, 0, null, 1, *to_shader);
    gfx_end_one_shot(cmd);
    gfx_host_buffer_destroy(*staging);

    sampler_info: VkSamplerCreateInfo;
    sampler_info.magFilter    = .LINEAR;
    sampler_info.minFilter    = .LINEAR;
    sampler_info.mipmapMode   = .LINEAR;
    sampler_info.addressModeU = .CLAMP_TO_EDGE;
    sampler_info.addressModeV = .CLAMP_TO_EDGE;
    sampler_info.addressModeW = .CLAMP_TO_EDGE;
    sampler_info.maxLod       = 1;
    if vkCreateSampler(gfx.device, *sampler_info, null, *gfx.imgui_sampler) != .SUCCESS return false, "vkCreateSampler failed.";

    set_info: VkDescriptorSetAllocateInfo;
    set_info.descriptorPool     = gfx.descriptor_pool;
    set_info.descriptorSetCount = 1;
    set_info.pSetLayouts        = *gfx.imgui_set_layout;
    if vkAllocateDescriptorSets(gfx.device, *set_info, *gfx.imgui_font_set) != .SUCCESS return false, "vkAllocateDescriptorSets failed.";

    image_info := VkDescriptorImageInfo.{gfx.imgui_sampler, gfx.imgui_font.view, .SHADER_READ_ONLY_OPTIMAL};
    write: VkWriteDescriptorSet;
    write.dstSet          = gfx.imgui_font_set;
    write.dstBinding      = 0;
    write.descriptorCount = 1;
    write.descriptorType  = .COMBINED_IMAGE_SAMPLER;
    write.pImageInfo      = *image_info;
    vkUpdateDescriptorSets(gfx.device, 1, *write, 0, null);

    // ImTextureID is the VkDescriptorSet to bind for that draw command.
    io.Fonts.TexID = cast(ImGui.ImTextureID) gfx.imgui_font_set;

    gfx.imgui_ready = true;
    return true, "";
}

gfx_imgui_shutdown :: () {
    if !gfx.imgui_ready return;
    if gfx.imgui_frame_open ImGui.EndFrame();
    ImGui.DestroyContext();
    if gfx.imgui_sampler vkDestroySampler(gfx.device, gfx.imgui_sampler, null);
    gfx_destroy_image(*gfx.imgui_font);
    gfx.imgui_sampler    = null;
    gfx.imgui_font_set   = null;   // freed with the descriptor pool
    gfx.imgui_ready      = false;
    gfx.imgui_frame_open = false;
}

// Copies every draw list into this frame's vertex and index buffers.
gfx_imgui_upload :: (frame: *Frame_Resources, draw_data: *ImGui.ImDrawData) -> bool {
    if !draw_data || draw_data.TotalVtxCount <= 0 || draw_data.CmdListsCount <= 0 return false;
    if draw_data.DisplaySize.x <= 0 || draw_data.DisplaySize.y <= 0 return false;

    vertex_bytes := cast(u64) (draw_data.TotalVtxCount * size_of(ImGui.ImDrawVert));
    index_bytes  := cast(u64) (draw_data.TotalIdxCount * size_of(ImGui.ImDrawIdx));
    if !gfx_host_buffer_ensure(*frame.imgui_vertices, vertex_bytes, .VERTEX_BUFFER_BIT) return false;
    if !gfx_host_buffer_ensure(*frame.imgui_indices,  index_bytes,  .INDEX_BUFFER_BIT)  return false;

    vertex_dst := cast(*ImGui.ImDrawVert) frame.imgui_vertices.mapped;
    index_dst  := cast(*ImGui.ImDrawIdx)  frame.imgui_indices.mapped;
    for n: 0..draw_data.CmdListsCount - 1 {
        list := draw_data.CmdLists[n];
        memcpy(vertex_dst, list.VtxBuffer.Data, list.VtxBuffer.Size * size_of(ImGui.ImDrawVert));
        memcpy(index_dst,  list.IdxBuffer.Data, list.IdxBuffer.Size * size_of(ImGui.ImDrawIdx));
        vertex_dst += list.VtxBuffer.Size;
        index_dst  += list.IdxBuffer.Size;
    }
    return true;
}

gfx_imgui_record :: (frame: *Frame_Resources, cmd: VkCommandBuffer, draw_data: *ImGui.ImDrawData) {
    vkCmdBindPipeline(cmd, .GRAPHICS, gfx.pipe_imgui);
    offset: VkDeviceSize = 0;
    vkCmdBindVertexBuffers(cmd, 0, 1, *frame.imgui_vertices.buffer, *offset);
    vkCmdBindIndexBuffer(cmd, frame.imgui_indices.buffer, 0, ifx size_of(ImGui.ImDrawIdx) == 2 then VkIndexType.UINT16 else .UINT32);

    scale := Vector2.{2.0 / draw_data.DisplaySize.x, 2.0 / draw_data.DisplaySize.y};
    push: [4] float;
    push[0] = scale.x;
    push[1] = scale.y;
    push[2] = -1.0 - draw_data.DisplayPos.x * scale.x;
    push[3] = -1.0 - draw_data.DisplayPos.y * scale.y;
    vkCmdPushConstants(cmd, gfx.imgui_layout, .VERTEX_BIT, 0, size_of(type_of(push)), push.data);

    clip_offset := draw_data.DisplayPos;
    clip_scale  := draw_data.FramebufferScale;
    fb_width    := cast(float) gfx.extent.width;
    fb_height   := cast(float) gfx.extent.height;

    bound_set: VkDescriptorSet;
    global_vertex: s32;
    global_index:  u32;
    for n: 0..draw_data.CmdListsCount - 1 {
        list := draw_data.CmdLists[n];
        for c: 0..list.CmdBuffer.Size - 1 {
            pcmd := *list.CmdBuffer.Data[c];
            if pcmd.UserCallback {
                // ImDrawCallback_ResetRenderState is (ImDrawCallback)-8; we keep no other state.
                if cast,no_check(s64) cast(*void) pcmd.UserCallback != -8 pcmd.UserCallback(list, pcmd);
                continue;
            }

            min_x := max((pcmd.ClipRect.x - clip_offset.x) * clip_scale.x, 0);
            min_y := max((pcmd.ClipRect.y - clip_offset.y) * clip_scale.y, 0);
            max_x := min((pcmd.ClipRect.z - clip_offset.x) * clip_scale.x, fb_width);
            max_y := min((pcmd.ClipRect.w - clip_offset.y) * clip_scale.y, fb_height);
            if max_x <= min_x || max_y <= min_y continue;

            scissor: VkRect2D;
            scissor.offset = .{cast(s32) min_x, cast(s32) min_y};
            scissor.extent = .{cast(u32) (max_x - min_x), cast(u32) (max_y - min_y)};
            vkCmdSetScissor(cmd, 0, 1, *scissor);

            set := cast(VkDescriptorSet) pcmd.TextureId;
            if !set set = gfx.imgui_font_set;
            if set != bound_set {
                vkCmdBindDescriptorSets(cmd, .GRAPHICS, gfx.imgui_layout, 0, 1, *set, 0, null);
                bound_set = set;
            }

            vkCmdDrawIndexed(cmd, pcmd.ElemCount, 1, pcmd.IdxOffset + global_index, cast(s32) pcmd.VtxOffset + global_vertex, 0);
        }
        global_index  += cast(u32) list.IdxBuffer.Size;
        global_vertex += list.VtxBuffer.Size;
    }

    full: VkRect2D;
    full.extent = gfx.extent;
    vkCmdSetScissor(cmd, 0, 1, *full);
}

#scope_file

#import "Vulkan";
#import "Input";
#import "Window_Creation";

imgui_key_from_input :: (k: Key_Code) -> ImGui.Key {
    c := cast(u32) k;
    if c >= #char "A" && c <= #char "Z" return cast(ImGui.Key) (cast(s32) ImGui.Key.A  + cast(s32) (c - #char "A"));
    if c >= #char "0" && c <= #char "9" return cast(ImGui.Key) (cast(s32) ImGui.Key._0 + cast(s32) (c - #char "0"));
    if k >= .F1 && k <= .F12             return cast(ImGui.Key) (cast(s32) ImGui.Key.F1 + cast(s32) (k - .F1));

    if k == {
      case .BACKSPACE;    return .Backspace;
      case .TAB;          return .Tab;
      case .ENTER;        return .Enter;
      case .ESCAPE;       return .Escape;
      case .SPACEBAR;     return .Space;
      case .DELETE;       return .Delete;
      case .ARROW_UP;     return .UpArrow;
      case .ARROW_DOWN;   return .DownArrow;
      case .ARROW_LEFT;   return .LeftArrow;
      case .ARROW_RIGHT;  return .RightArrow;
      case .PAGE_UP;      return .PageUp;
      case .PAGE_DOWN;    return .PageDown;
      case .HOME;         return .Home;
      case .END;          return .End;
      case .INSERT;       return .Insert;
      case .PAUSE;        return .Pause;
      case .SCROLL_LOCK;  return .ScrollLock;
      case .PRINT_SCREEN; return .PrintScreen;
      case .CTRL;         return .LeftCtrl;
      case .SHIFT;        return .LeftShift;
      case .ALT;          return .LeftAlt;
      case .CMD;          return .LeftSuper;
    }

    if c == {
      case #char ";";  return .Semicolon;
      case #char "/";  return .Slash;
      case #char "`";  return .GraveAccent;
      case #char "[";  return .LeftBracket;
      case #char "\\"; return .Backslash;
      case #char "]";  return .RightBracket;
      case #char "'";  return .Apostrophe;
      case #char "+";  return .Equal;   // VK_OEM_PLUS is the =/+ key
      case #char "-";  return .Minus;
      case #char ".";  return .Period;
      case #char ",";  return .Comma;
    }
    return .None;
}
