#version 460

#include "panini_faces.glsl"

/// Synthetic test pattern for the Panini projection. Longitude and latitude
/// lines are drawn every 15 degrees. In the Panini view meridians stay straight
/// and parallels curve, which makes D, S and the field of view measurable.
layout(push_constant) uniform Push
{
    uint face;
    float faceSize;
} push;

layout(location = 0) out vec4 outColor;

const float PI = 3.14159265358979323846;

void main()
{
    const vec2 uv = gl_FragCoord.xy / push.faceSize;
    const float u = uv.x * 2.0 - 1.0;
    const float v = 1.0 - uv.y * 2.0;

    vec3 forward;
    vec3 right;
    vec3 up;
    paniniFaceBasis(push.face, forward, right, up);
    const vec3 dir = normalize(forward + right * u + up * v);

    const float lon = atan(dir.x, -dir.z);
    const float lat = asin(clamp(dir.y, -1.0, 1.0));

    const float step15 = PI / 12.0;
    const float lonDist = abs(mod(lon + 0.5 * step15, step15) - 0.5 * step15);
    const float latDist = abs(mod(lat + 0.5 * step15, step15) - 0.5 * step15);

    const float lonLine = 1.0 - smoothstep(0.0, fwidth(lon) * 1.2, lonDist);
    const float latLine = 1.0 - smoothstep(0.0, fwidth(lat) * 1.2, latDist);
    const float meridian = 1.0 - smoothstep(0.0, fwidth(lon) * 1.6, abs(lon));
    const float equator = 1.0 - smoothstep(0.0, fwidth(lat) * 1.6, abs(lat));

    const vec3 tint = vec3(0.10, 0.12, 0.16)
        + vec3(0.06, 0.04, 0.02) * abs(dir.y)
        + vec3(0.02, 0.04, 0.06) * abs(dir.z);

    vec3 color = tint;
    color = mix(color, vec3(0.72, 0.75, 0.80), max(lonLine, latLine) * 0.85);
    color = mix(color, vec3(0.95, 0.22, 0.18), meridian);
    color = mix(color, vec3(0.20, 0.90, 0.30), equator);

    outColor = vec4(color, 1.0);
}
