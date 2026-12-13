/// Six-face colour target for panoramic post-processes. One cube image holds
/// the six views; callers render each face into a regular scene target and
/// blit it into a layer, then hand the cube view to a post-process.
module pukan.graphics.g3d.cube_target;

import pukan.vulkan.bindings;
import pukan.vulkan.helpers: vkCheck;
import pukan.vulkan.image: ImageMemory;
import pukan.vulkan.frame_builder: createImageView;
import pukan.vulkan.logical_device: LogicalDevice;
import pukan.vulkan.resources.vkobj: VkObj;

final class CubeTarget
{
    private LogicalDevice device;
    private ImageMemory imageMemory;
    private VkObj!VkImageView cubeViewObj;
    private VkSampler sampler;

    VkExtent2D extent;

    this(LogicalDevice device, VkFormat format, VkExtent2D extent)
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
            usage: VK_IMAGE_USAGE_SAMPLED_BIT
                | VK_IMAGE_USAGE_TRANSFER_DST_BIT,
            sharingMode: VK_SHARING_MODE_EXCLUSIVE,
            samples: VK_SAMPLE_COUNT_1_BIT,
            flags: VK_IMAGE_CREATE_CUBE_COMPATIBLE_BIT,
        };
        imageMemory = device.create!ImageMemory(imageInfo,
            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);

        VkImageViewCreateInfo viewInfo = {
            sType: VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
            image: imageMemory.image,
            viewType: VK_IMAGE_VIEW_TYPE_2D_ARRAY,
            format: format,
            subresourceRange: VkImageSubresourceRange(
                aspectMask: VK_IMAGE_ASPECT_COLOR_BIT,
                baseMipLevel: 0,
                levelCount: 1,
                baseArrayLayer: 0,
                layerCount: 6,
            ),
        };
        cubeViewObj = VkObj!VkImageView(device.releaseQueue, viewInfo);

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
        if(imageMemory !is null)
            destroy(imageMemory);
    }

    @property VkImage image() { return imageMemory.image; }
    @property VkImageView view() { return cubeViewObj.vk; }
    @property VkSampler vkSampler() { return sampler; }
}
