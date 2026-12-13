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
import dlib.math: Vector3f;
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
    /// Aspect of the projected view; 0 derives it from the render extent.
    /// Set it for a sub-viewport such as one half of a stereo pair.
    float aspect = 0.0f;
    /// Side of one square cube face
    uint faceSize = 256;
    /// Camera basis the cube faces were rendered from. Defaults to -Z forward
    Vector3f right = Vector3f(1, 0, 0);
    Vector3f up = Vector3f(0, 1, 0);
    Vector3f forward = Vector3f(0, 0, -1);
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
    float[4] camRight;
    float[4] camUp;
    float[4] camForward;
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

/// The reusable post-process. One instance serves every frame; each eye keeps
/// its own face view and descriptor set, so a stereo pair can record two
/// independent Panini passes into the two halves of a target.
final class PaniniPost
{
    /// Left and right eye indices
    enum eyeCount = 2;

    private LogicalDevice device;
    PaniniRenderPass pass;
    GraphicsPipelineCfg pipeline;
    private VkSampler sampler;
    private VkDescriptorSet[3][eyeCount] descriptorSets;
    private VkDescriptorSet[eyeCount] activeSet;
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
        foreach(ref eyeSets; descriptorSets)
            foreach(ref set; eyeSets)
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

    /// Points one eye at its six-face image view.
    void setFaces(VkImageView cube, size_t frameSlot, size_t eye = 0)
    in(eye < eyeCount)
    {
        activeSet[eye] = descriptorSets[eye][frameSlot % descriptorSets[eye].length];
        auto descriptorSet = activeSet[eye];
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
        };
        scope writes = [write];
        device.updateDescriptorSets(writes);
    }

    /// Records one Panini view into an already begun render pass. The eye
    /// selects the descriptor set written by `setFaces`.
    void record(ref VkCommandBuffer cb, VkImageView colorView,
                VkExtent2D extent, PaniniSettings settings,
                VkViewport viewport, VkRect2D scissor, size_t eye = 0)
    in(eye < eyeCount)
    {
        VkFramebufferCreateInfo framebufferInfo = {
            sType: VK_STRUCTURE_TYPE_FRAMEBUFFER_CREATE_INFO,
            renderPass: pass.vkRenderPass,
            attachmentCount: 1,
            pAttachments: &colorView,
            width: extent.width,
            height: extent.height,
            layers: 1,
        };
        auto framebuffer = VkObj!VkFramebuffer(device.releaseQueue, framebufferInfo);

        VkRenderPassBeginInfo info = {
            sType: VK_STRUCTURE_TYPE_RENDER_PASS_BEGIN_INFO,
            renderPass: pass.vkRenderPass,
            framebuffer: framebuffer.vk,
            renderArea: VkRect2D(offset: VkOffset2D(0, 0), extent: extent),
        };
        vkCmdBeginRenderPass(cb, &info, VK_SUBPASS_CONTENTS_INLINE);

        vkCmdSetViewport(cb, 0, 1, &viewport);
        vkCmdSetScissor(cb, 0, 1, &scissor);
        vkCmdBindPipeline(cb, VK_PIPELINE_BIND_POINT_GRAPHICS,
            pipeline.graphicsPipeline);
        vkCmdBindDescriptorSets(cb, VK_PIPELINE_BIND_POINT_GRAPHICS,
            pipeline.pipelineLayout, 0, 1, &activeSet[eye], 0, null);

        const aspect = settings.aspect > 0.0f
            ? settings.aspect
            : cast(float) extent.width / extent.height;
        const push = PaniniPush(settings.distance, settings.squeeze,
            cast(float)(settings.hfov * PI / 180.0), aspect,
            viewport.x, viewport.y, viewport.width, viewport.height,
            [settings.right.x, settings.right.y, settings.right.z, 0.0f],
            [settings.up.x, settings.up.y, settings.up.z, 0.0f],
            [settings.forward.x, settings.forward.y, settings.forward.z, 0.0f]);
        vkCmdPushConstants(cb, pipeline.pipelineLayout,
            VK_SHADER_STAGE_FRAGMENT_BIT, 0, PaniniPush.sizeof, &push);
        vkCmdDraw(cb, 3, 1, 0, 0);
        vkCmdEndRenderPass(cb);
    }
}
