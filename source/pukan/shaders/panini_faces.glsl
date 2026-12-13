#ifndef PANINI_FACES_GLSL
#define PANINI_FACES_GLSL

/// Face basis of the six cube views. The renderer builds each view with
/// right = cross(forward, up), so the projection and any test pattern must
/// reconstruct directions with the same axes.
void paniniFaceBasis(uint face, out vec3 forward, out vec3 right, out vec3 up)
{
    if(face == 0u)
    {
        forward = vec3(1, 0, 0); right = vec3(0, 0, 1); up = vec3(0, 1, 0);
    }
    else if(face == 1u)
    {
        forward = vec3(-1, 0, 0); right = vec3(0, 0, -1); up = vec3(0, 1, 0);
    }
    else if(face == 2u)
    {
        forward = vec3(0, 1, 0); right = vec3(-1, 0, 0); up = vec3(0, 0, -1);
    }
    else if(face == 3u)
    {
        forward = vec3(0, -1, 0); right = vec3(-1, 0, 0); up = vec3(0, 0, 1);
    }
    else if(face == 4u)
    {
        forward = vec3(0, 0, 1); right = vec3(-1, 0, 0); up = vec3(0, 1, 0);
    }
    else
    {
        forward = vec3(0, 0, -1); right = vec3(1, 0, 0); up = vec3(0, 1, 0);
    }
}

uint paniniFaceOf(vec3 dir)
{
    const vec3 a = abs(dir);
    if(a.x >= a.y && a.x >= a.z)
        return dir.x > 0.0 ? 0u : 1u;
    if(a.y >= a.z)
        return dir.y > 0.0 ? 2u : 3u;
    return dir.z > 0.0 ? 4u : 5u;
}

#endif
