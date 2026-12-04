// Vulkan instance, device, swapchain, render passes and the scene targets.
//
// The swapchain images are written by the post pass. The scene targets cover the 3D
// viewport rectangle at the render scale (gfx.target_*): MSAA scene color + G-buffer
// (sampled) + transient depth, the 1x resolves of color and G-buffer, then the 1x
// images of the passes after it: regions, composite, SMAA edges and weights, and (at a
// render scale above 1) the anti-aliased image that the post pass downsamples.

Swapchain_Status :: enum u8 { OK; MINIMIZED; FAILED; }

// rg: octahedral view-space normal, b/a: object id low/high byte. RGBA8 UNORM is a
// mandatory 4x MSAA color attachment and sampled format everywhere.
GBUFFER_FORMAT :: VkFormat.R8G8B8A8_UNORM;
REGIONS_FORMAT :: VkFormat.R32_UINT;            // regions.hlsl
EDGES_FORMAT   :: VkFormat.R8G8_UNORM;          // SMAA edges
WEIGHTS_FORMAT :: VkFormat.R8G8B8A8_UNORM;      // SMAA blending weights

// Render scale (supersampling of the scene): 1.5 on a discrete GPU, 1 on an integrated
// one; HEARTVIEW_RENDER_SCALE or renderer_set_render_scale overrides it, within these.
RENDER_SCALE_MIN :: 1.0;
RENDER_SCALE_MAX :: 2.0;
RENDER_SCALE_DISCRETE :: 1.5;
// The scene targets are kept under this size; a larger window gets a lower render scale.
TARGET_BUDGET_BYTES :: 768 * 1024 * 1024;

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
    array_add(*extensions, SURFACE_EXTENSION_NAME.data);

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

#if OS == .WINDOWS {
    SURFACE_EXTENSION_NAME :: VK_KHR_WIN32_SURFACE_EXTENSION_NAME;

    gfx_create_surface :: (window: Window_Type) -> bool, string {
        info: VkWin32SurfaceCreateInfoKHR;
        info.hinstance = GetModuleHandleW(null);
        info.hwnd      = window;
        result := vkCreateWin32SurfaceKHR(gfx.instance, *info, null, *gfx.surface);
        if result != .SUCCESS return false, sprint("vkCreateWin32SurfaceKHR failed (%).", result);
        return true, "";
    }
} else {
    // X11 (Window_Creation's backend on Linux). The Vulkan module has no Xlib surface
    // bindings: the struct is declared here and the function looked up in the instance.
    SURFACE_EXTENSION_NAME :: "VK_KHR_xlib_surface";

    gfx_create_surface :: (window: Window_Type) -> bool, string {
        Xlib_Surface_Create_Info :: struct {
            sType:  VkStructureType = .XLIB_SURFACE_CREATE_INFO_KHR;
            pNext:  *void;
            flags:  u32;
            dpy:    *X11.Display;
            window: X11.Window;
        }
        Create_Xlib_Surface :: #type (instance: VkInstance, info: *Xlib_Surface_Create_Info, allocator: *VkAllocationCallbacks, surface: *VkSurfaceKHR) -> VkResult #c_call;

        create: Create_Xlib_Surface = xx vkGetInstanceProcAddr(gfx.instance, "vkCreateXlibSurfaceKHR");
        if !create return false, "The Vulkan driver has no vkCreateXlibSurfaceKHR (VK_KHR_xlib_surface).";
        info: Xlib_Surface_Create_Info;
        info.dpy    = X11.x_global_display;
        info.window = window;
        result := create(gfx.instance, *info, null, *gfx.surface);
        if result != .SUCCESS return false, sprint("vkCreateXlibSurfaceKHR failed (%).", result);
        return true, "";
    }
}

// Picks a GPU that can draw and present to our surface. Discrete GPUs are preferred;
// set the environment variable HEARTVIEW_GPU=integrated to prefer the integrated one
// (e.g. to check the §1 iGPU performance target on a hybrid laptop).
gfx_pick_device :: () -> bool, string {
    prefer_integrated := get_environment_variable("HEARTVIEW_GPU") == "integrated";

    devices := vkEnumeratePhysicalDevices(gfx.instance);
    defer array_free(devices);
    if !devices.count return false, "No Vulkan GPU found.";

    best_score := -1;
    for device: devices {
        props: VkPhysicalDeviceProperties;
        vkGetPhysicalDeviceProperties(device, *props);
        if props.apiVersion < VK_API_VERSION_1_1 continue;

        if !gfx_device_has_extension(device, VK_KHR_SWAPCHAIN_EXTENSION_NAME) continue;
        // The x-ray pipelines blend the color attachment and leave the G-buffer
        // untouched, which needs per-attachment blend states.
        supported: VkPhysicalDeviceFeatures;
        vkGetPhysicalDeviceFeatures(device, *supported);
        if !supported.independentBlend continue;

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
            gfx.discrete_gpu    = props.deviceType == .DISCRETE_GPU;
        }
    }
    if !gfx.physical_device return false, "No GPU supports Vulkan 1.1 with independent blending and presentation to this window.";

    vkGetPhysicalDeviceMemoryProperties(gfx.physical_device, *gfx.memory_props);

    props: VkPhysicalDeviceProperties;
    vkGetPhysicalDeviceProperties(gfx.physical_device, *props);
    gfx.max_image_size = props.limits.maxImageDimension2D;

    // Depth is only tested in the scene pass (transient); the outline pass doesn't read it.
    gfx.depth_format = .D32_SFLOAT;
    format_props: VkFormatProperties;
    vkGetPhysicalDeviceFormatProperties(gfx.physical_device, .D32_SFLOAT, *format_props);
    if !(format_props.optimalTilingFeatures & .DEPTH_STENCIL_ATTACHMENT_BIT) {
        gfx.depth_format = .D16_UNORM;
    }

    // Scene color: 10 bits per channel so the dark, soft gradients don't band before
    // the post pass dithers them into the 8-bit swapchain.
    gfx.scene_format = .R8G8B8A8_UNORM;
    vkGetPhysicalDeviceFormatProperties(gfx.physical_device, .A2B10G10R10_UNORM_PACK32, *format_props);
    wanted := VkFormatFeatureFlags.COLOR_ATTACHMENT_BIT | .COLOR_ATTACHMENT_BLEND_BIT | .SAMPLED_IMAGE_BIT;
    wanted |= .SAMPLED_IMAGE_FILTER_LINEAR_BIT;   // SMAA samples the composite bilinearly
    if (format_props.optimalTilingFeatures & wanted) == wanted  gfx.scene_format = .A2B10G10R10_UNORM_PACK32;

    // MSAA: 8x on a discrete GPU when every scene attachment supports it as used (the
    // limits, and each format with its usage), else 4x, which Vulkan guarantees for all of
    // them. An integrated GPU shares the system's memory bandwidth; 8x there takes the
    // frame past its 8 ms budget (design.md section 9), so it uses 4x.
    counts := props.limits.framebufferColorSampleCounts & props.limits.framebufferDepthSampleCounts &
              props.limits.sampledImageColorSampleCounts;
    Attachment_Use :: struct { format: VkFormat; usage: VkImageUsageFlags; }
    uses := Attachment_Use.[
        .{gfx.scene_format, .COLOR_ATTACHMENT_BIT | .TRANSIENT_ATTACHMENT_BIT},
        .{GBUFFER_FORMAT,   .COLOR_ATTACHMENT_BIT | .SAMPLED_BIT},
        .{gfx.depth_format, .DEPTH_STENCIL_ATTACHMENT_BIT | .TRANSIENT_ATTACHMENT_BIT},
    ];
    for uses {
        image_props: VkImageFormatProperties;
        if vkGetPhysicalDeviceImageFormatProperties(gfx.physical_device, it.format, ._2D, .OPTIMAL, it.usage, 0, *image_props) == .SUCCESS {
            counts &= image_props.sampleCounts;
        } else {
            counts = 0;
        }
    }
    if gfx.discrete_gpu && (counts & VkSampleCountFlagBits._8_BIT) {
        gfx.samples, gfx.sample_count = VkSampleCountFlagBits._8_BIT, 8;
    } else {
        gfx.samples, gfx.sample_count = VkSampleCountFlagBits._4_BIT, 4;
    }

    gfx.render_scale = ifx gfx.discrete_gpu then RENDER_SCALE_DISCRETE else RENDER_SCALE_MIN;
    text := get_environment_variable("HEARTVIEW_RENDER_SCALE");
    if text.count {
        value, ok, rest := string_to_float(text);
        if ok && !rest.count  gfx.render_scale = clamp(value, RENDER_SCALE_MIN, RENDER_SCALE_MAX);
        else  log_error("HEARTVIEW_RENDER_SCALE wants a number from 1 to 2 (got %).", text);
    }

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
    features.independentBlend = VK_TRUE;   // checked in gfx_pick_device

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

// Pass 1 "scene": MSAA color + G-buffer + depth; color and G-buffer resolved to 1x (the
// resolved G-buffer lets the region pass skip uniform pixels cheaply). Then one 1x
// pass per post-processing step (regions, composite, SMAA edges, SMAA weights, SMAA
// blend at a render scale above 1), and "post", which writes the swapchain image
// (final, overlay lines, ImGui).
gfx_create_render_passes :: () -> bool, string {
    {
        attachments: [5] VkAttachmentDescription;
        for * attachments {
            it.samples        = gfx.samples;
            it.loadOp         = .CLEAR;
            it.storeOp        = .STORE;
            it.stencilLoadOp  = .DONT_CARE;
            it.stencilStoreOp = .DONT_CARE;
            it.initialLayout  = .UNDEFINED;
            it.finalLayout    = .SHADER_READ_ONLY_OPTIMAL;
        }
        attachments[0].format      = gfx.scene_format;          // MSAA color (resolved, then discarded)
        attachments[0].storeOp     = .DONT_CARE;
        attachments[0].finalLayout = .COLOR_ATTACHMENT_OPTIMAL;
        attachments[1].format      = GBUFFER_FORMAT;            // MSAA G-buffer
        attachments[2].format      = gfx.depth_format;          // MSAA depth (transient)
        attachments[2].storeOp     = .DONT_CARE;
        attachments[2].finalLayout = .DEPTH_STENCIL_ATTACHMENT_OPTIMAL;
        attachments[3].format      = gfx.scene_format;          // resolved color
        attachments[3].samples     = ._1_BIT;
        attachments[3].loadOp      = .DONT_CARE;
        attachments[4].format      = GBUFFER_FORMAT;            // resolved G-buffer (sample average)
        attachments[4].samples     = ._1_BIT;
        attachments[4].loadOp      = .DONT_CARE;

        color_refs   := VkAttachmentReference.[.{0, .COLOR_ATTACHMENT_OPTIMAL}, .{1, .COLOR_ATTACHMENT_OPTIMAL}];
        resolve_refs := VkAttachmentReference.[.{3, .COLOR_ATTACHMENT_OPTIMAL}, .{4, .COLOR_ATTACHMENT_OPTIMAL}];
        depth_ref    := VkAttachmentReference.{2, .DEPTH_STENCIL_ATTACHMENT_OPTIMAL};

        subpass: VkSubpassDescription;
        subpass.pipelineBindPoint       = .GRAPHICS;
        subpass.colorAttachmentCount    = color_refs.count;
        subpass.pColorAttachments       = color_refs.data;
        subpass.pResolveAttachments     = resolve_refs.data;
        subpass.pDepthStencilAttachment = *depth_ref;

        // The scene targets are shared by both frames in flight: the previous frame's
        // attachment writes and post-pass reads must finish before this frame writes them,
        // and this frame's writes must be visible to its post passes.
        dependencies: [2] VkSubpassDependency;
        dependencies[0].srcSubpass    = VK_SUBPASS_EXTERNAL;
        dependencies[0].dstSubpass    = 0;
        dependencies[0].srcStageMask  = .COLOR_ATTACHMENT_OUTPUT_BIT | .EARLY_FRAGMENT_TESTS_BIT | .LATE_FRAGMENT_TESTS_BIT | .FRAGMENT_SHADER_BIT;
        dependencies[0].dstStageMask  = .COLOR_ATTACHMENT_OUTPUT_BIT | .EARLY_FRAGMENT_TESTS_BIT | .LATE_FRAGMENT_TESTS_BIT;
        dependencies[0].srcAccessMask = .COLOR_ATTACHMENT_WRITE_BIT | .DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        dependencies[0].dstAccessMask = .COLOR_ATTACHMENT_READ_BIT | .COLOR_ATTACHMENT_WRITE_BIT | .DEPTH_STENCIL_ATTACHMENT_READ_BIT | .DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        dependencies[1].srcSubpass    = 0;
        dependencies[1].dstSubpass    = VK_SUBPASS_EXTERNAL;
        dependencies[1].srcStageMask  = .COLOR_ATTACHMENT_OUTPUT_BIT | .LATE_FRAGMENT_TESTS_BIT;
        dependencies[1].dstStageMask  = .FRAGMENT_SHADER_BIT;
        dependencies[1].srcAccessMask = .COLOR_ATTACHMENT_WRITE_BIT | .DEPTH_STENCIL_ATTACHMENT_WRITE_BIT;
        dependencies[1].dstAccessMask = .SHADER_READ_BIT;

        info: VkRenderPassCreateInfo;
        info.attachmentCount = attachments.count;
        info.pAttachments    = attachments.data;
        info.subpassCount    = 1;
        info.pSubpasses      = *subpass;
        info.dependencyCount = dependencies.count;
        info.pDependencies   = dependencies.data;
        result := vkCreateRenderPass(gfx.device, *info, null, *gfx.scene_pass);
        if result != .SUCCESS return false, sprint("vkCreateRenderPass (scene) failed (%).", result);
    }

    gfx.regions_pass = gfx_make_color_pass(REGIONS_FORMAT, clear = false, final_layout = .SHADER_READ_ONLY_OPTIMAL);
    gfx.color_pass   = gfx_make_color_pass(gfx.scene_format, clear = false, final_layout = .SHADER_READ_ONLY_OPTIMAL);
    gfx.edges_pass   = gfx_make_color_pass(EDGES_FORMAT, clear = true, final_layout = .SHADER_READ_ONLY_OPTIMAL);
    gfx.weights_pass = gfx_make_color_pass(WEIGHTS_FORMAT, clear = true, final_layout = .SHADER_READ_ONLY_OPTIMAL);
    // The swapchain image is cleared: the final pass only covers the 3D viewport (the
    // UI panels cover the rest).
    gfx.post_pass    = gfx_make_color_pass(gfx.color_format, clear = true, final_layout = .PRESENT_SRC_KHR);
    for all_passes()  if !it.*  return false, "vkCreateRenderPass failed.";
    return true, "";
}

gfx_destroy_render_passes :: () {
    if gfx.scene_pass  vkDestroyRenderPass(gfx.device, gfx.scene_pass, null);
    gfx.scene_pass = null;
    for all_passes() {
        if it.*  vkDestroyRenderPass(gfx.device, it.*, null);
        it.* = null;
    }
}

// Creates the swapchain for the current window size, plus its views and framebuffers.
// Returns MINIMIZED when the window has no area.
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

        framebuffer := gfx_make_framebuffer(gfx.post_pass, view, extent.width, extent.height);
        if !framebuffer return .FAILED;
        array_add(*gfx.post_framebuffers, framebuffer);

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
    for gfx.post_framebuffers vkDestroyFramebuffer(gfx.device, it, null);
    for gfx.swap_views        vkDestroyImageView(gfx.device, it, null);
    for gfx.render_finished   vkDestroySemaphore(gfx.device, it, null);
    array_reset(*gfx.post_framebuffers);
    array_reset(*gfx.swap_views);
    array_reset(*gfx.render_finished);
    array_free(gfx.swap_images);
    gfx.swap_images = .[];
    if destroy_handle && gfx.swapchain {
        vkDestroySwapchainKHR(gfx.device, gfx.swapchain, null);
        gfx.swapchain = null;
    }
}

// The scene targets for a viewport of rect_w x rect_h output pixels at the render scale,
// (re)created when that size changes. False if they can't be created (the frame is then
// skipped and retried).
gfx_ensure_targets :: (rect_w: u32, rect_h: u32) -> bool {
    // The render scale, lowered if the targets would not fit the budget or the GPU's
    // image size limit.
    scale := gfx.render_scale;
    bytes_per_pixel := cast(float) (gfx.sample_count * (4 + 4 + 4) + 4 + 4 + 4 + 4 + 2 + 4 + 4);
    pixels := cast(float) rect_w * cast(float) rect_h;
    if pixels * scale * scale * bytes_per_pixel > TARGET_BUDGET_BYTES {
        scale = sqrt(TARGET_BUDGET_BYTES / (pixels * bytes_per_pixel));
    }
    limit := cast(float) gfx.max_image_size;
    scale = min(scale, limit / cast(float) max(rect_w, 1), limit / cast(float) max(rect_h, 1));
    scale = max(scale, RENDER_SCALE_MIN);

    w := min(cast(u32) (cast(float) rect_w * scale + 0.5), gfx.max_image_size);
    h := min(cast(u32) (cast(float) rect_h * scale + 0.5), gfx.max_image_size);
    supersampled := w > rect_w || h > rect_h;
    if gfx.scene_framebuffer && w == gfx.target_width && h == gfx.target_height && supersampled == gfx.supersampled  return true;

    vkDeviceWaitIdle(gfx.device);
    gfx_destroy_targets();
    gfx.supersampled = supersampled;

    sampled :: VkImageUsageFlags.COLOR_ATTACHMENT_BIT | .SAMPLED_BIT;
    ok := gfx_create_image(*gfx.msaa_color, w, h, gfx.scene_format, gfx.samples,
                           .COLOR_ATTACHMENT_BIT | .TRANSIENT_ATTACHMENT_BIT, .COLOR_BIT, transient = true);
    ok = ok && gfx_create_image(*gfx.gbuffer, w, h, GBUFFER_FORMAT, gfx.samples, sampled, .COLOR_BIT);
    ok = ok && gfx_create_image(*gfx.depth, w, h, gfx.depth_format, gfx.samples, transient = true,
                                usage = .DEPTH_STENCIL_ATTACHMENT_BIT | .TRANSIENT_ATTACHMENT_BIT, aspect = .DEPTH_BIT);
    ok = ok && gfx_create_image(*gfx.gbuffer_resolved, w, h, GBUFFER_FORMAT, ._1_BIT, sampled, .COLOR_BIT);
    ok = ok && gfx_create_image(*gfx.scene_resolved, w, h, gfx.scene_format, ._1_BIT, sampled, .COLOR_BIT);
    ok = ok && gfx_create_image(*gfx.regions, w, h, REGIONS_FORMAT, ._1_BIT, sampled, .COLOR_BIT);
    ok = ok && gfx_create_image(*gfx.composite, w, h, gfx.scene_format, ._1_BIT, sampled, .COLOR_BIT);
    ok = ok && gfx_create_image(*gfx.smaa_edges, w, h, EDGES_FORMAT, ._1_BIT, sampled, .COLOR_BIT);
    ok = ok && gfx_create_image(*gfx.smaa_weights, w, h, WEIGHTS_FORMAT, ._1_BIT, sampled, .COLOR_BIT);
    if supersampled  ok = ok && gfx_create_image(*gfx.antialiased, w, h, gfx.scene_format, ._1_BIT, sampled, .COLOR_BIT);
    if !ok {
        gfx_destroy_targets();
        return false;
    }

    {
        views := VkImageView.[gfx.msaa_color.view, gfx.gbuffer.view, gfx.depth.view, gfx.scene_resolved.view, gfx.gbuffer_resolved.view];
        fb_info: VkFramebufferCreateInfo;
        fb_info.renderPass      = gfx.scene_pass;
        fb_info.attachmentCount = views.count;
        fb_info.pAttachments    = views.data;
        fb_info.width           = w;
        fb_info.height          = h;
        fb_info.layers          = 1;
        if vkCreateFramebuffer(gfx.device, *fb_info, null, *gfx.scene_framebuffer) != .SUCCESS {
            gfx.scene_framebuffer = null;
            gfx_destroy_targets();
            return false;
        }
    }
    gfx.regions_framebuffer   = gfx_make_framebuffer(gfx.regions_pass, gfx.regions.view, w, h);
    gfx.composite_framebuffer = gfx_make_framebuffer(gfx.color_pass, gfx.composite.view, w, h);
    gfx.edges_framebuffer     = gfx_make_framebuffer(gfx.edges_pass, gfx.smaa_edges.view, w, h);
    gfx.weights_framebuffer   = gfx_make_framebuffer(gfx.weights_pass, gfx.smaa_weights.view, w, h);
    if supersampled  gfx.antialiased_framebuffer = gfx_make_framebuffer(gfx.color_pass, gfx.antialiased.view, w, h);
    if !gfx.regions_framebuffer || !gfx.composite_framebuffer || !gfx.edges_framebuffer || !gfx.weights_framebuffer ||
       (supersampled && !gfx.antialiased_framebuffer) {
        gfx_destroy_targets();
        return false;
    }
    gfx.target_width, gfx.target_height = w, h;

    // The post passes read the new targets (the GPU is idle here). Without supersampling
    // the anti-aliased binding isn't read; it points at the composite to stay valid.
    {
        antialiased_view := ifx supersampled then gfx.antialiased.view else gfx.composite.view;
        views := VkImageView.[
            gfx.scene_resolved.view, gfx.gbuffer.view, gfx.gbuffer_resolved.view, gfx.regions.view, gfx.composite.view,
            gfx.smaa_edges.view, gfx.smaa_weights.view, gfx.smaa_area.view, gfx.smaa_search.view, antialiased_view,
        ];
        #assert views.count == POST_IMAGE_BINDINGS;
        infos: [POST_IMAGE_BINDINGS] VkDescriptorImageInfo;
        writes: [POST_IMAGE_BINDINGS] VkWriteDescriptorSet;
        for * writes {
            infos[it_index]    = .{null, views[it_index], .SHADER_READ_ONLY_OPTIMAL};
            it.dstSet          = gfx.post_set;
            it.dstBinding      = cast(u32) it_index;
            it.descriptorCount = 1;
            it.descriptorType  = .SAMPLED_IMAGE;
            it.pImageInfo      = *infos[it_index];
        }
        vkUpdateDescriptorSets(gfx.device, writes.count, writes.data, 0, null);
    }
    return true;
}

gfx_destroy_targets :: () {
    for framebuffer: VkFramebuffer.[gfx.scene_framebuffer, gfx.regions_framebuffer, gfx.composite_framebuffer,
                                    gfx.edges_framebuffer, gfx.weights_framebuffer, gfx.antialiased_framebuffer] {
        if framebuffer  vkDestroyFramebuffer(gfx.device, framebuffer, null);
    }
    gfx.scene_framebuffer, gfx.regions_framebuffer, gfx.composite_framebuffer = null, null, null;
    gfx.edges_framebuffer, gfx.weights_framebuffer, gfx.antialiased_framebuffer = null, null, null;
    for image: (*Gpu_Image).[*gfx.msaa_color, *gfx.gbuffer, *gfx.depth, *gfx.scene_resolved, *gfx.gbuffer_resolved,
                             *gfx.regions, *gfx.composite, *gfx.smaa_edges, *gfx.smaa_weights, *gfx.antialiased] {
        gfx_destroy_image(image);
    }
    gfx.target_width, gfx.target_height = 0, 0;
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
    name := get_environment_variable("HEARTVIEW_PRESENT");
    if name.count {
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

// Per-frame-in-flight objects (command buffer, fence, semaphore, frame UBO and its set),
// the post-pass image set with its samplers, the SMAA tables and the timestamp queries.
gfx_create_frame_resources :: () -> bool, string {
    // Pool: one UBO set per frame, the post-pass image set, plus ImGui texture sets.
    pool_sizes := VkDescriptorPoolSize.[
        .{.UNIFORM_BUFFER,         FRAMES_IN_FLIGHT},
        .{.SAMPLED_IMAGE,          POST_IMAGE_BINDINGS},
        .{.SAMPLER,                2},
        .{.COMBINED_IMAGE_SAMPLER, 16},
    ];
    pool_info: VkDescriptorPoolCreateInfo;
    pool_info.flags         = .FREE_DESCRIPTOR_SET_BIT;
    pool_info.maxSets       = FRAMES_IN_FLIGHT + 1 + 16;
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

    // Post passes: one set with every scene target and SMAA table (BIND_* in
    // shaders/common.hlsli), then a bilinear and a nearest sampler (immutable).
    {
        sampler_info: VkSamplerCreateInfo;
        sampler_info.magFilter    = .LINEAR;
        sampler_info.minFilter    = .LINEAR;
        sampler_info.mipmapMode   = .NEAREST;
        sampler_info.addressModeU = .CLAMP_TO_EDGE;
        sampler_info.addressModeV = .CLAMP_TO_EDGE;
        sampler_info.addressModeW = .CLAMP_TO_EDGE;
        if vkCreateSampler(gfx.device, *sampler_info, null, *gfx.linear_sampler) != .SUCCESS return false, "vkCreateSampler failed.";
        sampler_info.magFilter = .NEAREST;
        sampler_info.minFilter = .NEAREST;
        if vkCreateSampler(gfx.device, *sampler_info, null, *gfx.point_sampler) != .SUCCESS return false, "vkCreateSampler failed.";

        bindings: [POST_IMAGE_BINDINGS + 2] VkDescriptorSetLayoutBinding;
        for * bindings {
            it.binding         = cast(u32) it_index;
            it.descriptorType  = .SAMPLED_IMAGE;
            it.descriptorCount = 1;
            it.stageFlags      = .FRAGMENT_BIT;
        }
        bindings[POST_IMAGE_BINDINGS].descriptorType         = .SAMPLER;
        bindings[POST_IMAGE_BINDINGS].pImmutableSamplers     = *gfx.linear_sampler;
        bindings[POST_IMAGE_BINDINGS + 1].descriptorType     = .SAMPLER;
        bindings[POST_IMAGE_BINDINGS + 1].pImmutableSamplers = *gfx.point_sampler;
        post_info: VkDescriptorSetLayoutCreateInfo;
        post_info.bindingCount = bindings.count;
        post_info.pBindings    = bindings.data;
        if vkCreateDescriptorSetLayout(gfx.device, *post_info, null, *gfx.post_set_layout) != .SUCCESS return false, "vkCreateDescriptorSetLayout failed.";
        set_info: VkDescriptorSetAllocateInfo;
        set_info.descriptorPool     = gfx.descriptor_pool;
        set_info.descriptorSetCount = 1;
        set_info.pSetLayouts        = *gfx.post_set_layout;
        if vkAllocateDescriptorSets(gfx.device, *set_info, *gfx.post_set) != .SUCCESS return false, "vkAllocateDescriptorSets failed.";
    }

    // SMAA's precomputed AreaTex and SearchTex (the reference's shaders/smaa/AreaTex.h
    // and SearchTex.h, embedded by build.jai), in the formats the reference uses.
    area := SMAA_AREA_TEX;
    if !gfx_create_texture(*gfx.smaa_area, SMAA_AREA_TEX_WIDTH, SMAA_AREA_TEX_HEIGHT, .R8G8_UNORM, area.data, area.count) {
        return false, "Could not upload the SMAA area texture.";
    }
    search := SMAA_SEARCH_TEX;
    if !gfx_create_texture(*gfx.smaa_search, SMAA_SEARCH_TEX_WIDTH, SMAA_SEARCH_TEX_HEIGHT, .R8_UNORM, search.data, search.count) {
        return false, "Could not upload the SMAA search texture.";
    }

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
        query_info.queryCount = FRAMES_IN_FLIGHT * TIMESTAMPS_PER_FRAME;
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
    gfx_destroy_image(*gfx.smaa_area);
    gfx_destroy_image(*gfx.smaa_search);
    if gfx.linear_sampler   vkDestroySampler(gfx.device, gfx.linear_sampler, null);
    if gfx.point_sampler    vkDestroySampler(gfx.device, gfx.point_sampler, null);
    gfx.linear_sampler, gfx.point_sampler = null, null;
    if gfx.frame_set_layout vkDestroyDescriptorSetLayout(gfx.device, gfx.frame_set_layout, null);
    if gfx.post_set_layout  vkDestroyDescriptorSetLayout(gfx.device, gfx.post_set_layout, null);
    gfx.post_set_layout = null;
    gfx.post_set        = null;   // freed with the pool
    if gfx.descriptor_pool  vkDestroyDescriptorPool(gfx.device, gfx.descriptor_pool, null);
    if gfx.command_pool     vkDestroyCommandPool(gfx.device, gfx.command_pool, null);
    gfx.frame_set_layout = null;
    gfx.descriptor_pool  = null;
    gfx.command_pool     = null;
}

#scope_file

#import "Vulkan";
#import "Window_Creation";
#if OS == .WINDOWS  #import "Windows";
else                X11 :: #import "X11";

VALIDATION_LAYER :: "VK_LAYER_KHRONOS_validation";

all_passes :: () -> [5] *VkRenderPass {
    return .[*gfx.regions_pass, *gfx.color_pass, *gfx.edges_pass, *gfx.weights_pass, *gfx.post_pass];
}

// A render pass with one 1x color attachment, cleared or not (then fully overwritten),
// whose result the following passes sample (or present).
gfx_make_color_pass :: (format: VkFormat, clear: bool, final_layout: VkImageLayout) -> VkRenderPass {
    attachment: VkAttachmentDescription;
    attachment.format         = format;
    attachment.samples        = ._1_BIT;
    attachment.loadOp         = ifx clear then VkAttachmentLoadOp.CLEAR else .DONT_CARE;
    attachment.storeOp        = .STORE;
    attachment.stencilLoadOp  = .DONT_CARE;
    attachment.stencilStoreOp = .DONT_CARE;
    attachment.initialLayout  = .UNDEFINED;
    attachment.finalLayout    = final_layout;

    color_ref := VkAttachmentReference.{0, .COLOR_ATTACHMENT_OPTIMAL};
    subpass: VkSubpassDescription;
    subpass.pipelineBindPoint    = .GRAPHICS;
    subpass.colorAttachmentCount = 1;
    subpass.pColorAttachments    = *color_ref;

    // In: earlier writes of this image done, and the last frame's reads of it (write
    // after read); for the swapchain image also the acquire semaphore's wait stage.
    // Out: the writes are visible to the fragment shaders of the following passes.
    dependencies: [2] VkSubpassDependency;
    dependencies[0].srcSubpass    = VK_SUBPASS_EXTERNAL;
    dependencies[0].dstSubpass    = 0;
    dependencies[0].srcStageMask  = .COLOR_ATTACHMENT_OUTPUT_BIT | .FRAGMENT_SHADER_BIT;
    dependencies[0].dstStageMask  = .COLOR_ATTACHMENT_OUTPUT_BIT | .FRAGMENT_SHADER_BIT;
    dependencies[0].srcAccessMask = .COLOR_ATTACHMENT_WRITE_BIT;
    dependencies[0].dstAccessMask = .COLOR_ATTACHMENT_WRITE_BIT | .SHADER_READ_BIT;
    dependencies[1].srcSubpass    = 0;
    dependencies[1].dstSubpass    = VK_SUBPASS_EXTERNAL;
    dependencies[1].srcStageMask  = .COLOR_ATTACHMENT_OUTPUT_BIT;
    dependencies[1].dstStageMask  = .FRAGMENT_SHADER_BIT;
    dependencies[1].srcAccessMask = .COLOR_ATTACHMENT_WRITE_BIT;
    dependencies[1].dstAccessMask = .SHADER_READ_BIT;

    info: VkRenderPassCreateInfo;
    info.attachmentCount = 1;
    info.pAttachments    = *attachment;
    info.subpassCount    = 1;
    info.pSubpasses      = *subpass;
    info.dependencyCount = dependencies.count;
    info.pDependencies   = dependencies.data;
    pass: VkRenderPass;
    if vkCreateRenderPass(gfx.device, *info, null, *pass) != .SUCCESS return null;
    return pass;
}

gfx_make_framebuffer :: (pass: VkRenderPass, view: VkImageView, width: u32, height: u32) -> VkFramebuffer {
    fb_info: VkFramebufferCreateInfo;
    fb_info.renderPass      = pass;
    fb_info.attachmentCount = 1;
    fb_info.pAttachments    = *view;
    fb_info.width           = width;
    fb_info.height          = height;
    fb_info.layers          = 1;
    framebuffer: VkFramebuffer;
    if vkCreateFramebuffer(gfx.device, *fb_info, null, *framebuffer) != .SUCCESS return null;
    return framebuffer;
}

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
