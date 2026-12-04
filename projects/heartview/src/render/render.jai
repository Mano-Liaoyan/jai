// heartview renderer: the only code that touches Vulkan or the ImGui renderer backend.
// Public API: docs/design.md §4 "Renderer API". Details: §9 and §6 (the look).
//
// Usage from main (one frame):
//     update_window_events();                 // Input module
//     for get_window_resizes() renderer_resize(it.width, it.height);
//     imgui_new_frame(dt);                    // feeds this frame's Input events to ImGui
//     ... build ImGui UI; use imgui_wants_mouse()/imgui_wants_keyboard() to gate 3D input ...
//     if begin_frame(view, clear) {           // false while minimized: skip drawing
//         draw_mesh(...); highlight_object(...); draw_lines(...);
//         end_frame();                        // outlines + glow, overlay lines, ImGui, present
//     }
//
// The look (§6): flat, softly shaded surfaces with thin light-grey outlines. The
// outlines are not geometry: post passes find them in an MSAA G-buffer (object id +
// view-space normal): where the id changes (object boundaries, silhouettes) and where
// the normal turns sharply (creases, and contours where an object passes in front of
// itself). They are analytic: each pixel takes the coverage of a line centered on the
// border, from the sub-pixel border position the MSAA coverage gives, so they are
// smooth, line_width x DPI scale pixels wide at every angle and don't shimmer.
//
// Anti-aliasing (§9): 8x MSAA on a discrete GPU that supports it for the scene
// attachments (else 4x, and 4x on an integrated GPU), the analytic outlines, SMAA 1x on the composited scene, and supersampling at the
// render scale (1.5 on a discrete GPU, 1 on an integrated one; HEARTVIEW_RENDER_SCALE or
// renderer_set_render_scale, 1..2) with an exact area downsample. XRAY draws keep a
// minimum width of one pixel so thin distal vessels don't flicker.
//
// Materials (draw_mesh):
//   OPAQUE        lit fill + outlines. The default for anatomy.
//   XRAY          OPAQUE, plus a faint ghost wherever the mesh is hidden behind other
//                 opaque geometry (low-alpha fill plus a faint silhouette line). Use it
//                 for vessels so the posterior ones stay readable through the myocardium.
//
// Object ids (the object_id argument of draw_mesh, u16):
//   - Outlines are drawn where the id changes, so one id = one outlined "object".
//   - 0 (the default) means automatic: a fresh id per draw call. Every such draw is
//     outlined against everything else, but it can't be highlighted.
//   - Explicit ids are 1 .. MAX_OBJECT_ID (0xBFFF). Draws that share an id form one
//     object: there is no line between them, only silhouettes, contours and creases.
//     Give an id to anything that can be highlighted (a graft, a collateral, a hover tube).
//   - highlight_object(id, color, glow) per frame (up to MAX_HIGHLIGHTS): the object's
//     outlines take the color, its fill is tinted a little toward it, its x-ray ghost
//     uses it, and with glow = true a soft halo of the color surrounds the object.
//
// Style: Render_Style holds the shading, outline, x-ray and glow parameters (§6).
// The background is begin_frame's clear color (#181818).
//
// Conventions:
//   - Frame_View.proj is an OpenGL-style projection (Math's make_projection_matrix or
//     orthographic_projection_matrix with the default depth_range_01 = false: y up,
//     depth -1..1). Orthographic and perspective both work. The renderer applies the
//     Vulkan clip-space fix-up itself, so picking code can unproject with the same matrix.
//   - Frame_View.light_dir points from the surface toward the light (world space).
//   - Frame_View.viewport is the 3D viewport rectangle in window pixels (x, y, w, h); zero
//     means the whole window. Only that rectangle is rendered (the UI covers the rest),
//     and proj must already place the view into it in window NDC.
//   - Colors are written to a UNORM swapchain as-is (no sRGB conversion), so vertex colors,
//     tints and ImGui colors appear on screen with exactly the values given.
//
// GPU frame, all at the render scale over the viewport rectangle until "post":
//   scene     MSAA: clears to the background, the opaque draws (color + G-buffer + depth),
//             the x-ray ghosts, resolves color and G-buffer
//   regions   per-pixel region summary of the MSAA G-buffer (shaders/regions.hlsl)
//   composite outlines + glow over the scene color
//   SMAA      edges, blending weights, and (render scale > 1) neighborhood blending
//   post      the swapchain image: the final pass (SMAA blending or the downsample, dither)
//             into the viewport rectangle, the overlay lines and ImGui.
// Frame_Stats has the GPU time of each pass.
//
// This file pulls in the rest of src/render/.

#load "vk_device.jai";
#load "vk_memory.jai";
#load "pipelines.jai";
#load "imgui_impl.jai";
#load "smaa_tables.jai";

// The ImGui bindings, shared with the UI code (src/ui/). Don't declare another
// "ImGui :: #import" elsewhere in the program; use this one.
ImGui :: #import "ImGui";

Mesh_Handle :: struct { index: u32; generation: u32; }   // zero value is "no mesh"
Material    :: enum u8 { OPAQUE; XRAY; }   // see the header comment
Frame_View  :: struct { view: Matrix4; proj: Matrix4; camera_pos: Vector3; light_dir: Vector3; viewport: Vector4; }

MAX_OBJECT_ID  :: 0xBFFF;   // explicit draw_mesh object ids are 1..MAX_OBJECT_ID; 0 = automatic
MAX_HIGHLIGHTS :: 4;        // highlight_object calls per frame; more are ignored

// Look parameters: the §6 look.
Render_Style :: struct {
    // Shading: color * (ambient + diffuse * wrap(n.l)^2 + rim * (1 - n.v)^2) + specular,
    // with wrap(x) = x * 0.5 + 0.5. Low contrast on purpose.
    ambient:  float = 0.78;
    diffuse:  float = 0.40;
    specular: float = 0.03;
    rim:      float = -0.18;     // > 0 brightens, < 0 darkens toward silhouettes

    // Outlines.
    line_color:         Vector4 = .{0.784, 0.784, 0.784, 1};   // #c8c8c8; a = opacity
    line_width:         float = 1.0;   // logical px; times the window DPI scale, at least 1 px
    boundary_strength:  float = 1.0;   // object boundaries and silhouettes
    crease_angle_deg:   float = 55;    // normal turn across one line width that draws a crease
    crease_strength:    float = 0.65;

    // X-ray ghosts (XRAY draws where hidden).
    xray_color:      Vector4 = .{0.80, 0.82, 0.85, 0.06};   // rgb, a = fill alpha
    xray_line_alpha: float = 0.30;     // the ghost's silhouette line
    xray_color_mix:  float = 0.35;     // 0 = xray_color, 1 = the mesh's own color

    // Highlights (highlight_object).
    glow_radius:    float = 6;         // logical px
    glow_strength:  float = 0.6;
    highlight_fill: float = 0.12;      // fill tint toward the highlight color

    overlay_line_width: float = 1.5;   // draw_lines, logical px
}

renderer_init :: (window: Window_Type, width: s32, height: s32) -> ok: bool, error: string {
    if gfx.initialized return true, "";

    gfx.window         = window;
    gfx.wanted_width   = width;
    gfx.wanted_height  = height;
    gfx_update_dpi_scale();

    ok, error := gfx_create_instance();
    if !ok return false, error;
    ok, error = gfx_create_surface(window);
    if !ok return false, error;
    ok, error = gfx_pick_device();
    if !ok return false, error;
    ok, error = gfx_create_device();
    if !ok return false, error;
    ok, error = gfx_create_render_passes();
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
    gfx_destroy_targets();
    gfx_destroy_pipelines();
    gfx_destroy_frame_resources();
    gfx_destroy_all_mesh_memory();
    gfx_destroy_render_passes();
    vkDestroyDevice(gfx.device, null);
    gfx.device = null;
    gfx_destroy_instance();

    for * gfx.meshes array_reset(*it.pending_data);
    array_reset(*gfx.meshes);
    array_reset(*gfx.free_mesh_slots);
    array_reset(*gfx.opaque_draws);
    array_reset(*gfx.xray_draws);
    array_reset(*gfx.line_vertices);
    array_reset(*gfx.frame_object_ids);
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
    if !gfx.initialized || gfx.failure return false;
    if gfx.in_frame {
        log_error("begin_frame called twice without end_frame.");
        return false;
    }
    gfx.stats.fence_wait_ms, gfx.stats.acquire_ms, gfx.stats.record_ms, gfx.stats.submit_ms, gfx.stats.present_ms = 0, 0, 0, 0, 0;
    gfx.stats.gpu_ms = -1;
    for * gfx.stats.gpu_pass_ms  it.* = -1;
    if IsIconic(gfx.window) return false;   // minimized

    t0 := seconds_since_init();
    if gfx.swapchain_dirty || !gfx.swapchain {
        gfx_update_dpi_scale();
        status := gfx_recreate_swapchain();
        if status != .OK return false;
    }

    // The viewport rectangle in swapchain pixels, and the scene targets for it.
    {
        ew := cast(float) gfx.extent.width;
        eh := cast(float) gfx.extent.height;
        r := fv.viewport;
        if r.z <= 0 || r.w <= 0  r = .{0, 0, ew, eh};
        x0 := clamp(floor(r.x), 0, ew);
        y0 := clamp(floor(r.y), 0, eh);
        x1 := clamp(ceil(r.x + r.z), x0 + 1, ew);
        y1 := clamp(ceil(r.y + r.w), y0 + 1, eh);
        if x1 <= x0 || y1 <= y0 return false;
        gfx.rect = .{x0, y0, x1 - x0, y1 - y0};
        if !gfx_ensure_targets(cast(u32) gfx.rect.z, cast(u32) gfx.rect.w) return false;
    }

    frame := *gfx.frames[gfx.frame_slot];
    t1 := seconds_since_init();
    wait := vkWaitForFences(gfx.device, 1, *frame.fence, VK_TRUE, U64_MAX);
    if wait != .SUCCESS {
        gfx.failure = sprint("vkWaitForFences failed (%).", wait);
        return false;
    }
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
    gfx.opaque_draws.count  = 0;
    gfx.xray_draws.count    = 0;
    gfx.line_vertices.count = 0;
    gfx.highlight_count     = 0;
    for gfx.frame_object_ids  gfx.object_index[it] = 0;
    gfx.frame_object_ids.count = 0;
    gfx.auto_index_count = 0;
    return true;
}

// object_id: see the header comment (0 = automatic, explicit ids 1..MAX_OBJECT_ID).
draw_mesh :: (h: Mesh_Handle, model: Matrix4, tint: Vector4, material: Material, object_id: u16 = 0) {
    if !gfx.in_frame return;
    slot := gfx_mesh_slot(h);
    if !slot || slot.index_count == 0 return;

    // The G-buffer and the outline passes use a compact index per object of this frame
    // (1..MAX_FRAME_OBJECTS, in first-draw order; 0 is the background).
    index: int;
    if object_id == 0 || object_id > MAX_OBJECT_ID {
        index = gfx_new_object_index();
    } else {
        index = gfx.object_index[object_id];
        if !index {
            index = gfx_new_object_index();
            gfx.object_index[object_id] = cast(u8) index;
            array_add(*gfx.frame_object_ids, object_id);
        }
    }

    item: Draw_Item;
    item.mesh  = h.index;
    item.model = model;
    item.tint  = tint;
    item.id    = cast(float) index;
    item.mode  = SHADE_LIT;
    item.min_width = ifx material == .XRAY then 1.0 else 0.0;   // thin vessels stay visible
    array_add(*gfx.opaque_draws, item);
    if material == .XRAY {
        item.mode = SHADE_XRAY_GHOST;
        array_add(*gfx.xray_draws, item);
    }
}

// The next compact object index of this frame. Past MAX_FRAME_OBJECTS objects the last
// index is shared (those objects get no outline between them).
gfx_new_object_index :: () -> int {
    gfx.auto_index_count += 1;
    return min(gfx.auto_index_count, MAX_FRAME_OBJECTS);
}

// Highlights the object with this explicit id for this frame (call between begin_frame
// and end_frame). Its outlines and x-ray ghost take the color, its fill is tinted a
// little, and with glow a soft halo surrounds it. Up to MAX_HIGHLIGHTS per frame.
highlight_object :: (object_id: u16, color: Vector4, glow := true) {
    if !gfx.in_frame || object_id == 0 || object_id > MAX_OBJECT_ID return;
    if gfx.highlight_count >= MAX_HIGHLIGHTS return;
    gfx.highlights[gfx.highlight_count] = .{object_id, color, glow};
    gfx.highlight_count += 1;
}

// Line list (pairs of points), drawn on top of everything (no depth test) as
// anti-aliased lines Render_Style.overlay_line_width logical pixels wide.
draw_lines :: (points: [] Vector3, color: Vector4) {
    if !gfx.in_frame return;
    count := points.count & ~1;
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

    gfx_write_frame_ubo(frame);

    vkResetCommandBuffer(cmd, 0);
    begin_info: VkCommandBufferBeginInfo;
    begin_info.flags = .ONE_TIME_SUBMIT_BIT;
    vkBeginCommandBuffer(cmd, *begin_info);

    query_base := cast(u32) gfx.frame_slot * TIMESTAMPS_PER_FRAME;
    if gfx.query_pool {
        vkCmdResetQueryPool(cmd, gfx.query_pool, query_base, TIMESTAMPS_PER_FRAME);
        vkCmdWriteTimestamp(cmd, .TOP_OF_PIPE_BIT, gfx.query_pool, query_base);
    }

    gfx_record_pending_uploads(frame, cmd);

    // Lines go to this frame's host-visible vertex buffer (one instance per segment).
    line_count := gfx.line_vertices.count;
    if line_count {
        bytes := cast(u64) (line_count * size_of(Line_Vertex));
        if gfx_host_buffer_ensure(*frame.lines, bytes, .VERTEX_BUFFER_BIT) {
            memcpy(frame.lines.mapped, gfx.line_vertices.data, cast(s64) bytes);
        } else {
            line_count = 0;
        }
    }

    // ImGui draw data (vertex/index upload happens before the render passes start).
    imgui_draw_data: *ImGui.ImDrawData;
    if gfx.imgui_frame_open {
        ImGui.Render();
        gfx.imgui_frame_open = false;
        imgui_draw_data = ImGui.GetDrawData();
        if !gfx_imgui_upload(frame, imgui_draw_data) imgui_draw_data = null;
    }

    // Timestamps: one before everything, then one after each GPU pass (GPU_PASS_NAMES).
    timestamp :: (index: int) #expand {
        if gfx.query_pool  vkCmdWriteTimestamp(cmd, .BOTTOM_OF_PIPE_BIT, gfx.query_pool, query_base + cast(u32) index);
    }

    target_extent := VkExtent2D.{gfx.target_width, gfx.target_height};
    target_viewport := VkViewport.{0, 0, cast(float) gfx.target_width, cast(float) gfx.target_height, 0, 1};
    target_scissor: VkRect2D;
    target_scissor.extent = target_extent;

    // ---- Scene (MSAA color + G-buffer + depth, color and G-buffer resolved). ----
    {
        clear_values: [5] VkClearValue;   // [3], [4]: resolve targets (not cleared)
        clear_values[0].color._float32 = gfx.clear_color.component;
        clear_values[1].color._float32 = .[0, 0, 0, 0];
        clear_values[2].depthStencil   = .{depth = 1, stencil = 0};
        clear_values[3].color._float32 = gfx.clear_color.component;

        pass_info: VkRenderPassBeginInfo;
        pass_info.renderPass        = gfx.scene_pass;
        pass_info.framebuffer       = gfx.scene_framebuffer;
        pass_info.renderArea.extent = target_extent;
        pass_info.clearValueCount   = clear_values.count;
        pass_info.pClearValues      = clear_values.data;
        vkCmdBeginRenderPass(cmd, *pass_info, .INLINE);
        vkCmdSetViewport(cmd, 0, 1, *target_viewport);
        vkCmdSetScissor(cmd, 0, 1, *target_scissor);
        vkCmdBindDescriptorSets(cmd, .GRAPHICS, gfx.scene_layout, 0, 1, *frame.ubo_set, 0, null);

        if gfx.opaque_draws.count {
            vkCmdBindPipeline(cmd, .GRAPHICS, gfx.pipe_mesh_opaque);
            for gfx.opaque_draws gfx_record_mesh_draw(cmd, it);
        }
        timestamp(1);

        // X-ray ghosts: the hidden parts of XRAY draws (depth test GREATER, no depth write).
        if gfx.xray_draws.count {
            vkCmdBindPipeline(cmd, .GRAPHICS, gfx.pipe_mesh_xray);
            for gfx.xray_draws gfx_record_mesh_draw(cmd, it);
        }

        vkCmdEndRenderPass(cmd);
    }
    timestamp(2);

    // ---- Full-screen passes at the render scale. ----
    sets := VkDescriptorSet.[frame.ubo_set, gfx.post_set];
    vkCmdBindDescriptorSets(cmd, .GRAPHICS, gfx.post_layout, 0, sets.count, sets.data, 0, null);
    fullscreen_pass :: (pass: VkRenderPass, framebuffer: VkFramebuffer, pipeline: VkPipeline, clear: bool) #expand {
        clear_value: VkClearValue;
        pass_info: VkRenderPassBeginInfo;
        pass_info.renderPass        = pass;
        pass_info.framebuffer       = framebuffer;
        pass_info.renderArea.extent = target_extent;
        pass_info.clearValueCount   = xx ifx clear then 1 else 0;
        pass_info.pClearValues      = *clear_value;
        vkCmdBeginRenderPass(cmd, *pass_info, .INLINE);
        vkCmdSetViewport(cmd, 0, 1, *target_viewport);
        vkCmdSetScissor(cmd, 0, 1, *target_scissor);
        vkCmdBindPipeline(cmd, .GRAPHICS, pipeline);
        vkCmdDraw(cmd, 3, 1, 0, 0);
        vkCmdEndRenderPass(cmd);
    }
    fullscreen_pass(gfx.regions_pass, gfx.regions_framebuffer, gfx.pipe_regions, false);
    timestamp(3);
    fullscreen_pass(gfx.color_pass, gfx.composite_framebuffer, gfx.pipe_composite, false);
    timestamp(4);
    fullscreen_pass(gfx.edges_pass, gfx.edges_framebuffer, gfx.pipe_smaa_edges, true);
    timestamp(5);
    fullscreen_pass(gfx.weights_pass, gfx.weights_framebuffer, gfx.pipe_smaa_weights, true);
    timestamp(6);
    if gfx.supersampled  fullscreen_pass(gfx.color_pass, gfx.antialiased_framebuffer, gfx.pipe_smaa_blend, false);
    timestamp(7);

    // ---- Post: the swapchain image (final pass in the viewport, overlay lines, ImGui). ----
    {
        clear_value: VkClearValue;
        clear_value.color._float32 = gfx.clear_color.component;
        pass_info: VkRenderPassBeginInfo;
        pass_info.renderPass        = gfx.post_pass;
        pass_info.framebuffer       = gfx.post_framebuffers[gfx.image_index];
        pass_info.renderArea.extent = gfx.extent;
        pass_info.clearValueCount   = 1;
        pass_info.pClearValues      = *clear_value;
        vkCmdBeginRenderPass(cmd, *pass_info, .INLINE);

        rect_viewport := VkViewport.{gfx.rect.x, gfx.rect.y, gfx.rect.z, gfx.rect.w, 0, 1};
        rect_scissor: VkRect2D;
        rect_scissor.offset = .{cast(s32) gfx.rect.x, cast(s32) gfx.rect.y};
        rect_scissor.extent = .{cast(u32) gfx.rect.z, cast(u32) gfx.rect.w};
        vkCmdSetViewport(cmd, 0, 1, *rect_viewport);
        vkCmdSetScissor(cmd, 0, 1, *rect_scissor);
        vkCmdBindPipeline(cmd, .GRAPHICS, gfx.pipe_final);
        vkCmdDraw(cmd, 3, 1, 0, 0);
        timestamp(8);

        viewport := VkViewport.{0, 0, cast(float) gfx.extent.width, cast(float) gfx.extent.height, 0, 1};
        scissor: VkRect2D;
        scissor.extent = gfx.extent;
        vkCmdSetViewport(cmd, 0, 1, *viewport);
        vkCmdSetScissor(cmd, 0, 1, *scissor);
        if line_count >= 2 {
            offset: VkDeviceSize = 0;
            vkCmdBindPipeline(cmd, .GRAPHICS, gfx.pipe_lines);
            vkCmdBindVertexBuffers(cmd, 0, 1, *frame.lines.buffer, *offset);
            vkCmdDraw(cmd, 6, cast(u32) (line_count / 2), 0, 0);
        }

        if imgui_draw_data gfx_imgui_record(frame, cmd, imgui_draw_data);
        vkCmdEndRenderPass(cmd);
    }
    timestamp(9);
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
        // Nothing was queued: the fence (already reset) would never be signaled and the
        // next wait on this slot would hang, and present would wait on a semaphore no
        // one signals. Submit only fails on device loss or out of memory, so stop.
        gfx.failure = sprint("vkQueueSubmit failed (%).", result);
        gfx.in_frame = false;
        return;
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

// The window's DPI scale (1 = 96 dpi), as used for line widths and the glow radius.
renderer_dpi_scale :: () -> float {
    return gfx.dpi_scale;
}

// Why the renderer stopped ("" while it works): the GPU was lost or ran out of
// memory in submit or a fence wait. begin_frame returns false from then on.
renderer_failure :: () -> string {
    return gfx.failure;
}

// Name of the GPU in use, e.g. for an "about" line in the UI.
renderer_device_name :: () -> string {
    return gfx.device_name;
}

// Supersampling of the scene, clamped to 1..2 (default: 1.5 on a discrete GPU, 1 on an
// integrated one, or HEARTVIEW_RENDER_SCALE). Takes effect with the next frame.
renderer_set_render_scale :: (scale: float) {
    gfx.render_scale = clamp(scale, RENDER_SCALE_MIN, RENDER_SCALE_MAX);
    gfx.target_width, gfx.target_height = 0, 0;   // recreate the scene targets
}

// The render scale in use (lower than the setting when the scene targets would not fit
// the memory budget) and the MSAA sample count of the scene.
renderer_render_scale :: () -> float {
    if gfx.rect.z <= 0 return gfx.render_scale;
    return cast(float) gfx.target_width / gfx.rect.z;
}
renderer_msaa_samples :: () -> int {
    return gfx.sample_count;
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
    gpu_pass_ms:   [GPU_PASS_COUNT] float = .[-1, -1, -1, -1, -1, -1, -1, -1, -1];   // its parts, GPU_PASS_NAMES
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

// The GPU passes in Frame_Stats.gpu_pass_ms.
GPU_PASS_NAMES :: string.[
    "scene",          // uploads, background, opaque draws (color + G-buffer)
    "xray",           // x-ray ghosts, MSAA resolves
    "regions",        // region summary (regions.hlsl)
    "outlines",       // outlines and glow (composite.hlsl)
    "smaa_edges",
    "smaa_weights",
    "smaa_blend",     // only at a render scale above 1
    "final",          // SMAA blending or the downsample into the swapchain
    "overlay",        // overlay lines, ImGui
];
GPU_PASS_COUNT :: GPU_PASS_NAMES.count;

//
// Internals shared by the src/render/ files.
//

FRAMES_IN_FLIGHT     :: 2;
TIMESTAMPS_PER_FRAME :: GPU_PASS_COUNT + 1;   // the start, then the end of each pass
POST_IMAGE_BINDINGS  :: 10;                   // images of the post set (BIND_* in shaders/common.hlsli)
MIN_VESSEL_WIDTH     :: 1.0;                  // output px: XRAY draws are at least this wide
MAX_FRAME_OBJECTS    :: 255;                  // compact object indices per frame (8 bits in the G-buffer)

SHADE_LIT        :: 0.0;
SHADE_XRAY_GHOST :: 1.0;

// Maps OpenGL clip space (y up, z -1..1) to Vulkan (y down, z 0..1): y' = -y, z' = (z + w) / 2.
VULKAN_CLIP_FIX :: Matrix4.{
    _11 = 1,
    _22 = -1,
    _33 = 0.5, _34 = 0.5,
    _44 = 1,
};

// Must match Frame_Data in shaders/common.hlsli.
Frame_Ubo :: struct {
    view:          Matrix4;
    proj:          Matrix4;
    camera_pos:    Vector3;
    pad:           float;
    light_dir:     Vector3;
    ortho:         float;
    view_back:     Vector3;
    samples:       float;
    viewport:      Vector4;
    output:        Vector4;
    rect:          Vector4;
    place:         Vector4;
    misc:          Vector4;
    aa:            Vector4;
    shading:       Vector4;
    line_color:    Vector4;
    edge:          Vector4;
    xray:          Vector4;
    xray2:         Vector4;
    glow:          Vector4;
    highlight_ids: Vector4;
    highlight_color: [MAX_HIGHLIGHTS] Vector4;
}
#assert size_of(Frame_Ubo) == 448;

// Must match Draw_Push in shaders/common.hlsli.
Draw_Push :: struct {
    model:  Matrix4;
    tint:   Vector4;
    params: Vector4;   // x: shading mode (SHADE_*), y: compact object index, z: 1 = keep the minimum vessel width
}
#assert size_of(Draw_Push) == 96;

Line_Vertex :: struct {
    position: Vector3;
    color:    Vector4;
}

Draw_Item :: struct {
    mesh:     u32;
    model:    Matrix4;
    tint:     Vector4;
    id:       float;   // compact object index (see draw_mesh)
    mode:     float;
    min_width: float;   // 1: keep MIN_VESSEL_WIDTH (XRAY draws)
}

Highlight :: struct {
    id:    u16;
    color: Vector4;
    glow:  bool;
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
    timestamps_written: bool;   // the last submission wrote this slot's GPU timestamps
}

Renderer :: struct {
    initialized: bool;
    window:      Window_Type;
    device_name: string;
    dpi_scale:   float = 1;
    style:       Render_Style;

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

    color_format:     VkFormat;    // swapchain
    color_space:      VkColorSpaceKHR;
    scene_format:     VkFormat;    // scene color (10-bit when available)
    depth_format:     VkFormat;
    samples:          VkSampleCountFlagBits;   // scene MSAA: 8x if supported, else 4x
    sample_count:     int;
    discrete_gpu:     bool;
    max_image_size:   u32;
    render_scale:     float = 1;   // the setting; see gfx_ensure_targets
    scene_pass:       VkRenderPass;
    regions_pass:     VkRenderPass;   // 1x passes (gfx_make_color_pass)
    color_pass:       VkRenderPass;   //   scene format: composite, SMAA blend
    edges_pass:       VkRenderPass;
    weights_pass:     VkRenderPass;
    post_pass:        VkRenderPass;   //   the swapchain image

    // Swapchain and what is sized with it.
    swapchain:        VkSwapchainKHR;
    extent:           VkExtent2D;
    swap_images:      [] VkImage;
    swap_views:       [..] VkImageView;
    post_framebuffers: [..] VkFramebuffer;  // one per swapchain image
    render_finished:  [..] VkSemaphore;    // one per swapchain image
    swapchain_dirty:  bool;
    wanted_width:     s32;
    wanted_height:    s32;

    // Scene targets: the viewport rectangle (rect, swapchain px) at the render scale.
    rect:             Vector4;     // x, y, w, h
    target_width:     u32;
    target_height:    u32;
    supersampled:     bool;        // targets larger than rect: SMAA blend, then downsample
    msaa_color:       Gpu_Image;   // MSAA, resolved into scene_resolved
    gbuffer:          Gpu_Image;   // MSAA RGBA8: oct normal (view space), object id
    depth:            Gpu_Image;   // MSAA, transient (not sampled)
    scene_resolved:   Gpu_Image;   // 1x
    gbuffer_resolved: Gpu_Image;   // 1x average of the G-buffer samples (uniform-pixel test)
    regions:          Gpu_Image;   // region summary (regions.hlsl)
    composite:        Gpu_Image;   // scene + outlines + glow
    smaa_edges:       Gpu_Image;
    smaa_weights:     Gpu_Image;
    antialiased:      Gpu_Image;   // SMAA output when supersampled
    scene_framebuffer:       VkFramebuffer;
    regions_framebuffer:     VkFramebuffer;
    composite_framebuffer:   VkFramebuffer;
    edges_framebuffer:       VkFramebuffer;
    weights_framebuffer:     VkFramebuffer;
    antialiased_framebuffer: VkFramebuffer;
    smaa_area:        Gpu_Image;   // SMAA tables
    smaa_search:      Gpu_Image;
    linear_sampler:   VkSampler;
    point_sampler:    VkSampler;

    frames:           [FRAMES_IN_FLIGHT] Frame_Resources;
    frame_slot:       s32;
    image_index:      u32;
    failure:          string;    // see renderer_failure
    submit_serial:    u64 = 1;   // serial the next submitted frame gets
    completed_serial: u64;       // every frame with serial <= this has finished on the GPU

    // Pipelines.
    frame_set_layout:            VkDescriptorSetLayout;
    scene_layout:                VkPipelineLayout;
    post_set_layout:             VkDescriptorSetLayout;
    post_layout:                 VkPipelineLayout;
    post_set:                    VkDescriptorSet;
    imgui_set_layout:            VkDescriptorSetLayout;
    imgui_layout:                VkPipelineLayout;
    pipe_mesh_opaque:            VkPipeline;
    pipe_mesh_xray:              VkPipeline;
    pipe_regions:                VkPipeline;
    pipe_composite:              VkPipeline;
    pipe_smaa_edges:             VkPipeline;
    pipe_smaa_weights:           VkPipeline;
    pipe_smaa_blend:             VkPipeline;
    pipe_final:                  VkPipeline;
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
    xray_draws:         [..] Draw_Item;
    line_vertices:      [..] Line_Vertex;
    highlights:         [MAX_HIGHLIGHTS] Highlight;
    highlight_count:    int;
    object_index:       [MAX_OBJECT_ID + 1] u8;   // explicit object id -> compact index this frame (0 = not drawn)
    frame_object_ids:   [..] u16;                 // the ids set in object_index, to clear it
    auto_index_count:   int;                      // compact indices handed out this frame

    // ImGui.
    imgui_ready:        bool;
    imgui_frame_open:   bool;
    imgui_font:         Gpu_Image;
    imgui_sampler:      VkSampler;
    imgui_font_set:     VkDescriptorSet;

    // GPU timestamps (TIMESTAMPS_PER_FRAME per frame slot) and frame stats for --bench.
    query_pool:         VkQueryPool;
    timestamp_period:   float;   // ns per tick
    timestamp_mask:     u64;
    stats:              Frame_Stats;
}

gfx: Renderer;

gfx_update_dpi_scale :: () {
    dpi := GetDpiForWindow(gfx.window);
    gfx.dpi_scale = ifx dpi > 0 then cast(float) dpi / 96.0 else 1.0;
}

gfx_write_frame_ubo :: (frame: *Frame_Resources) {
    st := *gfx.style;
    v  := *gfx.view;
    W := cast(float) max(gfx.extent.width, 1);
    H := cast(float) max(gfx.extent.height, 1);
    r := gfx.rect;
    // proj places the view into the window's NDC; the scene targets cover only the
    // rectangle r, so map r's NDC range onto -1..1 (GL NDC, y up), then to Vulkan.
    sx, sy := r.z / W, r.w / H;
    cx := (2 * r.x + r.z) / W - 1;
    cy := 1 - (2 * r.y + r.w) / H;
    unplace := Matrix4_Identity;
    unplace._11 = 1 / sx;  unplace._14 = -cx / sx;
    unplace._22 = 1 / sy;  unplace._24 = -cy / sy;
    proj := VULKAN_CLIP_FIX * unplace * v.proj;
    ortho := abs(v.proj._44 - 1) < 0.001 && abs(v.proj._43) < 0.001;
    scale := cast(float) gfx.target_width / max(r.z, 1);

    data: Frame_Ubo;
    data.view       = v.view;
    data.proj       = proj;
    data.camera_pos = v.camera_pos;
    data.light_dir  = v.light_dir;
    data.ortho      = ifx ortho then 1.0 else 0.0;
    data.view_back  = normalize(Vector3.{v.view._31, v.view._32, v.view._33}, fallback = .{0, 0, 1});
    data.samples    = cast(float) gfx.sample_count;
    tw := cast(float) max(gfx.target_width, 1);
    th := cast(float) max(gfx.target_height, 1);
    data.viewport   = .{tw, th, 1 / tw, 1 / th};
    data.output     = .{W, H, 1 / W, 1 / H};
    data.rect       = r;
    data.place      = .{sx, sy, cx, -cy};   // Vulkan clip y points down
    // Outline width in scene pixels, and how far the outline pass looks for a border:
    // a pixel within width / 2 + 1/2 of one is touched by the line.
    line_px := max(st.line_width * gfx.dpi_scale, 1.0) * scale;
    reach   := clamp(cast(int) ceil(line_px * 0.5 + 0.5), 1, 3);
    data.misc       = .{line_px, max(st.overlay_line_width * gfx.dpi_scale, 0.5), cast(float) reach, st.glow_radius * gfx.dpi_scale * scale};
    data.aa         = .{scale, MIN_VESSEL_WIDTH * 0.5 * scale, 0, 0};
    data.shading    = .{st.ambient, st.diffuse, st.specular, st.rim};
    data.line_color = st.line_color;
    // Crease band: full line below angle + 8 degrees, none above angle - 8 degrees (cosines).
    a  := st.crease_angle_deg * PI / 180;
    da := 8 * PI / 180;
    data.edge       = .{cos(a + da), cos(max(a - da, 0)), st.crease_strength, st.boundary_strength};
    data.xray       = st.xray_color;
    data.xray2      = .{st.xray_line_alpha, st.xray_color_mix, 0, 0};
    data.glow       = .{st.glow_strength, cast(float) gfx.highlight_count, st.highlight_fill, 0};
    for i: 0..gfx.highlight_count - 1 {
        hl := gfx.highlights[i];
        data.highlight_ids.component[i] = cast(float) gfx.object_index[hl.id];   // 0 (never matches) if not drawn
        data.highlight_color[i] = .{hl.color.x, hl.color.y, hl.color.z, ifx hl.glow then 1.0 else 0.0};
    }
    memcpy(frame.ubo.mapped, *data, size_of(Frame_Ubo));
}

// GPU spans of the frame that last used this slot. Called right after its fence was
// waited on, so the results are available.
gfx_read_timestamps :: (frame: *Frame_Resources) {
    if !gfx.query_pool || !frame.timestamps_written return;
    frame.timestamps_written = false;
    ticks: [TIMESTAMPS_PER_FRAME] u64;
    base := cast(u32) gfx.frame_slot * TIMESTAMPS_PER_FRAME;
    if vkGetQueryPoolResults(gfx.device, gfx.query_pool, base, TIMESTAMPS_PER_FRAME, size_of(type_of(ticks)), ticks.data, size_of(u64), ._64_BIT) != .SUCCESS return;
    span :: (a: u64, b: u64) -> float #expand {
        delta := (b - a) & gfx.timestamp_mask;
        return cast(float) (cast(float64) delta * gfx.timestamp_period / 1000000.0);
    }
    gfx.stats.gpu_ms = span(ticks[0], ticks[GPU_PASS_COUNT]);
    for i: 0..GPU_PASS_COUNT - 1  gfx.stats.gpu_pass_ms[i] = span(ticks[i], ticks[i + 1]);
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

gfx_record_mesh_draw :: (cmd: VkCommandBuffer, item: Draw_Item) {
    slot  := *gfx.meshes[item.mesh];
    block := *gfx.blocks[slot.alloc.block];

    push: Draw_Push;
    push.model  = item.model;
    push.tint   = item.tint;
    push.params = .{item.mode, item.id, item.min_width, 0};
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
#import "Windows";
#import "Window_Creation";

user32_lib :: #library,system "user32";
IsIconic        :: (hwnd: HWND) -> BOOL #foreign user32_lib;
GetDpiForWindow :: (hwnd: HWND) -> u32 #foreign user32_lib;
