package vk_backend

// Per-Backend Vulkan function dispatch table. Each Backend loads its own
// instance and device entry points directly via vkGetInstanceProcAddr /
// vkGetDeviceProcAddr so multiple Backends (including different API
// versions in concurrent tests) never mutate vendor:vulkan's globals.

import vk "vendor:vulkan"

// Vk_Dispatch holds every Vulkan procedure pointer called by vk_backend.
// Populated in three phases: vk_dispatch_load_global before CreateInstance,
// vk_dispatch_load_instance after CreateInstance, and vk_dispatch_load_device
// after CreateDevice.
Vk_Dispatch :: struct {
	// Global procedures (resolved with nil instance).
	GetInstanceProcAddr:              vk.ProcGetInstanceProcAddr,
	EnumerateInstanceVersion:         vk.ProcEnumerateInstanceVersion,
	EnumerateInstanceLayerProperties: vk.ProcEnumerateInstanceLayerProperties,
	CreateInstance:                   vk.ProcCreateInstance,

	// Instance procedures (resolved with live instance).
	GetDeviceProcAddr:                      vk.ProcGetDeviceProcAddr,
	DestroyInstance:                        vk.ProcDestroyInstance,
	EnumeratePhysicalDevices:               vk.ProcEnumeratePhysicalDevices,
	EnumerateDeviceExtensionProperties:     vk.ProcEnumerateDeviceExtensionProperties,
	GetPhysicalDeviceProperties:            vk.ProcGetPhysicalDeviceProperties,
	GetPhysicalDeviceProperties2:           vk.ProcGetPhysicalDeviceProperties2,
	GetPhysicalDeviceQueueFamilyProperties:  vk.ProcGetPhysicalDeviceQueueFamilyProperties,
	GetPhysicalDeviceFeatures2:             vk.ProcGetPhysicalDeviceFeatures2,
	GetPhysicalDeviceMemoryProperties:      vk.ProcGetPhysicalDeviceMemoryProperties,
	GetPhysicalDeviceFormatProperties:      vk.ProcGetPhysicalDeviceFormatProperties,
	CreateDevice:                           vk.ProcCreateDevice,
	CreateWaylandSurfaceKHR:                vk.ProcCreateWaylandSurfaceKHR,
	CreateAndroidSurfaceKHR:                vk.ProcCreateAndroidSurfaceKHR,
	DestroySurfaceKHR:                      vk.ProcDestroySurfaceKHR,
	GetPhysicalDeviceSurfaceSupportKHR:     vk.ProcGetPhysicalDeviceSurfaceSupportKHR,
	GetPhysicalDeviceSurfaceFormatsKHR:     vk.ProcGetPhysicalDeviceSurfaceFormatsKHR,
	GetPhysicalDeviceSurfaceCapabilitiesKHR: vk.ProcGetPhysicalDeviceSurfaceCapabilitiesKHR,
	GetPhysicalDeviceSurfacePresentModesKHR: vk.ProcGetPhysicalDeviceSurfacePresentModesKHR,
	CreateDebugUtilsMessengerEXT:           vk.ProcCreateDebugUtilsMessengerEXT,
	DestroyDebugUtilsMessengerEXT:          vk.ProcDestroyDebugUtilsMessengerEXT,

	// Device procedures (resolved with live device).
	DestroyDevice:               vk.ProcDestroyDevice,
	GetDeviceQueue:              vk.ProcGetDeviceQueue,
	DeviceWaitIdle:              vk.ProcDeviceWaitIdle,
	QueueSubmit:                 vk.ProcQueueSubmit,
	QueueWaitIdle:               vk.ProcQueueWaitIdle,
	QueuePresentKHR:             vk.ProcQueuePresentKHR,
	CreateSwapchainKHR:          vk.ProcCreateSwapchainKHR,
	DestroySwapchainKHR:         vk.ProcDestroySwapchainKHR,
	GetSwapchainImagesKHR:       vk.ProcGetSwapchainImagesKHR,
	AcquireNextImageKHR:         vk.ProcAcquireNextImageKHR,
	CreateBuffer:                vk.ProcCreateBuffer,
	DestroyBuffer:               vk.ProcDestroyBuffer,
	GetBufferMemoryRequirements: vk.ProcGetBufferMemoryRequirements,
	BindBufferMemory:            vk.ProcBindBufferMemory,
	CreateImage:                 vk.ProcCreateImage,
	DestroyImage:                vk.ProcDestroyImage,
	GetImageMemoryRequirements:  vk.ProcGetImageMemoryRequirements,
	BindImageMemory:             vk.ProcBindImageMemory,
	AllocateMemory:              vk.ProcAllocateMemory,
	FreeMemory:                  vk.ProcFreeMemory,
	MapMemory:                   vk.ProcMapMemory,
	UnmapMemory:                 vk.ProcUnmapMemory,
	CreateImageView:             vk.ProcCreateImageView,
	DestroyImageView:            vk.ProcDestroyImageView,
	CreateSampler:               vk.ProcCreateSampler,
	DestroySampler:              vk.ProcDestroySampler,
	CreateShaderModule:          vk.ProcCreateShaderModule,
	DestroyShaderModule:         vk.ProcDestroyShaderModule,
	CreateCommandPool:           vk.ProcCreateCommandPool,
	DestroyCommandPool:          vk.ProcDestroyCommandPool,
	ResetCommandPool:            vk.ProcResetCommandPool,
	AllocateCommandBuffers:      vk.ProcAllocateCommandBuffers,
	BeginCommandBuffer:          vk.ProcBeginCommandBuffer,
	EndCommandBuffer:            vk.ProcEndCommandBuffer,
	CreateFence:                 vk.ProcCreateFence,
	DestroyFence:                vk.ProcDestroyFence,
	WaitForFences:               vk.ProcWaitForFences,
	ResetFences:                 vk.ProcResetFences,
	CreateSemaphore:             vk.ProcCreateSemaphore,
	DestroySemaphore:            vk.ProcDestroySemaphore,
	CreateDescriptorSetLayout:   vk.ProcCreateDescriptorSetLayout,
	DestroyDescriptorSetLayout:  vk.ProcDestroyDescriptorSetLayout,
	CreateDescriptorPool:        vk.ProcCreateDescriptorPool,
	DestroyDescriptorPool:       vk.ProcDestroyDescriptorPool,
	AllocateDescriptorSets:      vk.ProcAllocateDescriptorSets,
	FreeDescriptorSets:          vk.ProcFreeDescriptorSets,
	UpdateDescriptorSets:        vk.ProcUpdateDescriptorSets,
	CreatePipelineLayout:        vk.ProcCreatePipelineLayout,
	DestroyPipelineLayout:       vk.ProcDestroyPipelineLayout,
	CreateGraphicsPipelines:     vk.ProcCreateGraphicsPipelines,
	DestroyPipeline:             vk.ProcDestroyPipeline,
	CreateRenderPass:            vk.ProcCreateRenderPass,
	DestroyRenderPass:           vk.ProcDestroyRenderPass,
	CreateFramebuffer:           vk.ProcCreateFramebuffer,
	DestroyFramebuffer:          vk.ProcDestroyFramebuffer,
	CmdPipelineBarrier:          vk.ProcCmdPipelineBarrier,
	CmdCopyBuffer:               vk.ProcCmdCopyBuffer,
	CmdCopyBufferToImage:        vk.ProcCmdCopyBufferToImage,
	CmdCopyImage:                vk.ProcCmdCopyImage,
	CmdCopyImageToBuffer:        vk.ProcCmdCopyImageToBuffer,
	CmdBeginRenderPass:          vk.ProcCmdBeginRenderPass,
	CmdEndRenderPass:            vk.ProcCmdEndRenderPass,
	CmdClearAttachments:         vk.ProcCmdClearAttachments,
	CmdClearColorImage:          vk.ProcCmdClearColorImage,
	CmdSetViewport:              vk.ProcCmdSetViewport,
	CmdSetScissor:               vk.ProcCmdSetScissor,
	CmdBindPipeline:             vk.ProcCmdBindPipeline,
	CmdBindDescriptorSets:       vk.ProcCmdBindDescriptorSets,
	CmdBindVertexBuffers:        vk.ProcCmdBindVertexBuffers,
	CmdPushConstants:            vk.ProcCmdPushConstants,
	CmdDraw:                     vk.ProcCmdDraw,
	CreateSamplerYcbcrConversion:  vk.ProcCreateSamplerYcbcrConversion,
	DestroySamplerYcbcrConversion: vk.ProcDestroySamplerYcbcrConversion,
	GetAndroidHardwareBufferPropertiesANDROID: vk.ProcGetAndroidHardwareBufferPropertiesANDROID,
}

@(private = "file")
load_inst :: proc(d: ^Vk_Dispatch, inst: vk.Instance, name: cstring, $T: typeid) -> T {
	return cast(T)d.GetInstanceProcAddr(inst, name)
}

@(private = "file")
load_dev :: proc(d: ^Vk_Dispatch, dev: vk.Device, name: cstring, $T: typeid) -> T {
	return cast(T)d.GetDeviceProcAddr(dev, name)
}

// vk_dispatch_load_global populates global entry points using gipa(nil, ...).
vk_dispatch_load_global :: proc(d: ^Vk_Dispatch, gipa: vk.ProcGetInstanceProcAddr) {
	d.GetInstanceProcAddr = gipa
	if gipa == nil { return }
	d.EnumerateInstanceVersion = load_inst(d, nil, "vkEnumerateInstanceVersion", vk.ProcEnumerateInstanceVersion)
	d.EnumerateInstanceLayerProperties = load_inst(d, nil, "vkEnumerateInstanceLayerProperties", vk.ProcEnumerateInstanceLayerProperties)
	d.CreateInstance = load_inst(d, nil, "vkCreateInstance", vk.ProcCreateInstance)
}

// vk_dispatch_load_instance populates instance entry points using
// d.GetInstanceProcAddr(inst, ...). Requires vk_dispatch_load_global first.
vk_dispatch_load_instance :: proc(d: ^Vk_Dispatch, inst: vk.Instance) {
	if d.GetInstanceProcAddr == nil || inst == nil { return }
	d.GetDeviceProcAddr = load_inst(d, inst, "vkGetDeviceProcAddr", vk.ProcGetDeviceProcAddr)
	d.DestroyInstance = load_inst(d, inst, "vkDestroyInstance", vk.ProcDestroyInstance)
	d.EnumeratePhysicalDevices = load_inst(d, inst, "vkEnumeratePhysicalDevices", vk.ProcEnumeratePhysicalDevices)
	d.EnumerateDeviceExtensionProperties = load_inst(d, inst, "vkEnumerateDeviceExtensionProperties", vk.ProcEnumerateDeviceExtensionProperties)
	d.GetPhysicalDeviceProperties = load_inst(d, inst, "vkGetPhysicalDeviceProperties", vk.ProcGetPhysicalDeviceProperties)
	d.GetPhysicalDeviceProperties2 = load_inst(d, inst, "vkGetPhysicalDeviceProperties2", vk.ProcGetPhysicalDeviceProperties2)
	d.GetPhysicalDeviceQueueFamilyProperties = load_inst(d, inst, "vkGetPhysicalDeviceQueueFamilyProperties", vk.ProcGetPhysicalDeviceQueueFamilyProperties)
	d.GetPhysicalDeviceFeatures2 = load_inst(d, inst, "vkGetPhysicalDeviceFeatures2", vk.ProcGetPhysicalDeviceFeatures2)
	d.GetPhysicalDeviceMemoryProperties = load_inst(d, inst, "vkGetPhysicalDeviceMemoryProperties", vk.ProcGetPhysicalDeviceMemoryProperties)
	d.GetPhysicalDeviceFormatProperties = load_inst(d, inst, "vkGetPhysicalDeviceFormatProperties", vk.ProcGetPhysicalDeviceFormatProperties)
	d.CreateDevice = load_inst(d, inst, "vkCreateDevice", vk.ProcCreateDevice)
	d.CreateWaylandSurfaceKHR = load_inst(d, inst, "vkCreateWaylandSurfaceKHR", vk.ProcCreateWaylandSurfaceKHR)
	d.CreateAndroidSurfaceKHR = load_inst(d, inst, "vkCreateAndroidSurfaceKHR", vk.ProcCreateAndroidSurfaceKHR)
	d.DestroySurfaceKHR = load_inst(d, inst, "vkDestroySurfaceKHR", vk.ProcDestroySurfaceKHR)
	d.GetPhysicalDeviceSurfaceSupportKHR = load_inst(d, inst, "vkGetPhysicalDeviceSurfaceSupportKHR", vk.ProcGetPhysicalDeviceSurfaceSupportKHR)
	d.GetPhysicalDeviceSurfaceFormatsKHR = load_inst(d, inst, "vkGetPhysicalDeviceSurfaceFormatsKHR", vk.ProcGetPhysicalDeviceSurfaceFormatsKHR)
	d.GetPhysicalDeviceSurfaceCapabilitiesKHR = load_inst(d, inst, "vkGetPhysicalDeviceSurfaceCapabilitiesKHR", vk.ProcGetPhysicalDeviceSurfaceCapabilitiesKHR)
	d.GetPhysicalDeviceSurfacePresentModesKHR = load_inst(d, inst, "vkGetPhysicalDeviceSurfacePresentModesKHR", vk.ProcGetPhysicalDeviceSurfacePresentModesKHR)
	d.CreateDebugUtilsMessengerEXT = load_inst(d, inst, "vkCreateDebugUtilsMessengerEXT", vk.ProcCreateDebugUtilsMessengerEXT)
	d.DestroyDebugUtilsMessengerEXT = load_inst(d, inst, "vkDestroyDebugUtilsMessengerEXT", vk.ProcDestroyDebugUtilsMessengerEXT)
}

// vk_dispatch_load_device populates device entry points using
// d.GetDeviceProcAddr(dev, ...). Requires vk_dispatch_load_instance first.
vk_dispatch_load_device :: proc(d: ^Vk_Dispatch, dev: vk.Device) {
	if d.GetDeviceProcAddr == nil || dev == nil { return }
	d.DestroyDevice = load_dev(d, dev, "vkDestroyDevice", vk.ProcDestroyDevice)
	d.GetDeviceQueue = load_dev(d, dev, "vkGetDeviceQueue", vk.ProcGetDeviceQueue)
	d.DeviceWaitIdle = load_dev(d, dev, "vkDeviceWaitIdle", vk.ProcDeviceWaitIdle)
	d.QueueSubmit = load_dev(d, dev, "vkQueueSubmit", vk.ProcQueueSubmit)
	d.QueueWaitIdle = load_dev(d, dev, "vkQueueWaitIdle", vk.ProcQueueWaitIdle)
	d.QueuePresentKHR = load_dev(d, dev, "vkQueuePresentKHR", vk.ProcQueuePresentKHR)
	d.CreateSwapchainKHR = load_dev(d, dev, "vkCreateSwapchainKHR", vk.ProcCreateSwapchainKHR)
	d.DestroySwapchainKHR = load_dev(d, dev, "vkDestroySwapchainKHR", vk.ProcDestroySwapchainKHR)
	d.GetSwapchainImagesKHR = load_dev(d, dev, "vkGetSwapchainImagesKHR", vk.ProcGetSwapchainImagesKHR)
	d.AcquireNextImageKHR = load_dev(d, dev, "vkAcquireNextImageKHR", vk.ProcAcquireNextImageKHR)
	d.CreateBuffer = load_dev(d, dev, "vkCreateBuffer", vk.ProcCreateBuffer)
	d.DestroyBuffer = load_dev(d, dev, "vkDestroyBuffer", vk.ProcDestroyBuffer)
	d.GetBufferMemoryRequirements = load_dev(d, dev, "vkGetBufferMemoryRequirements", vk.ProcGetBufferMemoryRequirements)
	d.BindBufferMemory = load_dev(d, dev, "vkBindBufferMemory", vk.ProcBindBufferMemory)
	d.CreateImage = load_dev(d, dev, "vkCreateImage", vk.ProcCreateImage)
	d.DestroyImage = load_dev(d, dev, "vkDestroyImage", vk.ProcDestroyImage)
	d.GetImageMemoryRequirements = load_dev(d, dev, "vkGetImageMemoryRequirements", vk.ProcGetImageMemoryRequirements)
	d.BindImageMemory = load_dev(d, dev, "vkBindImageMemory", vk.ProcBindImageMemory)
	d.AllocateMemory = load_dev(d, dev, "vkAllocateMemory", vk.ProcAllocateMemory)
	d.FreeMemory = load_dev(d, dev, "vkFreeMemory", vk.ProcFreeMemory)
	d.MapMemory = load_dev(d, dev, "vkMapMemory", vk.ProcMapMemory)
	d.UnmapMemory = load_dev(d, dev, "vkUnmapMemory", vk.ProcUnmapMemory)
	d.CreateImageView = load_dev(d, dev, "vkCreateImageView", vk.ProcCreateImageView)
	d.DestroyImageView = load_dev(d, dev, "vkDestroyImageView", vk.ProcDestroyImageView)
	d.CreateSampler = load_dev(d, dev, "vkCreateSampler", vk.ProcCreateSampler)
	d.DestroySampler = load_dev(d, dev, "vkDestroySampler", vk.ProcDestroySampler)
	d.CreateShaderModule = load_dev(d, dev, "vkCreateShaderModule", vk.ProcCreateShaderModule)
	d.DestroyShaderModule = load_dev(d, dev, "vkDestroyShaderModule", vk.ProcDestroyShaderModule)
	d.CreateCommandPool = load_dev(d, dev, "vkCreateCommandPool", vk.ProcCreateCommandPool)
	d.DestroyCommandPool = load_dev(d, dev, "vkDestroyCommandPool", vk.ProcDestroyCommandPool)
	d.ResetCommandPool = load_dev(d, dev, "vkResetCommandPool", vk.ProcResetCommandPool)
	d.AllocateCommandBuffers = load_dev(d, dev, "vkAllocateCommandBuffers", vk.ProcAllocateCommandBuffers)
	d.BeginCommandBuffer = load_dev(d, dev, "vkBeginCommandBuffer", vk.ProcBeginCommandBuffer)
	d.EndCommandBuffer = load_dev(d, dev, "vkEndCommandBuffer", vk.ProcEndCommandBuffer)
	d.CreateFence = load_dev(d, dev, "vkCreateFence", vk.ProcCreateFence)
	d.DestroyFence = load_dev(d, dev, "vkDestroyFence", vk.ProcDestroyFence)
	d.WaitForFences = load_dev(d, dev, "vkWaitForFences", vk.ProcWaitForFences)
	d.ResetFences = load_dev(d, dev, "vkResetFences", vk.ProcResetFences)
	d.CreateSemaphore = load_dev(d, dev, "vkCreateSemaphore", vk.ProcCreateSemaphore)
	d.DestroySemaphore = load_dev(d, dev, "vkDestroySemaphore", vk.ProcDestroySemaphore)
	d.CreateDescriptorSetLayout = load_dev(d, dev, "vkCreateDescriptorSetLayout", vk.ProcCreateDescriptorSetLayout)
	d.DestroyDescriptorSetLayout = load_dev(d, dev, "vkDestroyDescriptorSetLayout", vk.ProcDestroyDescriptorSetLayout)
	d.CreateDescriptorPool = load_dev(d, dev, "vkCreateDescriptorPool", vk.ProcCreateDescriptorPool)
	d.DestroyDescriptorPool = load_dev(d, dev, "vkDestroyDescriptorPool", vk.ProcDestroyDescriptorPool)
	d.AllocateDescriptorSets = load_dev(d, dev, "vkAllocateDescriptorSets", vk.ProcAllocateDescriptorSets)
	d.FreeDescriptorSets = load_dev(d, dev, "vkFreeDescriptorSets", vk.ProcFreeDescriptorSets)
	d.UpdateDescriptorSets = load_dev(d, dev, "vkUpdateDescriptorSets", vk.ProcUpdateDescriptorSets)
	d.CreatePipelineLayout = load_dev(d, dev, "vkCreatePipelineLayout", vk.ProcCreatePipelineLayout)
	d.DestroyPipelineLayout = load_dev(d, dev, "vkDestroyPipelineLayout", vk.ProcDestroyPipelineLayout)
	d.CreateGraphicsPipelines = load_dev(d, dev, "vkCreateGraphicsPipelines", vk.ProcCreateGraphicsPipelines)
	d.DestroyPipeline = load_dev(d, dev, "vkDestroyPipeline", vk.ProcDestroyPipeline)
	d.CreateRenderPass = load_dev(d, dev, "vkCreateRenderPass", vk.ProcCreateRenderPass)
	d.DestroyRenderPass = load_dev(d, dev, "vkDestroyRenderPass", vk.ProcDestroyRenderPass)
	d.CreateFramebuffer = load_dev(d, dev, "vkCreateFramebuffer", vk.ProcCreateFramebuffer)
	d.DestroyFramebuffer = load_dev(d, dev, "vkDestroyFramebuffer", vk.ProcDestroyFramebuffer)
	d.CmdPipelineBarrier = load_dev(d, dev, "vkCmdPipelineBarrier", vk.ProcCmdPipelineBarrier)
	d.CmdCopyBuffer = load_dev(d, dev, "vkCmdCopyBuffer", vk.ProcCmdCopyBuffer)
	d.CmdCopyBufferToImage = load_dev(d, dev, "vkCmdCopyBufferToImage", vk.ProcCmdCopyBufferToImage)
	d.CmdCopyImage = load_dev(d, dev, "vkCmdCopyImage", vk.ProcCmdCopyImage)
	d.CmdCopyImageToBuffer = load_dev(d, dev, "vkCmdCopyImageToBuffer", vk.ProcCmdCopyImageToBuffer)
	d.CmdBeginRenderPass = load_dev(d, dev, "vkCmdBeginRenderPass", vk.ProcCmdBeginRenderPass)
	d.CmdEndRenderPass = load_dev(d, dev, "vkCmdEndRenderPass", vk.ProcCmdEndRenderPass)
	d.CmdClearAttachments = load_dev(d, dev, "vkCmdClearAttachments", vk.ProcCmdClearAttachments)
	d.CmdClearColorImage = load_dev(d, dev, "vkCmdClearColorImage", vk.ProcCmdClearColorImage)
	d.CmdSetViewport = load_dev(d, dev, "vkCmdSetViewport", vk.ProcCmdSetViewport)
	d.CmdSetScissor = load_dev(d, dev, "vkCmdSetScissor", vk.ProcCmdSetScissor)
	d.CmdBindPipeline = load_dev(d, dev, "vkCmdBindPipeline", vk.ProcCmdBindPipeline)
	d.CmdBindDescriptorSets = load_dev(d, dev, "vkCmdBindDescriptorSets", vk.ProcCmdBindDescriptorSets)
	d.CmdBindVertexBuffers = load_dev(d, dev, "vkCmdBindVertexBuffers", vk.ProcCmdBindVertexBuffers)
	d.CmdPushConstants = load_dev(d, dev, "vkCmdPushConstants", vk.ProcCmdPushConstants)
	d.CmdDraw = load_dev(d, dev, "vkCmdDraw", vk.ProcCmdDraw)
	d.CreateSamplerYcbcrConversion = load_dev(d, dev, "vkCreateSamplerYcbcrConversion", vk.ProcCreateSamplerYcbcrConversion)
	d.DestroySamplerYcbcrConversion = load_dev(d, dev, "vkDestroySamplerYcbcrConversion", vk.ProcDestroySamplerYcbcrConversion)
	d.GetAndroidHardwareBufferPropertiesANDROID = load_dev(d, dev, "vkGetAndroidHardwareBufferPropertiesANDROID", vk.ProcGetAndroidHardwareBufferPropertiesANDROID)
}

// KHR_ANDROID_AHB_EXTENSION_NAME is missing from vendor:vulkan's extension
// name constants (Spike A0); the types and procs are present.
KHR_ANDROID_AHB_EXTENSION_NAME :: "VK_ANDROID_external_memory_android_hardware_buffer"
