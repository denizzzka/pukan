#version 460

/// Panini post-process: reprojects a six-face cube map into a single Panini
/// view. D is the compression, S the vertical squeeze, hfov the horizontal
/// field of view in radians, viewport the rectangle to draw (x, y, w, h).
layout(set = 0, binding = 0) uniform samplerCube faceCube;

layout(push_constant) uniform Push
{
    float d;
    float squeeze;
    float hfov;
    float aspect;
    vec4 viewport;
} push;

layout(location = 0) out vec4 outColor;

const float PI = 3.14159265358979323846;

float paniniX(float theta, float phi)
{
    return push.d * sin(theta)
        / (push.d + cos(theta) + cos(phi));
}

float paniniY(float theta, float phi)
{
    return sin(phi) / (push.d + cos(theta) + cos(phi));
}

float invertTheta(float target, float halfFov)
{
    float lo = 0.0;
    float hi = halfFov;
    for(int i = 0; i < 20; ++i)
    {
        const float mid = 0.5 * (lo + hi);
        if(paniniX(mid, 0.0) < target)
            lo = mid;
        else
            hi = mid;
    }
    return 0.5 * (lo + hi);
}

float invertPhi(float theta, float target)
{
    float lo = -0.5 * PI;
    float hi = 0.5 * PI;
    for(int i = 0; i < 20; ++i)
    {
        const float mid = 0.5 * (lo + hi);
        if(paniniY(theta, mid) < target)
            lo = mid;
        else
            hi = mid;
    }
    return 0.5 * (lo + hi);
}

vec4 sampleCube(vec3 dir)
{
    vec3 a = abs(dir);
    uint face;
    float u;
    float v;
    float denom;

    if(a.x >= a.y && a.x >= a.z)
    {
        face = dir.x > 0.0 ? 0u : 1u;
        denom = a.x;
        u = dir.x > 0.0 ? dir.z : -dir.z;
        v = dir.y;
    }
    else if(a.y >= a.z)
    {
        face = dir.y > 0.0 ? 2u : 3u;
        denom = a.y;
        u = dir.y > 0.0 ? -dir.z : dir.z;
        v = dir.y > 0.0 ? -dir.x : dir.x;
    }
    else
    {
        face = dir.z > 0.0 ? 4u : 5u;
        denom = a.z;
        u = dir.z > 0.0 ? dir.x : -dir.x;
        v = dir.y;
    }

    vec3 forward;
    vec3 right;
    vec3 up;
    switch(face)
    {
    case 0u: forward = vec3(1,0,0); right = vec3(0,0,1);  up = vec3(0,1,0); break;
    case 1u: forward = vec3(-1,0,0); right = vec3(0,0,-1); up = vec3(0,1,0); break;
    case 2u: forward = vec3(0,1,0); right = vec3(0,0,-1);  up = vec3(0,0,-1); break;
    case 3u: forward = vec3(0,-1,0); right = vec3(0,0,1);  up = vec3(0,0,1); break;
    case 4u: forward = vec3(0,0,1); right = vec3(1,0,0);   up = vec3(0,1,0); break;
    default: forward = vec3(0,0,-1); right = vec3(-1,0,0); up = vec3(0,1,0); break;
    }

    return texture(faceCube,
        normalize(forward + right * u / denom + up * v / denom));
}

void main()
{
    const vec2 pixel = gl_FragCoord.xy - push.viewport.xy;
    const vec2 uv = pixel / push.viewport.zw;

    const float halfFov = 0.5 * push.hfov;
    const float xScale = paniniX(halfFov, 0.0);
    const float nx = (uv.x * 2.0 - 1.0) * xScale;
    const float squeeze = 1.0 + push.squeeze * abs(nx) / max(xScale, 0.001);
    const float ny = (1.0 - uv.y * 2.0) * xScale
        / (max(push.aspect, 0.001) * squeeze);

    const float theta = sign(nx) * invertTheta(abs(nx), halfFov);
    const float phi = invertPhi(theta, ny);

    const vec3 dir = vec3(
        sin(theta) * cos(phi),
        sin(phi),
        -cos(theta) * cos(phi)
    );

    const vec4 color = sampleCube(dir);
    outColor = vec4(color.rgb, 1.0);
}
