module pukan.graphics.g3d.pbr.pipeline_set;

import dlib.math: Matrix4x4f, Vector2f, Vector3f, Vector4f;

private enum ghostFragmentPush = VkPushConstantRange(
    stageFlags: VK_SHADER_STAGE_FRAGMENT_BIT,
    offset: Matrix4x4f.sizeof,
    size: float.sizeof,
);

private enum string ghostSpv(string name) = name[0 .. $ - 4] ~ "_ghost.spv";
import pukan.material_bindings;
import pukan.graphics.g3d.pbr.mesh: staticInstanceBinding;
import pukan.graphics.g3d.pbr.pipelines: LazyPipeline, PbrPipelineVariants, PbrPipelines, PbrProfile, pbrGltfActive, pbrGodotActive;
import pukan.vulkan.bindings;
import pukan.vulkan.pipelines: FixedState, PipelineFactory, PipelineKey, RenderTechnique;
import pukan.vulkan.renderpass: RenderPass;
import pukan.graphics.common.shaders: shaderStage;
import pukan.vulkan.shaders: ShaderDecl, ShaderVertexInput;
import std.algorithm: canFind;

private ShaderVertexInput vertexInput()
{
    return ShaderVertexInput(
        [
            VkVertexInputBindingDescription(
                binding: 0,
                stride: Vector3f.sizeof,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 1,
                stride: Vector2f.sizeof,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 2,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 3,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 4,
                stride: Vector3f.sizeof,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 5,
                stride: Vector4f.sizeof,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 6,
                stride: 4,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 7,
                stride: Vector2f.sizeof,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
        ],
        [
            VkVertexInputAttributeDescription(
                binding: 0,
                location: 0,
                format: VK_FORMAT_R32G32B32_SFLOAT,
            ),
            VkVertexInputAttributeDescription(
                binding: 1,
                location: 1,
                format: VK_FORMAT_R32G32_SFLOAT,
            ),
            VkVertexInputAttributeDescription(
                binding: 2,
                location: 2,
                format: VK_FORMAT_R16G16B16A16_UINT,
            ),
            VkVertexInputAttributeDescription(
                binding: 3,
                location: 3,
                format: VK_FORMAT_R32G32B32A32_SFLOAT,
            ),
            VkVertexInputAttributeDescription(
                binding: 4,
                location: 4,
                format: VK_FORMAT_R32G32B32_SFLOAT,
            ),
            VkVertexInputAttributeDescription(
                binding: 5,
                location: 5,
                format: VK_FORMAT_R32G32B32A32_SFLOAT,
            ),
            VkVertexInputAttributeDescription(
                binding: 6,
                location: 6,
                format: VK_FORMAT_R8G8B8A8_UNORM,
            ),
            VkVertexInputAttributeDescription(
                binding: 7,
                location: 7,
                format: VK_FORMAT_R32G32_SFLOAT,
            ),
        ],
    );
}

private ShaderVertexInput staticVertexInput()
{
    return ShaderVertexInput(
        [
            VkVertexInputBindingDescription(
                binding: 0,
                stride: Vector3f.sizeof,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 1,
                stride: Vector2f.sizeof,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 2,
                stride: Vector3f.sizeof,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 3,
                stride: Vector4f.sizeof,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 4,
                stride: 4,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: 5,
                stride: Vector2f.sizeof,
                inputRate: VK_VERTEX_INPUT_RATE_VERTEX,
            ),
            VkVertexInputBindingDescription(
                binding: staticInstanceBinding,
                stride: Matrix4x4f.sizeof,
                inputRate: VK_VERTEX_INPUT_RATE_INSTANCE,
            ),
        ],
        [
            VkVertexInputAttributeDescription(
                binding: 0,
                location: 0,
                format: VK_FORMAT_R32G32B32_SFLOAT,
            ),
            VkVertexInputAttributeDescription(
                binding: 1,
                location: 1,
                format: VK_FORMAT_R32G32_SFLOAT,
            ),
            VkVertexInputAttributeDescription(
                binding: 2,
                location: 2,
                format: VK_FORMAT_R32G32B32_SFLOAT,
            ),
            VkVertexInputAttributeDescription(
                binding: 3,
                location: 3,
                format: VK_FORMAT_R32G32B32A32_SFLOAT,
            ),
            VkVertexInputAttributeDescription(
                binding: 4,
                location: 6,
                format: VK_FORMAT_R8G8B8A8_UNORM,
            ),
            VkVertexInputAttributeDescription(
                binding: 5,
                location: 5,
                format: VK_FORMAT_R32G32_SFLOAT,
            ),
            VkVertexInputAttributeDescription(
                binding: staticInstanceBinding,
                location: 7,
                format: VK_FORMAT_R32G32B32A32_SFLOAT,
                offset: 0,
            ),
            VkVertexInputAttributeDescription(
                binding: staticInstanceBinding,
                location: 8,
                format: VK_FORMAT_R32G32B32A32_SFLOAT,
                offset: 4 * float.sizeof,
            ),
            VkVertexInputAttributeDescription(
                binding: staticInstanceBinding,
                location: 9,
                format: VK_FORMAT_R32G32B32A32_SFLOAT,
                offset: 8 * float.sizeof,
            ),
            VkVertexInputAttributeDescription(
                binding: staticInstanceBinding,
                location: 10,
                format: VK_FORMAT_R32G32B32A32_SFLOAT,
                offset: 12 * float.sizeof,
            ),
        ],
    );
}

//TODO: derive the bindings from the shader modules instead of this list and
// material_bindings.h, once SPIR-V reflection is in place.
private VkDescriptorSetLayoutBinding[] fragmentBindings()
{
    VkDescriptorSetLayoutBinding samplerBinding(uint binding)
    {
        return VkDescriptorSetLayoutBinding(
            binding: binding,
            descriptorType: VK_DESCRIPTOR_TYPE_COMBINED_IMAGE_SAMPLER,
            descriptorCount: 1,
            stageFlags: VK_SHADER_STAGE_FRAGMENT_BIT,
        );
    }

    return [
        VkDescriptorSetLayoutBinding(
            binding: MATERIAL_UNIFORM,
            descriptorType: VK_DESCRIPTOR_TYPE_UNIFORM_BUFFER,
            descriptorCount: 1,
            stageFlags: VK_SHADER_STAGE_FRAGMENT_BIT,
        ),
        samplerBinding(MATERIAL_BASE_COLOR),
        samplerBinding(MATERIAL_METALLIC_ROUGHNESS),
        samplerBinding(MATERIAL_NORMAL),
        samplerBinding(MATERIAL_OCCLUSION),
        samplerBinding(MATERIAL_EMISSIVE),
        samplerBinding(MATERIAL_SPECULAR),
        samplerBinding(MATERIAL_SPECULAR_COLOR),
        samplerBinding(MATERIAL_CLEARCOAT),
        samplerBinding(MATERIAL_CLEARCOAT_ROUGHNESS),
        samplerBinding(MATERIAL_CLEARCOAT_NORMAL),
        samplerBinding(MATERIAL_SHEEN_COLOR),
        samplerBinding(MATERIAL_SHEEN_ROUGHNESS),
        samplerBinding(MATERIAL_ANISOTROPY),
        samplerBinding(MATERIAL_IRIDESCENCE),
        samplerBinding(MATERIAL_IRIDESCENCE_THICKNESS),
        samplerBinding(MATERIAL_TRANSMISSION),
        samplerBinding(MATERIAL_VOLUME_THICKNESS),
        samplerBinding(MATERIAL_GODOT_METALLIC),
        samplerBinding(MATERIAL_GODOT_ROUGHNESS),
    ];
}

private struct PbrPipelineBuilder
{
    PipelineFactory pipelines;

    this(PipelineFactory pipelines)
    {
        this.pipelines = pipelines;
    }

    private PbrPipelines createGltfPipelines(RenderPass renderPass, RenderPass shadowPass)
    {
        auto result = new PbrPipelines;
        result.factory = pipelines;

        result.skinned.pbr.ibl = createVariants!(true, "mesh_pbr_frag.spv", "mesh_pbr_frag_oit.spv")("PBR", renderPass);
        result.skinned.pbr.analytic = createVariants!(true, "mesh_pbr_frag_analytic.spv", "mesh_pbr_frag_oit_analytic.spv")("PBR analytic sky", renderPass);
        result.skinned.pbr.none = createVariants!(true, "mesh_pbr_frag_nosky.spv", "mesh_pbr_frag_oit_nosky.spv")("PBR no sky", renderPass);
        result.skinned.pbrCore.ibl = createVariants!(true, "mesh_pbr_frag_core.spv", "mesh_pbr_frag_core_oit.spv")("PBR core", renderPass);
        result.skinned.pbrCore.analytic = createVariants!(true, "mesh_pbr_frag_core_analytic.spv", "mesh_pbr_frag_core_oit_analytic.spv")("PBR core analytic sky", renderPass);
        result.skinned.pbrCore.none = createVariants!(true, "mesh_pbr_frag_core_nosky.spv", "mesh_pbr_frag_core_oit_nosky.spv")("PBR core no sky", renderPass);
        result.skinned.lit = createVariants!(true, "mesh_pbr_frag_lit.spv", "mesh_pbr_frag_lit_oit.spv")("PBR lit", renderPass);
        result.skinned.unlit = createVariants!(true, "mesh_pbr_frag_unlit.spv", "mesh_pbr_frag_unlit_oit.spv")("PBR unlit", renderPass);

        result.unskinned.pbr.ibl = createVariants!(false, "mesh_pbr_frag.spv", "mesh_pbr_frag_oit.spv")("PBR static", renderPass);
        result.unskinned.pbr.analytic = createVariants!(false, "mesh_pbr_frag_analytic.spv", "mesh_pbr_frag_oit_analytic.spv")("PBR static analytic sky", renderPass);
        result.unskinned.pbr.none = createVariants!(false, "mesh_pbr_frag_nosky.spv", "mesh_pbr_frag_oit_nosky.spv")("PBR static no sky", renderPass);
        result.unskinned.pbrCore.ibl = createVariants!(false, "mesh_pbr_frag_core.spv", "mesh_pbr_frag_core_oit.spv")("PBR static core", renderPass);
        result.unskinned.pbrCore.analytic = createVariants!(false, "mesh_pbr_frag_core_analytic.spv", "mesh_pbr_frag_core_oit_analytic.spv")("PBR static core analytic sky", renderPass);
        result.unskinned.pbrCore.none = createVariants!(false, "mesh_pbr_frag_core_nosky.spv", "mesh_pbr_frag_core_oit_nosky.spv")("PBR static core no sky", renderPass);
        result.unskinned.lit = createVariants!(false, "mesh_pbr_frag_lit.spv", "mesh_pbr_frag_lit_oit.spv")("PBR static lit", renderPass);
        result.unskinned.unlit = createVariants!(false, "mesh_pbr_frag_unlit.spv", "mesh_pbr_frag_unlit_oit.spv")("PBR static unlit", renderPass);

        createShadows!""(result, "PBR", shadowPass);
        return result;
    }

    private PbrPipelines createGodotPipelines(RenderPass renderPass, RenderPass shadowPass)
    {
        auto result = new PbrPipelines;
        result.factory = pipelines;

        result.skinned.pbr.ibl = createVariants!(true, "mesh_pbr_frag_godot.spv", "mesh_pbr_frag_oit_godot.spv")("Godot", renderPass);
        result.skinned.pbr.analytic = createVariants!(true, "mesh_pbr_frag_analytic_godot.spv", "mesh_pbr_frag_oit_analytic_godot.spv")("Godot analytic sky", renderPass);
        result.skinned.pbr.none = createVariants!(true, "mesh_pbr_frag_nosky_godot.spv", "mesh_pbr_frag_oit_nosky_godot.spv")("Godot no sky", renderPass);
        result.skinned.pbrCore.ibl = createVariants!(true, "mesh_pbr_frag_core_godot.spv", "mesh_pbr_frag_core_oit_godot.spv")("Godot core", renderPass);
        result.skinned.pbrCore.analytic = createVariants!(true, "mesh_pbr_frag_core_analytic_godot.spv", "mesh_pbr_frag_core_oit_analytic_godot.spv")("Godot core analytic sky", renderPass);
        result.skinned.pbrCore.none = createVariants!(true, "mesh_pbr_frag_core_nosky_godot.spv", "mesh_pbr_frag_core_oit_nosky_godot.spv")("Godot core no sky", renderPass);
        result.skinned.lit = createVariants!(true, "mesh_pbr_frag_lit_godot.spv", "mesh_pbr_frag_lit_oit_godot.spv")("Godot lit", renderPass);
        result.skinned.unlit = createVariants!(true, "mesh_pbr_frag_unlit_godot.spv", "mesh_pbr_frag_unlit_oit_godot.spv")("Godot unlit", renderPass);

        result.unskinned.pbr.ibl = createVariants!(false, "mesh_pbr_frag_godot.spv", "mesh_pbr_frag_oit_godot.spv")("Godot static", renderPass);
        result.unskinned.pbr.analytic = createVariants!(false, "mesh_pbr_frag_analytic_godot.spv", "mesh_pbr_frag_oit_analytic_godot.spv")("Godot static analytic sky", renderPass);
        result.unskinned.pbr.none = createVariants!(false, "mesh_pbr_frag_nosky_godot.spv", "mesh_pbr_frag_oit_nosky_godot.spv")("Godot static no sky", renderPass);
        result.unskinned.pbrCore.ibl = createVariants!(false, "mesh_pbr_frag_core_godot.spv", "mesh_pbr_frag_core_oit_godot.spv")("Godot static core", renderPass);
        result.unskinned.pbrCore.analytic = createVariants!(false, "mesh_pbr_frag_core_analytic_godot.spv", "mesh_pbr_frag_core_oit_analytic_godot.spv")("Godot static core analytic sky", renderPass);
        result.unskinned.pbrCore.none = createVariants!(false, "mesh_pbr_frag_core_nosky_godot.spv", "mesh_pbr_frag_core_oit_nosky_godot.spv")("Godot static core no sky", renderPass);
        result.unskinned.lit = createVariants!(false, "mesh_pbr_frag_lit_godot.spv", "mesh_pbr_frag_lit_oit_godot.spv")("Godot static lit", renderPass);
        result.unskinned.unlit = createVariants!(false, "mesh_pbr_frag_unlit_godot.spv", "mesh_pbr_frag_unlit_oit_godot.spv")("Godot static unlit", renderPass);

        createShadows!"_godot"(result, "Godot", shadowPass);
        return result;
    }

    private void createShadows(string maskSuffix)(PbrPipelines target, string prefix, RenderPass shadowPass)
    {
        const shadowState = FixedState(
            frontFace: VK_FRONT_FACE_COUNTER_CLOCKWISE,
            colorAttachmentCount: 0,
            depthBiasEnable: VK_TRUE,
            // Reverse Z: a negative bias moves the caster away from the light
            depthBiasConstantFactor: -1.25f,
            depthBiasSlopeFactor: -1.75f,
        );
        FixedState maskShadowState = shadowState;
        maskShadowState.cullMode = VK_CULL_MODE_NONE;

        VkDynamicState[] dynamicStates = [VK_DYNAMIC_STATE_VERTEX_INPUT_BINDING_STRIDE, VK_DYNAMIC_STATE_FRONT_FACE];

        const skinnedShadow = pipelines.declare(RenderTechnique(
            name: prefix ~ " shadow",
            stages: shadowShaderStages!"mesh_shadow_frag.spv"(),
            state: shadowState,
            dynamicStates: dynamicStates,
        ), 20);
        const unskinnedShadow = pipelines.declare(RenderTechnique(
            name: prefix ~ " static shadow",
            stages: staticShadowShaderStages!"mesh_shadow_frag.spv"(),
            state: shadowState,
            dynamicStates: dynamicStates,
        ), 20);
        const skinnedMaskShadow = pipelines.declare(RenderTechnique(
            name: prefix ~ " mask shadow",
            stages: shadowShaderStages!("mesh_shadow_mask_frag" ~ maskSuffix ~ ".spv")(),
            state: maskShadowState,
            dynamicStates: dynamicStates,
        ), 20);
        const unskinnedMaskShadow = pipelines.declare(RenderTechnique(
            name: prefix ~ " static mask shadow",
            stages: staticShadowShaderStages!("mesh_shadow_mask_frag" ~ maskSuffix ~ ".spv")(),
            state: maskShadowState,
            dynamicStates: dynamicStates,
        ), 20);

        target.skinnedShadow = LazyPipeline(pipelines, skinnedShadow, shadowPass, 0);
        target.unskinnedShadow = LazyPipeline(pipelines, unskinnedShadow, shadowPass, 0);
        target.skinnedMaskShadow = LazyPipeline(pipelines, skinnedMaskShadow, shadowPass, 0);
        target.unskinnedMaskShadow = LazyPipeline(pipelines, unskinnedMaskShadow, shadowPass, 0);
    }
    private static ShaderDecl[] shadowShaderStages(string fragmentSpv)()
    {
        return [
            shaderStage!"mesh_pbr_shadow_vert.spv"(
                VK_SHADER_STAGE_VERTEX_BIT,
                [
                    VkDescriptorSetLayoutBinding(
                        binding: MATERIAL_JOINTS,
                        descriptorType: VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                        descriptorCount: 1,
                        stageFlags: VK_SHADER_STAGE_VERTEX_BIT,
                    ),
                ],
                VkPushConstantRange(
                    stageFlags: VK_SHADER_STAGE_VERTEX_BIT,
                    offset: 0,
                    size: Matrix4x4f.sizeof,
                ),
                vertexInput(),
            ),
            fragmentStage!fragmentSpv(),
        ];
    }

    private static ShaderDecl[] staticShadowShaderStages(string fragmentSpv)()
    {
        return [
            shaderStage!"mesh_pbr_static_shadow_vert.spv"(
                VK_SHADER_STAGE_VERTEX_BIT,
                [
                    VkDescriptorSetLayoutBinding(
                        binding: MATERIAL_JOINTS,
                        descriptorType: VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                        descriptorCount: 1,
                        stageFlags: VK_SHADER_STAGE_VERTEX_BIT,
                    ),
                ],
                vertexInput: staticVertexInput(),
            ),
            fragmentStage!fragmentSpv(),
        ];
    }

    private PbrPipelineVariants createVariants(bool skinned, string baseSpv, string oitSpv)(
        string prefix, RenderPass renderPass)
    {
        auto stages = skinned ? shaderStages!baseSpv() : staticShaderStages!baseSpv();
        auto oitStages = skinned ? shaderStages!oitSpv() : staticShaderStages!oitSpv();
        auto ghostStages = skinned
            ? shaderStages!(ghostSpv!baseSpv)(ghostFragmentPush)
            : staticShaderStages!(ghostSpv!baseSpv)(ghostFragmentPush);

        VkDynamicState[] dynamicStates = [VK_DYNAMIC_STATE_VERTEX_INPUT_BINDING_STRIDE, VK_DYNAMIC_STATE_FRONT_FACE];

        PipelineKey declare(string suffix, ShaderDecl[] techniqueStages, FixedState state)
        {
            return pipelines.declare(RenderTechnique(
                name: prefix ~ suffix,
                stages: techniqueStages,
                state: state,
                dynamicStates: dynamicStates,
            ), 20);
        }

        const opaque = declare("", stages, FixedState(
            frontFace: VK_FRONT_FACE_COUNTER_CLOCKWISE,
            alphaToCoverage: VK_TRUE,
        ));
        const doubleSided = declare(" double sided", stages, FixedState(
            frontFace: VK_FRONT_FACE_COUNTER_CLOCKWISE,
            cullMode: VK_CULL_MODE_NONE,
            alphaToCoverage: VK_TRUE,
        ));
        // In reverse Z a positive bias pulls coplanar fragments towards the
        // camera. Without it embedded plates lose the depth test against the
        // concrete face and appear as a striped comb.
        const depthBiasedOpaque = declare(" depth biased", stages, FixedState(
            frontFace: VK_FRONT_FACE_COUNTER_CLOCKWISE,
            alphaToCoverage: VK_TRUE,
            depthBiasEnable: VK_TRUE,
            depthBiasConstantFactor: 2.0f,
            depthBiasSlopeFactor: 1.0f,
        ));
        const depthBiasedDoubleSided = declare(" double sided depth biased", stages, FixedState(
            frontFace: VK_FRONT_FACE_COUNTER_CLOCKWISE,
            cullMode: VK_CULL_MODE_NONE,
            alphaToCoverage: VK_TRUE,
            depthBiasEnable: VK_TRUE,
            depthBiasConstantFactor: 2.0f,
            depthBiasSlopeFactor: 1.0f,
        ));

        const blend = declare(" blend", stages, FixedState(
            frontFace: VK_FRONT_FACE_COUNTER_CLOCKWISE,
            blendEnable: VK_TRUE,
            depthWriteEnable: VK_FALSE,
        ));
        const doubleSidedBlend = declare(" double sided blend", stages, FixedState(
            frontFace: VK_FRONT_FACE_COUNTER_CLOCKWISE,
            cullMode: VK_CULL_MODE_NONE,
            blendEnable: VK_TRUE,
            depthWriteEnable: VK_FALSE,
        ));
        const ghostBlend = declare(" ghost blend", ghostStages, FixedState(
            frontFace: VK_FRONT_FACE_COUNTER_CLOCKWISE,
            blendEnable: VK_TRUE,
            depthWriteEnable: VK_FALSE,
        ));
        const doubleSidedGhostBlend = declare(" double sided ghost blend", ghostStages, FixedState(
            frontFace: VK_FRONT_FACE_COUNTER_CLOCKWISE,
            cullMode: VK_CULL_MODE_NONE,
            blendEnable: VK_TRUE,
            depthWriteEnable: VK_FALSE,
        ));
        const oit = declare(" oit", oitStages, FixedState(
            frontFace: VK_FRONT_FACE_COUNTER_CLOCKWISE,
            depthWriteEnable: VK_FALSE,
            colorWriteMask: 0,
        ));
        const doubleSidedOit = declare(" double sided oit", oitStages, FixedState(
            frontFace: VK_FRONT_FACE_COUNTER_CLOCKWISE,
            cullMode: VK_CULL_MODE_NONE,
            depthWriteEnable: VK_FALSE,
            colorWriteMask: 0,
        ));

        PbrPipelineVariants result;
        result.opaque = LazyPipeline(pipelines, opaque, renderPass, 1);
        result.doubleSided = LazyPipeline(pipelines, doubleSided, renderPass, 1);
        result.blend = LazyPipeline(pipelines, blend, renderPass, 1);
        result.doubleSidedBlend = LazyPipeline(pipelines, doubleSidedBlend, renderPass, 1);
        result.ghostBlend = LazyPipeline(pipelines, ghostBlend, renderPass, 1);
        result.doubleSidedGhostBlend = LazyPipeline(pipelines, doubleSidedGhostBlend, renderPass, 1);
        result.oit = LazyPipeline(pipelines, oit, renderPass, 1);
        result.doubleSidedOit = LazyPipeline(pipelines, doubleSidedOit, renderPass, 1);
        result.depthBiasedOpaque = LazyPipeline(pipelines, depthBiasedOpaque, renderPass, 1);
        result.depthBiasedDoubleSided = LazyPipeline(pipelines, depthBiasedDoubleSided, renderPass, 1);

        return result;
    }

    /// Queues every variant of both families, for the all warmup policy
}

/// Vertex stage of a skinned mesh pipeline, without the fragment part
package(pukan) ShaderDecl skinnedPbrVertexStage()
{
    return shaderStage!"mesh_pbr_vert.spv"(
        VK_SHADER_STAGE_VERTEX_BIT,
        [
            VkDescriptorSetLayoutBinding(
                binding: MATERIAL_JOINTS,
                descriptorType: VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                descriptorCount: 1,
                stageFlags: VK_SHADER_STAGE_VERTEX_BIT,
            ),
        ],
        VkPushConstantRange(
            stageFlags: VK_SHADER_STAGE_VERTEX_BIT,
            offset: 0,
            size: Matrix4x4f.sizeof,
        ),
        vertexInput(),
    );
}

/// Vertex stage of a static mesh pipeline, without the fragment part
package(pukan) ShaderDecl staticPbrVertexStage()
{
    return shaderStage!"mesh_pbr_static_vert.spv"(
        VK_SHADER_STAGE_VERTEX_BIT,
        [
            VkDescriptorSetLayoutBinding(
                binding: MATERIAL_JOINTS,
                descriptorType: VK_DESCRIPTOR_TYPE_STORAGE_BUFFER,
                descriptorCount: 1,
                stageFlags: VK_SHADER_STAGE_VERTEX_BIT,
            ),
        ],
        vertexInput: staticVertexInput(),
    );
}

/// Stages of a skinned mesh pipeline; `fragmentPush` is the pass data its
/// fragment shader reads after the model matrix
package(pukan) ShaderDecl[] shaderStages(string fragmentSpv)(VkPushConstantRange fragmentPush = VkPushConstantRange.init)
{
    return [
        skinnedPbrVertexStage(),
        fragmentStage!fragmentSpv(fragmentPush),
    ];
}

/// Stages of a static mesh pipeline
package(pukan) ShaderDecl[] staticShaderStages(string fragmentSpv)(VkPushConstantRange fragmentPush = VkPushConstantRange.init)
{
    return [
        staticPbrVertexStage(),
        fragmentStage!fragmentSpv(fragmentPush),
    ];
}

/// One pipeline family a client can combine with its own fragment stage.
/// The bindings are the fragment side of the family's pipeline layout.
struct PipelineFamily
{
    string name;
    ShaderDecl[] vertexStages;
    VkDescriptorSetLayoutBinding[] fragmentBindings;
}

/// Static PBR geometry and material bindings, for a custom fragment
PipelineFamily pbrStaticFamily()
{
    return PipelineFamily("PBR static", [staticPbrVertexStage()],
        fragmentBindings());
}

/// Skinned PBR geometry and material bindings, for a custom fragment
PipelineFamily pbrSkinnedFamily()
{
    return PipelineFamily("PBR skinned", [skinnedPbrVertexStage()],
        fragmentBindings());
}

/// Builds a pipeline from a family's vertex stages and a client fragment.
/// `variants` is the number of pipeline slots the line may use.
LazyPipeline customPipeline(
    PipelineFactory factory,
    RenderPass pass,
    string name,
    PipelineFamily family,
    ShaderDecl fragment,
    FixedState state,
    uint variants = 1,
)
{
    VkDynamicState[] dynamicStates = [
        VK_DYNAMIC_STATE_VERTEX_INPUT_BINDING_STRIDE,
        VK_DYNAMIC_STATE_FRONT_FACE,
    ];

    return LazyPipeline(
        factory,
        factory.declare(RenderTechnique(
            name: name,
            stages: family.vertexStages ~ fragment,
            state: state,
            dynamicStates: dynamicStates,
        ), variants),
        pass,
        1,
    );
}

package(pukan) ShaderDecl fragmentStage(string fragmentSpv)(VkPushConstantRange push = VkPushConstantRange.init)
{
    return shaderStage!fragmentSpv(
        VK_SHADER_STAGE_FRAGMENT_BIT,
        fragmentBindings(),
        push,
    );
}

/// Pipeline declarations the loader factories share
struct PbrPipelineSet
{
    PbrPipelines[PbrProfile] sets;
    /// Set layout the material descriptors are allocated from
    PipelineKey materialLayout;

    /// Queues every pipeline of the active profiles
    void warmAll()
    {
        warmKeys(keys());
    }

    /// Queues the given keys on every active profile
    void warmKeys(PipelineKey[] keys)
    {
        foreach(ref set; sets)
            set.warmKeys(keys);
    }

    /// Queues the selected variants of every active profile
    void warmVariants(Variants...)()
    {
        foreach(ref set; sets)
            static foreach(variant; Variants)
                set.warmVariant(variant);
    }

    /// Throws when any pipeline of the active profiles is missing
    void validateAll()
    {
        foreach(ref set; sets)
            set.validateAll();
    }

    /// Keys the active profiles declare, without duplicates
    PipelineKey[] keys()
    {
        PipelineKey[] result;

        foreach(ref set; sets)
            foreach(key; set.keys())
                if(!result.canFind(key))
                    result ~= key;

        return result;
    }

    /// Active pipeline set of a profile
    PbrPipelines pipelinesFor(PbrProfile profile)
    {
        auto found = profile in sets;
        assert(found !is null, "pipeline profile is not active");
        return *found;
    }
}

/// Declares the PBR pipelines of the active profiles
PbrPipelineSet createPbrPipelineSet(
    PipelineFactory pipelines,
    RenderPass renderPass,
    RenderPass shadowPass,
)
{
    auto builder = PbrPipelineBuilder(pipelines);
    PbrPipelineSet result;

    result.materialLayout = pipelines.declare(RenderTechnique(
        name: "PBR descriptor layout",
        stages: shaderStages!"mesh_pbr_frag.spv"(),
    ), 20);

    static if(pbrGltfActive)
        result.sets[PbrProfile.gltf] = builder.createGltfPipelines(renderPass, shadowPass);

    static if(pbrGodotActive)
        result.sets[PbrProfile.godot] = builder.createGodotPipelines(renderPass, shadowPass);

    return result;
}

unittest
{
    assert(ghostSpv!"mesh_pbr_frag.spv" == "mesh_pbr_frag_ghost.spv");
    assert(ghostSpv!"mesh_pbr_frag_core_oit_godot.spv" == "mesh_pbr_frag_core_oit_godot_ghost.spv");
    assert(ghostFragmentPush.offset == Matrix4x4f.sizeof);
}
