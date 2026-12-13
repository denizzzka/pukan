/// Six-face colour target for panoramic post-processes. One image with six
/// layers keeps the memory of a single render target instead of six engines
/// targets, and the cube view can be sampled directly by a shader.
module pukan.graphics.g3d.cube_target;

import dlib.math: Vector3f;
import pukan.vulkan.bindings;
import pukan.vulkan.helpers: vkCheck;
import pukan.vulkan.image: ImageMemory;
import pukan.vulkan.frame_builder: createImageView, DepthBuf;
import pukan.vulkan.logical_device: LogicalDevice;
import pukan.vulkan.renderpass: RenderPass;
import pukan.vulkan.resources.vkobj: VkObj;

final class CubeTarget
{
    private LogicalDevice device;
    private ImageMemory imageMemory;
    private VkObj!VkImageView cubeViewObj;
    private VkObj!VkImageView[6] layerViews;
    private DepthBuf[6] depths;
    private ImageMemory[6] multisampled;
    private VkObj!VkImageView[6] multisampledViews;
    private VkObj!VkFramebuffer[6] framebuffers;
    private VkSampler sampler;

    VkExtent2D extent;

    this(LogicalDevice device, RenderPass renderPass, VkFormat format,
         VkExtent2D extent, VkFormat depthFormat)
    {
        this.device = device;
        this.extent = extent;

        VkImageCreateInfo imageInfo = {
            sType: VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
            imageType: VK_IMAGE_TYPE_2D,
            format: format,
            tiling: VK_IMAGE_TILING_OPTIMAL,
            extent: VkExtent3D(extent.width, extent.height, 1),
            mipLevels: 1,
            arrayLayers: 6,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            usage: VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT
                | VK_IMAGE_USAGE_SAMPLED_BIT,
            sharingMode: VK_SHARING_MODE_EXCLUSIVE,
            samples: VK_SAMPLE_COUNT_1_BIT,
            flags: VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT,
        };
        imageMemory = device.create!ImageMemory(imageInfo,
            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);

        cubeViewObj = createCubeView(device, format, imageMemory.image);

        foreach(index; 0 .. 6)
        {
            layerViews[index] = createLayerView(device, format,
                imageMemory.image, cast(uint) index);
            depths[index] = DepthBuf(device, extent, depthFormat,
                renderPass.samples);

            bool multisample = renderPass.samples != VK_SAMPLE_COUNT_1_BIT;
            VkImageView[3] attachments;
            uint attachmentCount;
            if(multisample)
            {
                VkImageCreateInfo infoMs = {
                    sType: VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
                    imageType: VK_IMAGE_TYPE_2D,
                    format: format,
                    tiling: VK_IMAGE_TILING_OPTIMAL,
                    extent: VkExtent3D(extent.width, extent.height, 1),
                    mipLevels: 1,
                    arrayLayers: 1,
                    initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
                    usage: VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT,
                    sharingMode: VK_SHARING_MODE_EXCLUSIVE,
                    samples: renderPass.samples,
                };
                multisampled[index] = device.create!ImageMemory(infoMs,
                    VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
                multisampledViews[index] = createImageView(device, format,
                    multisampled[index].image);
                attachments[0] = multisampledViews[index].vk;
                attachments[1] = depths[index].depthStencilView;
                attachments[2] = layerViews[index].vk;
                attachmentCount = 3;
            }
            else
            {
                attachments[0] = layerViews[index].vk;
                attachments[1] = depths[index].depthStencilView;
                attachmentCount = 2;
            }
            VkFramebufferCreateInfo info = {
                sType: VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,
                renderPass: renderPass.vkRenderPass,
                attachmentCount: attachmentCount,
                pAttachments: attachments.ptr,
                width: extent.width,
                height: extent.height,
                layers: 1,
            };
            framebuffers[index] = VkObj!VkFramebuffer(device.releaseQueue, info);
        }

        VkSamplerCreateInfo samplerInfo = {
            sType: VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
            magFilter: VK_FILTER_LINEAR,
            minFilter: VK_FILTER_LINEAR,
            mipmapMode: VK_SAMPLER_MIPMAP_MODE_NEAREST,
            addressModeU: VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
            addressModeV: VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
            addressModeW: VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE,
            compareEnable: VK_FALSE,
            compareOp: VK_COMPARE_OP_ALWAYS,
            minLod: 0,
            maxLod: VK_LOD_CLAMP_NONE,
        };
        vkCreateSampler(device.device, &samplerInfo, device.alloc, &sampler).vkCheck;
    }

    ~this()
    {
        if(sampler)
            vkDestroySampler(device, sampler, device.alloc);
    }

    @property VkImageView view() { return cubeViewObj.vk; }
    @property VkSampler vkSampler() { return sampler; }
    VkFramebuffer framebuffer(size_t face) { return framebuffers[face].vk; }
}

private VkObj!VkImageView createCubeView(LogicalDevice device, VkFormat format,
                                         VkImage image)
{
    VkImageViewCreateInfo info = {
        sType: VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        image: image,
        viewType: VK_IMAGE_VIEW_TYPE_CUBE,
        format: format,
        subresourceRange: VkImageSubresourceRange(
            aspectMask: VK_IMAGE_ASPECT_COLOR_BIT,
            baseMipLevel: 0,
            levelCount: 1,
            baseArrayLayer: 0,
            layerCount: 6,
        ),
    };
    return VkObj!VkImageView(device.releaseQueue, info);
}

private VkObj!VkImageView createLayerView(LogicalDevice device, VkFormat format,
                                          VkImage image, uint layer)
{
    VkImageViewCreateInfo info = {
        sType: VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        image: image,
        viewType: VK_IMAGE_VIEW_TYPE_2D,
        format: format,
        subresourceRange: VkImageSubresourceRange(
            aspectMask: VK_IMAGE_ASPECT_COLOR_BIT,
            baseMipLevel: 0,
            levelCount: 1,
            baseArrayLayer: layer,
            layerCount: 1,
        ),
    };
    return VkObj!VkImageView(device.releaseQueue, info);
}
