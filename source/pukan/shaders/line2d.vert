#version 460

layout(push_constant) uniform Push
{
    vec2 viewport;
} pc;

layout(location = 0) in vec2 corner;
layout(location = 1) in vec4 p0;   // x, y in framebuffer pixels; z = clip z; w = width
layout(location = 2) in vec4 p1;
layout(location = 3) in vec4 color;

layout(location = 0) out vec4 fragColor;

vec4 toClip(vec4 point)
{
    // Vulkan NDC +Y points down the framebuffer, so a top-left pixel y grows
    // towards +1, not -1.
    return vec4(point.x / pc.viewport.x * 2.0 - 1.0,
                point.y / pc.viewport.y * 2.0 - 1.0,
                point.z,
                1.0);
}

void main()
{
    const vec4 c0 = toClip(p0);
    const vec4 c1 = toClip(p1);
    const vec2 d = (c1.xy - c0.xy) * pc.viewport;
    const float len = length(d);
    const vec2 dir = len > 1e-6 ? d / len : vec2(1.0, 0.0);
    const vec2 normal = vec2(-dir.y, dir.x);

    vec4 clip = corner.x < 0.5 ? c0 : c1;
    clip.xy += normal * (corner.y * p0.w / pc.viewport);
    gl_Position = clip;
    fragColor = color;
}
