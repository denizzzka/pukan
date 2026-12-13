/// Reusable Panini post-process: projects a six-face cube map into a Panini
/// view. The demo uses it for an interactive mode; other apps can own a
/// PaniniPost and feed it their own face images without touching the shaders.
module pukan.graphics.g3d.panini;

import pukan.vulkan.bindings;
import pukan.vulkan.bindings: VkDescriptorSetLayoutBinding;
import pukan.vulkan.descriptors: imageWriteDescriptor;
import pukan.vulkan.helpers: vkCall, vkCheck;
import pukan.vulkan.logical_device: LogicalDevice;
import pukan.vulkan.pipelines: FixedState, GraphicsPipelineCfg, PipelineFactory,
    RenderTechnique;
import pukan.vulkan.renderpass: RenderPass;
import pukan.vulkan.resources.vkobj: VkObj;
import pukan.graphics.common.shaders: shaderStage;
import std.math: PI;

/// Parameters of the Panini view. D is compression, S vertical squeeze.
struct PaniniSettings
{
    /// Compression distance, 0.3 - 0.6 for 16:9, up to 0.8 on ultrawide
    float distance = 0.4f;
    /// Vertical squeeze; negative is soft squeeze
    float squeeze = -0.05f;
    /// Horizontal field of view in degrees, up to about 220 at D = 0.4
    float hfov = 220.0f;
    /// Side of one square cube face
    uint faceSize = 256;
}

/// Push constants, must match panini.frag
private struct PaniniPush
{
    float d;
    float squeeze;
    float hfov;
    float aspect;
    float x;
    float y;
    float width;
    float height;
}

/// Colour-only render pass that draws the Panini quad over the target image
final class PaniniRenderPass : RenderPass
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
            loadOp: VK_ATTACHMENT_LOAD_OP_LOAD,
            storeOp: VK_ATTACHMENT_STORE_OP_STORE,
            stencilLoadOp: VK_ATTACHMENT_LOAD_OP_DONT_CARE,
            stencilStoreOp: VK_ATTACHMENT_STORE_OP_STORE,
            initialLayout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            finalLayout: VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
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

/// The reusable post-process. One instance serves every frame; face image
/// views are updated through `setFaces` before recording a pass.
final class PaniniPost
{
    private LogicalDevice device;
    PaniniRenderPass pass;
    GraphicsPipelineCfg pipeline;
    private VkSampler sampler;
    private VkDescriptorSet[3] descriptorSets;
    private VkDescriptorSet activeSet;
    private VkDescriptorSetLayoutBinding[6] bindings;

    this(LogicalDevice device, PipelineFactory pipelines, VkFormat imageFormat)
    {
        this.device = device;
        pass = new PaniniRenderPass(device, imageFormat);

        bindings[0] = VkDescriptorSetLayoutBinding(
            binding: 0,
            descriptorType: VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            descriptorCount: 1,
            stageFlags: VK_SHADER_STAGE_FRAGMENT_BIT,
        );

        auto stages = [
            shaderStage!"fullscreen_vert.spv"(
                VK_SHADER_STAGE_VERTEX_BIT,
                [],
            ),
            shaderStage!"panini_frag.spv"(
                VK_SHADER_STAGE_FRAGMENT_BIT,
                [bindings[0]],
                VkPushConstantRange(
                    stageFlags: VK_SHADER_STAGE_FRAGMENT_BIT,
                    offset: 0,
                    size: PaniniPush.sizeof,
                ),
            ),
        ];

        auto technique = pipelines.declare(RenderTechnique(
            name: "Panini reprojection",
            stages: stages,
            state: FixedState(
                cullMode: VK_CULL_MODE_NONE,
                depthTestEnable: VK_FALSE,
                depthWriteEnable: VK_FALSE,
                blendEnable: VK_FALSE,
            ),
        ));
        pipeline = pipelines.acquire(technique, pass, 0);
        auto allocator = pipelines.descriptorAllocator(technique);
        foreach(ref set; descriptorSets)
            set = allocator.allocate();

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
        if(pass)
            destroy(pass);
    }

    /// Points the pass at the current six-face atlas image view.
    void setFaces(VkImageView cube, size_t frameSlot)
    {
        activeSet = descriptorSets[frameSlot % descriptorSets.length];
        auto descriptorSet = activeSet;
        VkDescriptorImageInfo[1] images;
        images[0] = VkDescriptorImageInfo(
            imageLayout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            sampler: sampler,
            imageView: cube,
        );

        VkWriteDescriptorSet write = {
            sType: VK_STRUCTURE_TYPE_WRITE_DESCRIPTOR_SET,
            dstSet: descriptorSet,
            dstBinding: 0,
            descriptorCount: 1,
            descriptorType: VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            pImageInfo: images.ptr,
        };        scope writes = [write];
        device.updateDescriptorSets(writes);    }

    /// Records one Panini view into an already begun render pass.
    void record(ref VkCommandBuffer cb, VkImageView colorView,
                VkExtent2D extent, PaniniSettings settings,
                VkViewport viewport, VkRect2D scissor)
    {        VkFramebufferCreateInfo framebufferInfo = {
            sType: VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,
            renderPass: pass.vkRenderPass,
            attachmentCount: 1,
            pAttachments: &colorView,
            width: extent.width,
            height: extent.height,
            layers: 1,
        };
        auto framebuffer = VkObj!VkFramebuffer(device.releaseQueue, framebufferInfo);        VkRenderPassBeginInfo info = {
            sType: VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO,
            renderPass: pass.vkRenderPass,
            framebuffer: framebuffer.vk,
            renderArea: VkRect2D(offset: VkOffset2D(0, 0), extent: extent),
        };        vkCmdBeginRenderPass(cb, &info, VK_SUBPASS_CONTENTS_INLINE);

        vkCmdSetViewport(cb, 0, 1, &viewport);
        vkCmdSetScissor(cb, 0, 1, &scissor);
        vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_GRAPHICS,
            pipeline.graphicsPipeline);        vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_GRAPHICS,
            pipeline.pipelineLayout, 0, 1, &activeSet, 0, null);

        const aspect = cast(float) extent.width / extent.height;
        const push = PaniniPush(settings.distance, settings.squeeze,
            cast(float)(settings.hfov * PI / 180.0), aspect,
            viewport.x, viewport.y, viewport.width, viewport.height);
        vkCmdPushConstants(cb, pipeline.pipelineLayout,
            VK_SHADER_STAGE_FRAGMENT_BIT, 0, PaniniPush.sizeof, &push);        vkCmdDraw(cb, 3, 1, 0, 0);        vkCmdEndRenderPass(cb);
    }
}
