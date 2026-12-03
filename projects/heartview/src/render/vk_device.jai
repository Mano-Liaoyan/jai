// Vulkan instance, device, swapchain and the render targets that are sized with it
// (4x MSAA color + D32 depth, resolved into the swapchain image).

Swapchain_Status :: enum u8 { OK; MINIMIZED; FAILED; }

gfx_create_instance :: () -> bool, string {
    app: VkApplicationInfo;
    app.pApplicationName   = "heartview";
    app.applicationVersion = VK_MAKE_VERSION(1, 0, 0);
    app.pEngineName        = "heartview";
    app.engineVersion      = VK_MAKE_VERSION(1, 0, 0);
    app.apiVersion         = VK_API_VERSION_1_1;

    extensions: [..] *u8;
    extensions.allocator = temp;
    array_add(*extensions, VK_KHR_SURFACE_EXTENSION_NAME.data);
    array_add(*extensions, VK_KHR_WIN32_SURFACE_EXTENSION_NAME.data);

    layers: [..] *u8;
    layers.allocator = temp;

    use_validation := false;
    #if BUILD_DEBUG {
        // Validation is used when the layer is installed (Vulkan SDK); otherwise silently skipped.
        layer_props := vkEnumerateInstanceLayerProperties();
        defer array_free(layer_props);
        for layer_props {
            if to_string(it.layerName.data) == VALIDATION_LAYER {
                use_validation = true;
                break;
            }
        }
        if use_validation {
            ext_props := vkEnumerateInstanceExtensionProperties(null);
            defer array_free(ext_props);
            has_debug_utils := false;
            for ext_props if to_string(it.extensionName.data) == VK_EXT_DEBUG_UTILS_EXTENSION_NAME has_debug_utils = true;
            if has_debug_utils {
                array_add(*layers, VALIDATION_LAYER.data);
                array_add(*extensions, VK_EXT_DEBUG_UTILS_EXTENSION_NAME.data);
            } else {
                use_validation = false;
            }
        }
    }

    info: VkInstanceCreateInfo;
    info.pApplicationInfo        = *app;
    info.enabledExtensionCount   = cast(u32) extensions.count;
    info.ppEnabledExtensionNames = extensions.data;
    info.enabledLayerCount       = cast(u32) layers.count;
    info.ppEnabledLayerNames     = layers.data;

    result := vkCreateInstance(*info, null, *gfx.instance);
    if result != .SUCCESS return false, sprint("vkCreateInstance failed (%). Is a Vulkan 1.1 driver installed?", result);

    if use_validation {
        create_messenger: PFN_vkCreateDebugUtilsMessengerEXT = xx vkGetInstanceProcAddr(gfx.instance, "vkCreateDebugUtilsMessengerEXT");
        if create_messenger {
            messenger_info: VkDebugUtilsMessengerCreateInfoEXT;
            messenger_info.messageSeverity = .WARNING_BIT_EXT | .ERROR_BIT_EXT;
            messenger_info.messageType     = .GENERAL_BIT_EXT | .VALIDATION_BIT_EXT | .PERFORMANCE_BIT_EXT;
            messenger_info.pfnUserCallback = gfx_debug_callback;
            create_messenger(gfx.instance, *messenger_info, null, *gfx.debug_messenger);
        }
        write_string("[render] Vulkan validation layer enabled.\n", to_standard_error = true);
    }
    return true, "";
}

gfx_destroy_instance :: () {
    if !gfx.instance return;
    if gfx.surface vkDestroySurfaceKHR(gfx.instance, gfx.surface, null);
    gfx.surface = null;
    if gfx.debug_messenger {
        destroy_messenger: PFN_vkDestroyDebugUtilsMessengerEXT = xx vkGetInstanceProcAddr(gfx.instance, "vkDestroyDebugUtilsMessengerEXT");
        if destroy_messenger destroy_messenger(gfx.instance, gfx.debug_messenger, null);
        gfx.debug_messenger = null;
    }
    vkDestroyInstance(gfx.instance, null);
    gfx.instance = null;
}

gfx_create_surface :: (window: Window_Type) -> bool, string {
    info: VkWin32SurfaceCreateInfoKHR;
    info.hinstance = GetModuleHandleW(null);
    info.hwnd      = window;
    result := vkCreateWin32SurfaceKHR(gfx.instance, *info, null, *gfx.surface);
    if result != .SUCCESS return false, sprint("vkCreateWin32SurfaceKHR failed (%).", result);
    return true, "";
}

// Picks a GPU that can draw and present to our surface. Discrete GPUs are preferred;
// set the environment variable HEARTVIEW_GPU=integrated to prefer the integrated one
// (e.g. to check the §1 iGPU performance target on a hybrid laptop).
gfx_pick_device :: () -> bool, string {
    prefer_integrated := false;
    env := _wgetenv(cast(*s16) utf8_to_wide("HEARTVIEW_GPU",, temp));
    if env prefer_integrated = wide_to_utf8(cast(*u16) env,, temp) == "integrated";

    devices := vkEnumeratePhysicalDevices(gfx.instance);
    defer array_free(devices);
    if !devices.count return false, "No Vulkan GPU found.";

    best_score := -1;
    for device: devices {
        props: VkPhysicalDeviceProperties;
        vkGetPhysicalDeviceProperties(device, *props);
        if props.apiVersion < VK_API_VERSION_1_1 continue;

        if !gfx_device_has_extension(device, VK_KHR_SWAPCHAIN_EXTENSION_NAME) continue;

        families := vkGetPhysicalDeviceQueueFamilyProperties(device);
        defer array_free(families);
        family := -1;
        for families {
            if !(it.queueFlags & .GRAPHICS_BIT) continue;
            present: VkBool32;
            vkGetPhysicalDeviceSurfaceSupportKHR(device, cast(u32) it_index, gfx.surface, *present);
            if present {
                family = it_index;
                break;
            }
        }
        if family < 0 continue;

        score := 0;
        if props.deviceType == .DISCRETE_GPU   score = ifx prefer_integrated then 1 else 2;
        if props.deviceType == .INTEGRATED_GPU score = ifx prefer_integrated then 2 else 1;
        if score > best_score {
            best_score          = score;
            gfx.physical_device = device;
            gfx.queue_family    = cast(u32) family;
            gfx.device_name     = copy_string(to_string(props.deviceName.data));
        }
    }
    if !gfx.physical_device return false, "No GPU supports Vulkan 1.1 with presentation to this window.";

    vkGetPhysicalDeviceMemoryProperties(gfx.physical_device, *gfx.memory_props);

    props: VkPhysicalDeviceProperties;
    vkGetPhysicalDeviceProperties(gfx.physical_device, *props);
    counts := props.limits.framebufferColorSampleCounts & props.limits.framebufferDepthSampleCounts;
    gfx.samples = ._1_BIT;
    if WANTED_MSAA >= 2 && (counts & ._2_BIT) gfx.samples = ._2_BIT;
    if WANTED_MSAA >= 4 && (counts & ._4_BIT) gfx.samples = ._4_BIT;

    gfx.depth_format = .D32_SFLOAT;
    format_props: VkFormatProperties;
    vkGetPhysicalDeviceFormatProperties(gfx.physical_device, .D32_SFLOAT, *format_props);
    if !(format_props.optimalTilingFeatures & .DEPTH_STENCIL_ATTACHMENT_BIT) gfx.depth_format = .D16_UNORM;

    // Surface format: plain UNORM BGRA/RGBA, so colors reach the screen unchanged.
    formats := vkGetPhysicalDeviceSurfaceFormatsKHR(gfx.physical_device, gfx.surface);
    defer array_free(formats);
    if !formats.count return false, "The window surface reports no formats.";
    chosen := formats[0];
    if chosen.format == .UNDEFINED chosen = .{.B8G8R8A8_UNORM, .COLOR_SPACE_SRGB_NONLINEAR_KHR};
    for formats {
        if it.colorSpace != .COLOR_SPACE_SRGB_NONLINEAR_KHR continue;
        if it.format == .B8G8R8A8_UNORM || it.format == .R8G8B8A8_UNORM {
            chosen = it;
            break;
        }
    }
    gfx.color_format = chosen.format;
    gfx.color_space  = chosen.colorSpace;
    return true, "";
}

gfx_create_device :: () -> bool, string {
    priority := 1.0;
    queue_info: VkDeviceQueueCreateInfo;
    queue_info.queueFamilyIndex = gfx.queue_family;
    queue_info.queueCount       = 1;
    queue_info.pQueuePriorities = *priority;

    extensions := (*u8).[VK_KHR_SWAPCHAIN_EXTENSION_NAME.data];
    features: VkPhysicalDeviceFeatures;

    info: VkDeviceCreateInfo;
    info.queueCreateInfoCount    = 1;
    info.pQueueCreateInfos       = *queue_info;
    info.enabledExtensionCount   = extensions.count;
    info.ppEnabledExtensionNames = extensions.data;
    info.pEnabledFeatures        = *features;

    result := vkCreateDevice(gfx.physical_device, *info, null, *gfx.device);
    if result != .SUCCESS return false, sprint("vkCreateDevice failed (%).", result);
    vkGetDeviceQueue(gfx.device, gfx.queue_family, 0, *gfx.queue);

    pool_info: VkCommandPoolCreateInfo;
    pool_info.flags            = .RESET_COMMAND_BUFFER_BIT;
    pool_info.queueFamilyIndex = gfx.queue_family;
    result = vkCreateCommandPool(gfx.device, *pool_info, null, *gfx.command_pool);
    if result != .SUCCESS return false, sprint("vkCreateCommandPool failed (%).", result);
    return true, "";
}

gfx_create_render_pass :: () -> bool, string {
    msaa := gfx.samples != ._1_BIT;

    attachments: [3] VkAttachmentDescription;
    color := *attachments[0];
    color.format         = gfx.color_format;
    color.samples        = gfx.samples;
    color.loadOp         = .CLEAR;
    color.storeOp        = ifx msaa then VkAttachmentStoreOp.DONT_CARE else .STORE;
    color.stencilLoadOp  = .DONT_CARE;
    color.stencilStoreOp = .DONT_CARE;
    color.initialLayout  = .UNDEFINED;
    color.finalLayout    = ifx msaa then VkImageLayout.COLOR_ATTACHMENT_OPTIMAL else .PRESENT_SRC_KHR;

    depth := *attachments[1];
    depth.format         = gfx.depth_format;
    depth.samples        = gfx.samples;
    depth.loadOp         = .CLEAR;
    depth.storeOp        = .DONT_CARE;
    depth.stencilLoadOp  = .DONT_CARE;
    depth.stencilStoreOp = .DONT_CARE;
    depth.initialLayout  = .UNDEFINED;
    depth.finalLayout    = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL;

    resolve := *attachments[2];
    resolve.format         = gfx.color_format;
    resolve.samples        = ._1_BIT;
    resolve.loadOp         = .DONT_CARE;
    resolve.storeOp        = .STORE;
    resolve.stencilLoadOp  = .DONT_CARE;
    resolve.stencilStoreOp = .DONT_CARE;
    resolve.initialLayout  = .UNDEFINED;
    resolve.finalLayout    = .PRESENT_SRC_KHR;

    color_ref   := VkAttachmentReference.{0, .COLOR_ATTACHMENT_OPTIMAL};
    depth_ref   := VkAttachmentReference.{1, .DEPTH_STENCIL_ATTACHMENT_OPTIMAL};
    resolve_ref := VkAttachmentReference.{2, .COLOR_ATTACHMENT_OPTIMAL};

    subpass: VkSubpassDescription;
    subpass.pipelineBindPoint       = .GRAPHICS;
    subpass.colorAttachmentCount    = 1;
    subpass.pColorAttachments       = *color_ref;
    subpass.pDepthStencilAttachment = *depth_ref;
    if msaa subpass.pResolveAttachments = *resolve_ref;

    // The MSAA color and depth images are shared by both frames in flight, so the
    // previous frame's attachment writes must finish before this frame's.
    dependency: VkSubpassDependency;
    dependency.srcSubpass    = VK_SUBPASS_EXTERNAL;
    dependency.dstSubpass    = 0;
    dependency.srcStageMask  = .COLOR_ATTACHMENT_OUTPUT_BIT | .EARLY_FRAGMENT_TESTS_BIT | .LATE_FRAGMENT_TESTS_BIT;
    dependency.dstStageMask  = .COLOR_ATTACHMENT_OUTPUT_BIT | .EARLY_FRAGMENT_TESTS_BIT | .LATE_FRAGMENT_TESTS_BIT;
    dependency.srcAccessMask = .COLOR_ATTACHMENT_WRITE_BIT | .DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
    dependency.dstAccessMask = .COLOR_ATTACHMENT_READ_BIT | .COLOR_ATTACHMENT_WRITE_BIT | .DEPTH_STENCIL_ATTACHMENT_READ_BIT | .DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;

    gfx.attachment_count = cast(u32) ifx msaa then 3 else 2;

    info: VkRenderPassCreateInfo;
    info.attachmentCount = gfx.attachment_count;
    info.pAttachments    = attachments.data;
    info.subpassCount    = 1;
    info.pSubpasses      = *subpass;
    info.dependencyCount = 1;
    info.pDependencies   = *dependency;
    result := vkCreateRenderPass(gfx.device, *info, null, *gfx.render_pass);
    if result != .SUCCESS return false, sprint("vkCreateRenderPass failed (%).", result);
    return true, "";
}

// Creates the swapchain for the current window size, plus its views, framebuffers and
// the MSAA/depth targets. Returns MINIMIZED when the window has no area.
gfx_create_swapchain :: () -> Swapchain_Status {
    caps: VkSurfaceCapabilitiesKHR;
    result := vkGetPhysicalDeviceSurfaceCapabilitiesKHR(gfx.physical_device, gfx.surface, *caps);
    if result != .SUCCESS return .FAILED;

    extent := caps.currentExtent;
    if extent.width == U32_MAX {
        extent.width  = cast(u32) clamp(gfx.wanted_width,  cast(s32) caps.minImageExtent.width,  cast(s32) caps.maxImageExtent.width);
        extent.height = cast(u32) clamp(gfx.wanted_height, cast(s32) caps.minImageExtent.height, cast(s32) caps.maxImageExtent.height);
    }
    if extent.width == 0 || extent.height == 0 return .MINIMIZED;

    image_count := caps.minImageCount + 1;
    if caps.maxImageCount > 0 && image_count > caps.maxImageCount image_count = caps.maxImageCount;

    composite := VkCompositeAlphaFlagBitsKHR.OPAQUE_BIT_KHR;
    if !(caps.supportedCompositeAlpha & .OPAQUE_BIT_KHR) {
        for bit: VkCompositeAlphaFlagBitsKHR.[.INHERIT_BIT_KHR, .PRE_MULTIPLIED_BIT_KHR, .POST_MULTIPLIED_BIT_KHR] {
            if caps.supportedCompositeAlpha & bit { composite = bit; break; }
        }
    }

    old := gfx.swapchain;
    info: VkSwapchainCreateInfoKHR;
    info.surface          = gfx.surface;
    info.minImageCount    = image_count;
    info.imageFormat      = gfx.color_format;
    info.imageColorSpace  = gfx.color_space;
    info.imageExtent      = extent;
    info.imageArrayLayers = 1;
    info.imageUsage       = .COLOR_ATTACHMENT_BIT;
    info.imageSharingMode = .EXCLUSIVE;
    info.preTransform     = caps.currentTransform;
    info.compositeAlpha   = composite;
    info.presentMode      = gfx_choose_present_mode();
    info.clipped          = VK_TRUE;
    info.oldSwapchain     = old;
    result = vkCreateSwapchainKHR(gfx.device, *info, null, *gfx.swapchain);
    if old vkDestroySwapchainKHR(gfx.device, old, null);
    if result != .SUCCESS {
        gfx.swapchain = null;
        return .FAILED;
    }
    gfx.extent = extent;

    gfx.swap_images = vkGetSwapchainImagesKHR(gfx.device, gfx.swapchain);

    msaa := gfx.samples != ._1_BIT;
    if msaa {
        if !gfx_create_image(*gfx.msaa_color, extent.width, extent.height, gfx.color_format, gfx.samples,
                             .COLOR_ATTACHMENT_BIT | .TRANSIENT_ATTACHMENT_BIT, .COLOR_BIT, transient = true) return .FAILED;
    }
    if !gfx_create_image(*gfx.depth, extent.width, extent.height, gfx.depth_format, gfx.samples,
                         .DEPTH_STENCIL_ATTACHMENT_BIT | .TRANSIENT_ATTACHMENT_BIT, .DEPTH_BIT, transient = true) return .FAILED;

    semaphore_info: VkSemaphoreCreateInfo;
    for image: gfx.swap_images {
        view_info: VkImageViewCreateInfo;
        view_info.image    = image;
        view_info.viewType = ._2D;
        view_info.format   = gfx.color_format;
        view_info.subresourceRange = .{aspectMask = .COLOR_BIT, levelCount = 1, layerCount = 1};
        view: VkImageView;
        if vkCreateImageView(gfx.device, *view_info, null, *view) != .SUCCESS return .FAILED;
        array_add(*gfx.swap_views, view);

        views: [3] VkImageView;
        if msaa {
            views[0] = gfx.msaa_color.view;
            views[1] = gfx.depth.view;
            views[2] = view;
        } else {
            views[0] = view;
            views[1] = gfx.depth.view;
        }
        fb_info: VkFramebufferCreateInfo;
        fb_info.renderPass      = gfx.render_pass;
        fb_info.attachmentCount = gfx.attachment_count;
        fb_info.pAttachments    = views.data;
        fb_info.width           = extent.width;
        fb_info.height          = extent.height;
        fb_info.layers          = 1;
        framebuffer: VkFramebuffer;
        if vkCreateFramebuffer(gfx.device, *fb_info, null, *framebuffer) != .SUCCESS return .FAILED;
        array_add(*gfx.framebuffers, framebuffer);

        semaphore: VkSemaphore;
        if vkCreateSemaphore(gfx.device, *semaphore_info, null, *semaphore) != .SUCCESS return .FAILED;
        array_add(*gfx.render_finished, semaphore);
    }

    gfx.swapchain_dirty = false;
    return .OK;
}

// Destroys everything sized with the swapchain. The swapchain handle itself is kept
// (as oldSwapchain for the next one) unless destroy_handle is set.
gfx_destroy_swapchain :: (destroy_handle: bool) {
    for gfx.framebuffers    vkDestroyFramebuffer(gfx.device, it, null);
    for gfx.swap_views      vkDestroyImageView(gfx.device, it, null);
    for gfx.render_finished vkDestroySemaphore(gfx.device, it, null);
    array_reset(*gfx.framebuffers);
    array_reset(*gfx.swap_views);
    array_reset(*gfx.render_finished);
    array_free(gfx.swap_images);
    gfx.swap_images = .[];
    gfx_destroy_image(*gfx.msaa_color);
    gfx_destroy_image(*gfx.depth);
    if destroy_handle && gfx.swapchain {
        vkDestroySwapchainKHR(gfx.device, gfx.swapchain, null);
        gfx.swapchain = null;
    }
}

// MAILBOX when the driver has it, else FIFO. FIFO makes vkAcquire / the frame fence wait
// for the presentation engine, and on a hybrid laptop where the discrete GPU's frames
// are copied to a display driven by the integrated GPU that engine can return images
// at a few Hz (measured with --bench: FIFO 50-550 ms frames on the NVIDIA GPU of the
// dev laptop; MAILBOX plus the frame cap: none over 16.7 ms). MAILBOX never blocks and
// never tears; the main loop caps the frame rate itself (frame pacing in main.jai).
// HEARTVIEW_PRESENT=fifo|mailbox|immediate overrides the choice when the mode is
// supported (for comparisons).
gfx_choose_present_mode :: () -> VkPresentModeKHR {
    modes := vkGetPhysicalDeviceSurfacePresentModesKHR(gfx.physical_device, gfx.surface);
    defer array_free(modes);
    supported :: (mode: VkPresentModeKHR) -> bool #expand {
        for modes if it == mode return true;
        return false;
    }

    wanted := VkPresentModeKHR.MAILBOX_KHR;
    env := _wgetenv(cast(*s16) utf8_to_wide("HEARTVIEW_PRESENT",, temp));
    if env {
        name := wide_to_utf8(cast(*u16) env,, temp);
        if name == "fifo"       wanted = .FIFO_KHR;
        if name == "immediate"  wanted = .IMMEDIATE_KHR;
    }
    mode := ifx supported(wanted) then wanted else .FIFO_KHR;   // FIFO is always supported
    gfx.stats.present_mode = ifx mode == .MAILBOX_KHR then "MAILBOX" else ifx mode == .IMMEDIATE_KHR then "IMMEDIATE" else "FIFO";
    return mode;
}

gfx_recreate_swapchain :: () -> Swapchain_Status {
    gfx.stats.swapchain_recreates += 1;
    vkDeviceWaitIdle(gfx.device);
    gfx_destroy_swapchain(destroy_handle = false);
    status := gfx_create_swapchain();
    if status != .OK {
        // Keep trying on the next begin_frame (e.g. while the window is minimized).
        gfx_destroy_swapchain(destroy_handle = true);
        gfx.swapchain_dirty = true;
    }
    return status;
}

// Per-frame-in-flight objects: command buffer, fence, semaphore, frame UBO and its set.
gfx_create_frame_resources :: () -> bool, string {
    // Pool: one UBO set per frame, plus ImGui texture sets.
    pool_sizes := VkDescriptorPoolSize.[
        .{.UNIFORM_BUFFER,         FRAMES_IN_FLIGHT},
        .{.COMBINED_IMAGE_SAMPLER, 16},
    ];
    pool_info: VkDescriptorPoolCreateInfo;
    pool_info.flags         = .FREE_DESCRIPTOR_SET_BIT;
    pool_info.maxSets       = FRAMES_IN_FLIGHT + 16;
    pool_info.poolSizeCount = pool_sizes.count;
    pool_info.pPoolSizes    = pool_sizes.data;
    if vkCreateDescriptorPool(gfx.device, *pool_info, null, *gfx.descriptor_pool) != .SUCCESS return false, "vkCreateDescriptorPool failed.";

    // The frame UBO layout is needed here and by the pipelines.
    binding: VkDescriptorSetLayoutBinding;
    binding.binding         = 0;
    binding.descriptorType  = .UNIFORM_BUFFER;
    binding.descriptorCount = 1;
    binding.stageFlags      = .VERTEX_BIT | .FRAGMENT_BIT;
    layout_info: VkDescriptorSetLayoutCreateInfo;
    layout_info.bindingCount = 1;
    layout_info.pBindings    = *binding;
    if vkCreateDescriptorSetLayout(gfx.device, *layout_info, null, *gfx.frame_set_layout) != .SUCCESS return false, "vkCreateDescriptorSetLayout failed.";

    for * frame: gfx.frames {
        alloc_info: VkCommandBufferAllocateInfo;
        alloc_info.commandPool        = gfx.command_pool;
        alloc_info.level              = .PRIMARY;
        alloc_info.commandBufferCount = 1;
        if vkAllocateCommandBuffers(gfx.device, *alloc_info, *frame.cmd) != .SUCCESS return false, "vkAllocateCommandBuffers failed.";

        fence_info: VkFenceCreateInfo;
        fence_info.flags = .SIGNALED_BIT;
        if vkCreateFence(gfx.device, *fence_info, null, *frame.fence) != .SUCCESS return false, "vkCreateFence failed.";

        semaphore_info: VkSemaphoreCreateInfo;
        if vkCreateSemaphore(gfx.device, *semaphore_info, null, *frame.image_available) != .SUCCESS return false, "vkCreateSemaphore failed.";

        if !gfx_host_buffer_ensure(*frame.ubo, size_of(Frame_Ubo), .UNIFORM_BUFFER_BIT) return false, "Could not create the frame uniform buffer.";

        set_info: VkDescriptorSetAllocateInfo;
        set_info.descriptorPool     = gfx.descriptor_pool;
        set_info.descriptorSetCount = 1;
        set_info.pSetLayouts        = *gfx.frame_set_layout;
        if vkAllocateDescriptorSets(gfx.device, *set_info, *frame.ubo_set) != .SUCCESS return false, "vkAllocateDescriptorSets failed.";

        buffer_info := VkDescriptorBufferInfo.{frame.ubo.buffer, 0, size_of(Frame_Ubo)};
        write: VkWriteDescriptorSet;
        write.dstSet          = frame.ubo_set;
        write.dstBinding      = 0;
        write.descriptorCount = 1;
        write.descriptorType  = .UNIFORM_BUFFER;
        write.pBufferInfo     = *buffer_info;
        vkUpdateDescriptorSets(gfx.device, 1, *write, 0, null);
    }

    // GPU timestamps for --bench: optional, skipped if the queue can't write them.
    families := vkGetPhysicalDeviceQueueFamilyProperties(gfx.physical_device);
    defer array_free(families);
    valid_bits := ifx gfx.queue_family < cast(u32) families.count then families[gfx.queue_family].timestampValidBits else 0;
    props: VkPhysicalDeviceProperties;
    vkGetPhysicalDeviceProperties(gfx.physical_device, *props);
    if valid_bits > 0 && props.limits.timestampPeriod > 0 {
        query_info: VkQueryPoolCreateInfo;
        query_info.queryType  = .TIMESTAMP;
        query_info.queryCount = FRAMES_IN_FLIGHT * 2;
        if vkCreateQueryPool(gfx.device, *query_info, null, *gfx.query_pool) != .SUCCESS  gfx.query_pool = null;
        gfx.timestamp_period = props.limits.timestampPeriod;
        gfx.timestamp_mask   = ifx valid_bits >= 64 then U64_MAX else (cast(u64) 1 << valid_bits) - 1;
    }
    return true, "";
}

gfx_destroy_frame_resources :: () {
    for * frame: gfx.frames {
        if frame.fence           vkDestroyFence(gfx.device, frame.fence, null);
        if frame.image_available vkDestroySemaphore(gfx.device, frame.image_available, null);
        gfx_host_buffer_destroy(*frame.ubo);
        gfx_host_buffer_destroy(*frame.staging);
        gfx_host_buffer_destroy(*frame.lines);
        gfx_host_buffer_destroy(*frame.imgui_vertices);
        gfx_host_buffer_destroy(*frame.imgui_indices);
        frame.* = .{};
    }
    if gfx.query_pool       vkDestroyQueryPool(gfx.device, gfx.query_pool, null);
    gfx.query_pool = null;
    if gfx.frame_set_layout vkDestroyDescriptorSetLayout(gfx.device, gfx.frame_set_layout, null);
    if gfx.descriptor_pool  vkDestroyDescriptorPool(gfx.device, gfx.descriptor_pool, null);
    if gfx.command_pool     vkDestroyCommandPool(gfx.device, gfx.command_pool, null);
    gfx.frame_set_layout = null;
    gfx.descriptor_pool  = null;
    gfx.command_pool     = null;
}

#scope_file

#import "Vulkan";
#import "Windows";
#import "Window_Creation";
#import "Windows_Utf8";

VALIDATION_LAYER :: "VK_LAYER_KHRONOS_validation";

gfx_device_has_extension :: (device: VkPhysicalDevice, name: string) -> bool {
    props := vkEnumerateDeviceExtensionProperties(device, null);
    defer array_free(props);
    for props if to_string(it.extensionName.data) == name return true;
    return false;
}

gfx_debug_callback :: (severity: VkDebugUtilsMessageSeverityFlagBitsEXT, types: VkDebugUtilsMessageTypeFlagsEXT,
                       data: *VkDebugUtilsMessengerCallbackDataEXT, user_data: *void) -> VkBool32 #c_call {
    push_context {
        kind := ifx severity & .ERROR_BIT_EXT then "ERROR" else "WARNING";
        message := ifx data && data.pMessage then to_string(data.pMessage) else "(no message)";
        write_strings("[vulkan ", kind, "] ", message, "\n", to_standard_error = true);
    }
    return VK_FALSE;
}
