
#include "material.glsl"
#include "material_bindings.h"
#include "fog_volume.glsl"
#ifdef SECTION
#include "section.glsl"
#endif
#ifdef OIT
#include "oit.glsl"
// The list is a side effect: without this, occluded fragments still record
layout(early_fragment_tests) in;
#endif

layout(binding = MATERIAL_UNIFORM) uniform MaterialBlock
{
    Material material;
} ubo;

#ifdef GHOST_ALPHA
// Ghosts read the multiplier from a push constant so callers keep control of
// it; the vertex model matrix occupies the first range of the same layout.
layout(push_constant) uniform GhostAlpha
{
    layout(offset = 64) float value;
} ghostAlpha;
#endif

layout(binding = MATERIAL_BASE_COLOR) uniform sampler2D baseColorTexture;
layout(binding = MATERIAL_METALLIC_ROUGHNESS) uniform sampler2D metallicRoughnessTexture;
layout(binding = MATERIAL_NORMAL) uniform sampler2D normalTexture;
layout(binding = MATERIAL_OCCLUSION) uniform sampler2D occlusionTexture;
layout(binding = MATERIAL_EMISSIVE) uniform sampler2D emissiveTexture;
layout(binding = MATERIAL_SPECULAR) uniform sampler2D specularTexture;
layout(binding = MATERIAL_SPECULAR_COLOR) uniform sampler2D specularColorTexture;
layout(binding = MATERIAL_CLEARCOAT) uniform sampler2D clearcoatTexture;
layout(binding = MATERIAL_CLEARCOAT_ROUGHNESS) uniform sampler2D clearcoatRoughnessTexture;
layout(binding = MATERIAL_CLEARCOAT_NORMAL) uniform sampler2D clearcoatNormalTexture;
layout(binding = MATERIAL_SHEEN_COLOR) uniform sampler2D sheenColorTexture;
layout(binding = MATERIAL_SHEEN_ROUGHNESS) uniform sampler2D sheenRoughnessTexture;
layout(binding = MATERIAL_ANISOTROPY) uniform sampler2D anisotropyTexture;
layout(binding = MATERIAL_IRIDESCENCE) uniform sampler2D iridescenceTexture;
layout(binding = MATERIAL_IRIDESCENCE_THICKNESS) uniform sampler2D iridescenceThicknessTexture;
layout(binding = MATERIAL_TRANSMISSION) uniform sampler2D transmissionTexture;
layout(binding = MATERIAL_VOLUME_THICKNESS) uniform sampler2D volumeThicknessTexture;
#ifdef GODOT_MATERIAL
layout(binding = MATERIAL_GODOT_METALLIC) uniform sampler2D godotMetallicTexture;
layout(binding = MATERIAL_GODOT_ROUGHNESS) uniform sampler2D godotRoughnessTexture;
#endif

layout(location = 0) in vec3 fragColor;
layout(location = 1) in vec2 fragTextureCoord;
layout(location = 2) in vec3 fragNormal;
layout(location = 3) in vec3 fragPosition;
layout(location = 4) in vec4 fragTangent;
layout(location = 5) in vec2 fragTextureCoord1;

layout(location = 0) out vec4 outColor;

vec3 perturbNormalFromDerivatives(sampler2D normalMap, float scale, vec3 normal, vec3 position, vec2 uv, bool twoChannel)
{
    const vec4 texel = texture(normalMap, uv);
    vec3 sampled;

    if(twoChannel)
    {
        const vec2 xy = texel.rg * 2.0 - 1.0;
        sampled = vec3(xy, sqrt(max(0.0, 1.0 - dot(xy, xy))));
    }
    else
        sampled = texel.xyz * 2.0 - 1.0;

    const vec3 mapNormal = vec3(sampled.xy * scale, sampled.z);

    const vec3 dp1 = dFdx(position);
    const vec3 dp2 = dFdy(position);
    const vec2 duv1 = dFdx(uv);
    const vec2 duv2 = dFdy(uv);

    const vec3 dp2perp = cross(dp2, normal);
    const vec3 dp1perp = cross(normal, dp1);
    const vec3 T = dp2perp * duv1.x + dp1perp * duv2.x;
    const vec3 B = dp2perp * duv1.y + dp1perp * duv2.y;

    const mat3 TBN = mat3(normalize(T), normalize(B), normalize(normal));
    const vec3 perturbed = TBN * mapNormal;

    // Normal-map padding is often flat or empty; a texel blended in at an
    // island edge leaves no direction, which used to become a white pixel
    return dot(perturbed, perturbed) > 1e-8 ? normalize(perturbed) : normalize(normal);
}

vec3 perturbNormalFromTangent(sampler2D normalMap, float scale, vec3 normal, vec3 position, vec2 uv, vec4 tangent, bool twoChannel)
{
    const vec3 N = normalize(normal);
    const vec3 T = tangent.xyz - N * dot(N, tangent.xyz);
    const vec3 B = cross(N, T) * (tangent.w < 0.0 ? -1.0 : 1.0);

    // Geometry derivatives stay continuous across UV seams, so they survive
    // where the texture coordinate derivative flips.
    const vec2 uvDx = vec2(
        dot(dFdx(position), T) / dot(T, T),
        dot(dFdx(position), B) / dot(B, B)
    );
    const vec2 uvDy = vec2(
        dot(dFdy(position), T) / dot(T, T),
        dot(dFdy(position), B) / dot(B, B)
    );

    const vec4 texel = textureGrad(normalMap, uv, uvDx, uvDy);
    vec3 sampled;

    if(twoChannel)
    {
        const vec2 xy = texel.rg * 2.0 - 1.0;
        sampled = vec3(xy, sqrt(max(0.0, 1.0 - dot(xy, xy))));
    }
    else
        sampled = texel.xyz * 2.0 - 1.0;

    const vec3 mapNormal = vec3(sampled.xy * scale, sampled.z);
    const mat3 TBN = mat3(normalize(T), normalize(B), N);
    const vec3 perturbed = TBN * mapNormal;

    // Same guard as above, for the frame built from the vertex tangent
    return dot(perturbed, perturbed) > 1e-8 ? normalize(perturbed) : N;
}

float materialChannel(sampler2D map, vec2 uv, int channel)
{
    const vec4 sampled = texture(map, uv);
    switch(channel)
    {
        case 0: return sampled.r;
        case 1: return sampled.g;
        case 2: return sampled.b;
        case 3: return sampled.a;
        default: return dot(sampled.rgb, vec3(0.333333));
    }
}

void pukanPbrMain()
{
#ifdef SECTION
    // Only the section pipeline defines SECTION, so the normal pipelines
    // compile the test out entirely
    if(sectionParams.z > 1.5)
    {
        // Capsule from the camera to the far centre
        const vec3 a = frameUbo.frame.cameraPosition.xyz;
        const vec3 b = sectionShape.xyz;
        const vec3 pa = fragPosition - a;
        const vec3 ba = b - a;
        const float h = clamp(dot(pa, ba) / max(dot(ba, ba), 1e-8), 0.0, 1.0);
        if(length(pa - ba * h) < sectionShape.w)
            discard;
    }
    else if(sectionParams.z > 0.5)
    {
        const vec3 offset = fragPosition - sectionShape.xyz;
        if(dot(offset, offset) < sectionShape.w * sectionShape.w)
            discard;
    }
    else if(dot(fragPosition, sectionShape.xyz) + sectionShape.w < 0.0)
        discard;
#endif

    const Material material = ubo.material;
    const uint flags = materialFlags(material);

    vec2 uv = fragTextureCoord;
#ifdef GODOT_MATERIAL
    uv = fragTextureCoord * material.uvTransform.xy + material.uvTransform.zw;
#endif

    const vec2 uv1 = fragTextureCoord1;

    const vec4 base = materialBaseColor(material, fragColor, materialUV(material, MATERIAL_BASE_COLOR, uv, uv1), baseColorTexture);

    const uint alphaMode = uint(material.params.z);
    const bool masked = alphaMode == MATERIAL_ALPHA_MASK;

    // Alpha to coverage: a masked fragment keeps its alpha, and the
    // multisampled pass resolves the fraction of samples it covers. The
    // derivative widens the cutoff by one pixel; the discard below it stays,
    // so masks survive a pass without multisampling, where alpha is ignored.
    float outAlpha = 1.0;
#ifndef OIT
    if(masked)
    {
        const float width = max(fwidth(base.a), 1e-5);
        const float coverage = clamp((base.a - material.alphaParams.x) / width + 0.5, 0.0, 1.0);

        if(base.a < material.alphaParams.x)
            discard;

        outAlpha = coverage;
    }
    else
#endif
    if(alphaMode == MATERIAL_ALPHA_BLEND)
        outAlpha = base.a;

    vec3 color;

#ifdef UNLIT
    // Base color alone; no basis, maps or light
    color = base.rgb;
#elif defined(LIT)
    vec3 normal = normalize(fragNormal);
    if((flags & MATERIAL_FLAG_DERIVED_NORMALS) != 0u)
        normal = normalize(cross(dFdx(fragPosition), dFdy(fragPosition)));

    vec3 emissive = material.emissiveFactor.rgb;
    if((flags & MATERIAL_FLAG_EMISSIVE_TEXTURE) != 0u)
        emissive *= texture(emissiveTexture, materialUV(material, MATERIAL_EMISSIVE, uv, uv1)).rgb;

    const vec3 lightDirection = sunDirection();
    const float direct = max(dot(normal, lightDirection), 0.0)
        * shadowFactor(fragPosition, normal);

    color = base.rgb * (0.6 + 0.6 * direct) + emissive;
#else
    {
        vec3 normal = normalize(fragNormal);
        if((flags & MATERIAL_FLAG_DERIVED_NORMALS) != 0u)
            normal = normalize(cross(dFdx(fragPosition), dFdy(fragPosition)));
        if((flags & MATERIAL_FLAG_NORMAL_TEXTURE) != 0u)
        {
            const vec2 normalUv = materialUV(material, MATERIAL_NORMAL, uv, uv1);

            if((flags & MATERIAL_FLAG_VERTEX_TANGENT) != 0u)
                normal = perturbNormalFromTangent(normalTexture, material.metallicRoughness.z, normal, fragPosition, normalUv, fragTangent, (flags & MATERIAL_FLAG_GODOT_NORMAL_TWO_CHANNEL) != 0u);
            else
                normal = perturbNormalFromDerivatives(normalTexture, material.metallicRoughness.z, normal, fragPosition, normalUv, (flags & MATERIAL_FLAG_GODOT_NORMAL_TWO_CHANNEL) != 0u);
        }

        // Isolated white pixels appeared on distant normal-mapped surfaces:
        // a normal that changes within a pixel makes the lobe too narrow
        const vec3 normalDx = dFdx(normal);
        const vec3 normalDy = dFdy(normal);
        const float roughnessVariance = 0.25 * (dot(normalDx, normalDx) + dot(normalDy, normalDy));

        vec2 metallicRoughness = material.metallicRoughness.xy;
#ifdef GODOT_MATERIAL
        if((flags & MATERIAL_FLAG_GODOT_METALLIC_TEXTURE) != 0u)
            metallicRoughness.x *= materialChannel(godotMetallicTexture, materialUV(material, MATERIAL_GODOT_METALLIC, uv, uv1), material.textureChannels.x);
        if((flags & MATERIAL_FLAG_GODOT_ROUGHNESS_TEXTURE) != 0u)
            metallicRoughness.y *= materialChannel(godotRoughnessTexture, materialUV(material, MATERIAL_GODOT_ROUGHNESS, uv, uv1), material.textureChannels.y);
#else
        if((flags & MATERIAL_FLAG_METALLIC_ROUGHNESS_TEXTURE) != 0u)
        {
            const vec3 sampled = texture(metallicRoughnessTexture, materialUV(material, MATERIAL_METALLIC_ROUGHNESS, uv, uv1)).rgb;
            metallicRoughness.y *= sampled.g;
            metallicRoughness.x *= sampled.b;
        }
#endif

        float ao = 1.0;
        if((flags & MATERIAL_FLAG_OCCLUSION_TEXTURE) != 0u)
        {
            const float occlusion = materialChannel(occlusionTexture, materialUV(material, MATERIAL_OCCLUSION, uv, uv1), material.textureChannels.z);
            ao = mix(1.0, occlusion, material.metallicRoughness.w);
        }

        vec3 emissive = material.emissiveFactor.rgb;
        if((flags & MATERIAL_FLAG_EMISSIVE_TEXTURE) != 0u)
            emissive *= texture(emissiveTexture, materialUV(material, MATERIAL_EMISSIVE, uv, uv1)).rgb;

        Surface surface;
        surface.albedo = base.rgb;
        surface.normal = normal;
        surface.clearcoatNormal = normal;
        surface.position = fragPosition;
        surface.emissive = emissive;
        surface.metallic = metallicRoughness.x;
        surface.roughness = metallicRoughness.y;
        surface.ao = ao;
        // A shadowmask reuses the baked occlusion where one is authored
        surface.shadowmask = (flags & MATERIAL_FLAG_SHADOWMASK) != 0u ? ao : 1.0;
        surface.roughnessVariance = roughnessVariance;

#ifndef CORE
        vec3 specularColor = material.specular.rgb;
        float specularWeight = material.specular.a;
        if((flags & MATERIAL_FLAG_SPECULAR_TEXTURE) != 0u)
            specularWeight *= texture(specularTexture, materialUV(material, MATERIAL_SPECULAR, uv, uv1)).a;
        if((flags & MATERIAL_FLAG_SPECULAR_COLOR_TEXTURE) != 0u)
            specularColor *= texture(specularColorTexture, materialUV(material, MATERIAL_SPECULAR_COLOR, uv, uv1)).rgb;

        // The IOR sets the base reflectance, specular tints and scales it
        const vec3 specularF0 = dielectricF0(material, specularColor, specularWeight);

        float clearcoat = material.clearcoat.x;
        if((flags & MATERIAL_FLAG_CLEARCOAT_TEXTURE) != 0u)
            clearcoat *= texture(clearcoatTexture, materialUV(material, MATERIAL_CLEARCOAT, uv, uv1)).r;

        float clearcoatRoughness = material.clearcoat.y;
        if((flags & MATERIAL_FLAG_CLEARCOAT_ROUGHNESS_TEXTURE) != 0u)
            clearcoatRoughness *= texture(clearcoatRoughnessTexture, materialUV(material, MATERIAL_CLEARCOAT_ROUGHNESS, uv, uv1)).g;

        vec3 clearcoatNormal = normal;
        if(clearcoat > 0.0 && (flags & MATERIAL_FLAG_CLEARCOAT_NORMAL_TEXTURE) != 0u)
        {
            const vec2 clearcoatNormalUv = materialUV(material, MATERIAL_CLEARCOAT_NORMAL, uv, uv1);

            if((flags & MATERIAL_FLAG_VERTEX_TANGENT) != 0u)
                clearcoatNormal = perturbNormalFromTangent(clearcoatNormalTexture, material.clearcoat.z, normal, fragPosition, clearcoatNormalUv, fragTangent, false);
            else
                clearcoatNormal = perturbNormalFromDerivatives(clearcoatNormalTexture, material.clearcoat.z, normal, fragPosition, clearcoatNormalUv, false);
        }

        vec3 sheenColor = material.sheen.rgb;
        if((flags & MATERIAL_FLAG_SHEEN_COLOR_TEXTURE) != 0u)
            sheenColor *= texture(sheenColorTexture, materialUV(material, MATERIAL_SHEEN_COLOR, uv, uv1)).rgb;

        float sheenRoughness = material.sheen.a;
        if((flags & MATERIAL_FLAG_SHEEN_ROUGHNESS_TEXTURE) != 0u)
            sheenRoughness *= texture(sheenRoughnessTexture, materialUV(material, MATERIAL_SHEEN_ROUGHNESS, uv, uv1)).a;

        float anisotropy = material.anisotropy.x;
        vec2 anisotropyDirection = vec2(1.0, 0.0);

        if((flags & MATERIAL_FLAG_ANISOTROPY_TEXTURE) != 0u)
        {
            const vec3 sampled = texture(anisotropyTexture, materialUV(material, MATERIAL_ANISOTROPY, uv, uv1)).rgb;
            anisotropyDirection = sampled.rg * 2.0 - 1.0;
            anisotropy *= sampled.b;
        }

        vec3 anisotropyTangent = vec3(1.0, 0.0, 0.0);
        vec3 anisotropyBitangent = vec3(0.0, 1.0, 0.0);

        if(anisotropy > 0.0)
        {
            const float rotation = material.anisotropy.y;
            const vec2 rotationCosSin = vec2(cos(rotation), sin(rotation));
            anisotropyDirection = mat2(
                rotationCosSin.x, rotationCosSin.y,
                -rotationCosSin.y, rotationCosSin.x
            ) * normalize(anisotropyDirection);

            if((flags & MATERIAL_FLAG_VERTEX_TANGENT) != 0u)
            {
                anisotropyTangent = fragTangent.xyz;
                anisotropyBitangent = cross(normal, anisotropyTangent) * (fragTangent.w < 0.0 ? -1.0 : 1.0);
            }
            else
            {
                const vec3 dp1 = dFdx(fragPosition);
                const vec3 dp2 = dFdy(fragPosition);
                const vec2 duv1 = dFdx(uv);
                const vec2 duv2 = dFdy(uv);
                const vec3 dp2perp = cross(dp2, normal);
                const vec3 dp1perp = cross(normal, dp1);
                anisotropyTangent = dp2perp * duv1.x + dp1perp * duv2.x;
                anisotropyBitangent = dp2perp * duv1.y + dp1perp * duv2.y;
            }

            // Keep the frame orthonormal against the shading normal
            anisotropyTangent = normalize(anisotropyTangent - normal * dot(normal, anisotropyTangent));
            anisotropyBitangent = normalize(cross(normal, anisotropyTangent));
        }

        float iridescenceFactor = material.iridescence.x;
        if((flags & MATERIAL_FLAG_IRIDESCENCE_TEXTURE) != 0u)
            iridescenceFactor *= texture(iridescenceTexture, materialUV(material, MATERIAL_IRIDESCENCE, uv, uv1)).r;

        float iridescenceThickness = material.iridescence.w;
        if((flags & MATERIAL_FLAG_IRIDESCENCE_THICKNESS_TEXTURE) != 0u)
        {
            const float sampled = texture(iridescenceThicknessTexture, materialUV(material, MATERIAL_IRIDESCENCE_THICKNESS, uv, uv1)).g;
            iridescenceThickness = mix(material.iridescence.z, material.iridescence.w, sampled);
        }

        if(iridescenceThickness <= 0.0)
            iridescenceFactor = 0.0;

        float transmission = material.transmission.x;
        if((flags & MATERIAL_FLAG_TRANSMISSION_TEXTURE) != 0u)
            transmission *= texture(transmissionTexture, materialUV(material, MATERIAL_TRANSMISSION, uv, uv1)).r;

        float volumeThickness = material.volume.x;
        if((flags & MATERIAL_FLAG_VOLUME_THICKNESS_TEXTURE) != 0u)
            volumeThickness *= texture(volumeThicknessTexture, materialUV(material, MATERIAL_VOLUME_THICKNESS, uv, uv1)).g;

        surface.dielectricF0 = specularF0;
        surface.dielectricF90 = specularWeight;
        surface.clearcoat = clearcoat;
        surface.clearcoatRoughness = clearcoatRoughness;
        surface.clearcoatNormal = clearcoatNormal;
        surface.sheenColor = sheenColor;
        surface.sheenRoughness = sheenRoughness;
        surface.tangent = anisotropyTangent;
        surface.bitangent = anisotropyBitangent;
        surface.anisotropyDirection = anisotropyDirection;
        surface.anisotropy = anisotropy;
        surface.iridescenceFactor = iridescenceFactor;
        surface.iridescenceIor = material.iridescence.y;
        surface.iridescenceThickness = iridescenceThickness;
        surface.transmission = transmission;
        surface.ior = material.iorParams.x;
        surface.volumeThickness = volumeThickness;
        surface.attenuationDistance = material.volume.y;
        surface.dispersion = material.volume.z;
        surface.attenuationColor = material.attenuationColor.rgb;
#else
        // Defaults that make the core path match glTF's own material defaults
        surface.dielectricF0 = dielectricF0(material, material.specular.rgb, material.specular.a);
        surface.dielectricF90 = material.specular.a;
        surface.clearcoat = 0.0;
        surface.clearcoatRoughness = 0.0;
        surface.sheenColor = vec3(0.0);
        surface.sheenRoughness = 0.0;
        surface.tangent = vec3(1.0, 0.0, 0.0);
        surface.bitangent = vec3(0.0, 1.0, 0.0);
        surface.anisotropyDirection = vec2(1.0, 0.0);
        surface.anisotropy = 0.0;
        surface.iridescenceFactor = 0.0;
        surface.iridescenceIor = 1.3;
        surface.iridescenceThickness = 0.0;
        surface.transmission = 0.0;
        surface.ior = 1.5;
        surface.volumeThickness = 0.0;
        surface.attenuationDistance = 0.0;
        surface.dispersion = 0.0;
        surface.attenuationColor = vec3(1.0);
#endif

        color = shadePbr(surface);
        color = applyFog(color, fragPosition);
        color = toneMap(color * frameUbo.frame.exposureParams.x,
            uint(frameUbo.frame.tonemapParams.x), frameUbo.frame.tonemapParams.y);
    }
#endif

#if defined(UNLIT) || defined(LIT)
    // These paths stop at display colour, so fog blends in after the shading
    color = applyFog(color, fragPosition);
#endif

#ifdef GHOST_ALPHA
    outAlpha *= ghostAlpha.value;
#endif

#ifdef OIT
    oitStoreFragment(vec4(color, outAlpha));
#endif

    outColor = vec4(color, outAlpha);
}
