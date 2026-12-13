#version 460

/// Panini post-process: reprojects a six-face image array into a single Panini
/// view. D is the compression, S the vertical squeeze, hfov the horizontal
/// field of view in radians, viewport the rectangle to draw (x, y, w, h).
layout(set = 0, binding = 0) uniform sampler2DArray faceCube;

layout(push_constant) uniform Push
{
    float d;
    float squeeze;
    float hfov;
    float aspect;
    vec4 viewport;
    vec4 camRight;
    vec4 camUp;
    vec4 camForward;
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

/// Each face uses the view basis the renderer used; right = cross(forward, up)
vec4 sampleCube(vec3 dir)
{
    const vec3 a = abs(dir);
    uint face;
    float denom;
    vec3 forward;
    vec3 right;
    vec3 up;

    if(a.x >= a.y && a.x >= a.z)
    {
        face = dir.x > 0.0 ? 0u : 1u;
        denom = a.x;
        if(face == 0u)
        {
            forward = vec3(1, 0, 0); right = vec3(0, 0, 1); up = vec3(0, 1, 0);
        }
        else
        {
            forward = vec3(-1, 0, 0); right = vec3(0, 0, -1); up = vec3(0, 1, 0);
        }
    }
    else if(a.y >= a.z)
    {
        face = dir.y > 0.0 ? 2u : 3u;
        denom = a.y;
        if(face == 2u)
        {
            forward = vec3(0, 1, 0); right = vec3(-1, 0, 0); up = vec3(0, 0, -1);
        }
        else
        {
            forward = vec3(0, -1, 0); right = vec3(-1, 0, 0); up = vec3(0, 0, 1);
        }
    }
    else
    {
        face = dir.z > 0.0 ? 4u : 5u;
        denom = a.z;
        if(face == 4u)
        {
            forward = vec3(0, 0, 1); right = vec3(-1, 0, 0); up = vec3(0, 1, 0);
        }
        else
        {
            forward = vec3(0, 0, -1); right = vec3(1, 0, 0); up = vec3(0, 1, 0);
        }
    }

    const float u = 0.5 * (dot(dir, right) / denom + 1.0);
    const float v = 0.5 * (1.0 - dot(dir, up) / denom);
    return texture(faceCube, vec3(u, v, float(face)));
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

    const vec3 viewDir = vec3(
        sin(theta) * cos(phi),
        sin(phi),
        -cos(theta) * cos(phi)
    );
    const vec3 dir = push.camRight.xyz * viewDir.x
        + push.camUp.xyz * viewDir.y
        - push.camForward.xyz * viewDir.z;

    const vec4 color = sampleCube(dir);
    outColor = vec4(color.rgb, 1.0);
}
