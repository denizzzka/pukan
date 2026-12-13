/// Synthetic longitude/latitude test pattern for Panini projection checks.
/// Fills a six-layer image with a grid whose meridians stay straight and
/// parallels curve under the Panini transform, so D, S and the field of view
/// can be read off a screenshot.
module pukan.graphics.g3d.panini_pattern;

import pukan.vulkan.bindings;
import pukan.vulkan.helpers: vkCall;
import pukan.vulkan.image: ImageMemory;
import pukan.vulkan.logical_device: LogicalDevice;
import pukan.vulkan.pipelines: FixedState, GraphicsPipelineCfg, PipelineFactory,
    RenderTechnique;
import pukan.vulkan.renderpass: RenderPass;
import pukan.vulkan.resources.vkobj: VkObj;
import pukan.graphics.common.shaders: shaderStage;

/// Matches the push constant block in panini_pattern.frag
private struct PatternPush
{
    uint face;
    float faceSize;
}

/// One colour attachment per cube layer, left in sampled layout
final class PaniniPatternRenderPass : RenderPass
{
    private LogicalDevice device;

    this(LogicalDevice device, VkFormat imageFormat)
    {
        this.device = device;
        this.imageFormat = imageFormat;
        samples = VK_SAMPLE_COUNT_1_BIT;

        VkAttachmentDescription color = {
            format: imageFormat,
            samples: samples,
            loadOp: VK_ATTACHMENT_LOAD_OP_CLEAR,
            storeOp: VK_ATTACHMENT_STORE_OP_STORE,
            stencilLoadOp: VK_ATTACHMENT_LOAD_OP_DONT_CARE,
            stencilStoreOp: VK_ATTACHMENT_STORE_OP_DONT_CARE,
            initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
            finalLayout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
        };
        VkAttachmentReference colorRef = {
            attachment: 0,
            layout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
        };
        VkSubpassDescription subpass = {
            pipelineBindPoint: VK_PIPELINE_BIND_POINT_GRAPHICS,
            colorAttachmentCount: 1,
            pColorAttachments: &colorRef,
        };
        VkSubpassDependency dependency = {
            srcSubpass: VK_SUBPASS_EXTERNAL,
            dstSubpass: 0,
            srcStageMask: VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
            srcAccessMask: VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
            dstStageMask: VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
            dstAccessMask: VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT,
        };
        VkRenderPassCreateInfo info = {
            attachmentCount: 1,
            pAttachments: &color,
            subpassCount: 1,
            pSubpasses: &subpass,
            dependencyCount: 1,
            pDependencies: &dependency,
        };
        vkCall(device, &info, device.alloc, &vkRenderPass);
    }

    ~this()
    {
        if(vkRenderPass)
            vkDestroyRenderPass(device, vkRenderPass, device.alloc);
    }
}

/// Owns the cube image and draws the pattern into it. The array view is fed
/// to PaniniPost as the face source.
final class PaniniPattern
{
    private LogicalDevice device;
    private ImageMemory imageMemory;
    private VkObj!VkImageView arrayView;
    private VkObj!VkImageView[6] layerViews;
    private VkObj!VkFramebuffer[6] framebuffers;
    private PaniniPatternRenderPass pass;
    GraphicsPipelineCfg pipeline;

    VkExtent2D extent;

    this(LogicalDevice device, PipelineFactory pipelines, VkFormat format,
         VkExtent2D extent)
    {
        this.device = device;
        this.extent = extent;
        pass = new PaniniPatternRenderPass(device, format);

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
        };
        imageMemory = device.create!ImageMemory(imageInfo,
            VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);

        VkImageViewCreateInfo arrayInfo = {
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
        arrayView = VkObj!VkImageView(device.releaseQueue, arrayInfo);

        foreach(face; 0 .. 6)
        {
            VkImageViewCreateInfo layerInfo = {
                sType: VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
                image: imageMemory.image,
                viewType: VK_IMAGE_VIEW_TYPE_2D,
                format: format,
                subresourceRange: VkImageSubresourceRange(
                    aspectMask: VK_IMAGE_ASPECT_COLOR_BIT,
                    baseMipLevel: 0,
                    levelCount: 1,
                    baseArrayLayer: cast(uint) face,
                    layerCount: 1,
                ),
            };
            layerViews[face] = VkObj!VkImageView(device.releaseQueue, layerInfo);

            auto attachment = layerViews[face].vk;
            VkFramebufferCreateInfo framebufferInfo = {
                sType: VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,
                renderPass: pass.vkRenderPass,
                attachmentCount: 1,
                pAttachments: &attachment,
                width: extent.width,
                height: extent.height,
                layers: 1,
            };
            framebuffers[face] = VkObj!VkFramebuffer(device.releaseQueue,
                framebufferInfo);
        }

        auto stages = [
            shaderStage!"fullscreen_vert.spv"(
                VK_SHADER_STAGE_VERTEX_BIT,
                [],
            ),
            shaderStage!"panini_pattern_frag.spv"(
                VK_SHADER_STAGE_FRAGMENT_BIT,
                [],
                VkPushConstantRange(
                    stageFlags: VK_SHADER_STAGE_FRAGMENT_BIT,
                    offset: 0,
                    size: PatternPush.sizeof,
                ),
            ),
        ];

        auto technique = pipelines.declare(RenderTechnique(
            name: "Panini test pattern",
            stages: stages,
            state: FixedState(
                cullMode: VK_CULL_MODE_NONE,
                depthTestEnable: VK_FALSE,
                depthWriteEnable: VK_FALSE,
                blendEnable: VK_FALSE,
            ),
        ));
        pipeline = pipelines.acquire(technique, pass, 0);
    }

    ~this()
    {
        if(pass)
            destroy(pass);
        if(imageMemory !is null)
            destroy(imageMemory);
    }

    /// Draws all six faces and leaves them in sampled layout
    void record(ref VkCommandBuffer cb)
    {
        foreach(face; 0 .. 6)
        {
            VkClearValue clear = {
                color: VkClearColorValue(float32: [0.0f, 0.0f, 0.0f, 1.0f]),
            };
            VkRenderPassBeginInfo info = {
                sType: VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO,
                renderPass: pass.vkRenderPass,
                framebuffer: framebuffers[face].vk,
                renderArea: VkRect2D(offset: VkOffset2D(0, 0), extent: extent),
                clearValueCount: 1,
                pClearValues: &clear,
            };
            vkCmdBeginRenderPass(cb, &info, VK_SUBPASS_CONTENTS_INLINE);

            VkViewport viewport = {
                x: 0.0f, y: 0.0f,
                width: cast(float) extent.width,
                height: cast(float) extent.height,
                minDepth: 0.0f, maxDepth: 1.0f,
            };
            VkRect2D scissor = {
                offset: VkOffset2D(0, 0), extent: extent,
            };
            vkCmdSetViewport(cb, 0, 1, &viewport);
            vkCmdSetScissor(cb, 0, 1, &scissor);
            vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_GRAPHICS,
                pipeline.graphicsPipeline);

            const push = PatternPush(cast(uint) face, cast(float) extent.width);
            vkCmdPushConstants(cb, pipeline.pipelineLayout,
                VK_SHADER_STAGE_FRAGMENT_BIT, 0, PatternPush.sizeof, &push);
            vkCmdDraw(cb, 3, 1, 0, 0);
            vkCmdEndRenderPass(cb);
        }
    }

    @property VkImageView view() { return arrayView.vk; }
}
