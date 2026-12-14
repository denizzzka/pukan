/// CPU mirror of the Panini reprojection in panini.frag. The GPU pass uses
/// these formulas in the fragment shader; keeping them here lets `dub test`
/// check the projection parameters without a device.
module pukan.graphics.g3d.panini_math;

import std.algorithm: max;
import std.math: PI, abs, sin, cos;

/// Horizontal extent of the Panini view for a compression D and half FOV
float paniniExtent(float d, float halfFov)
{
    return d * sin(halfFov) / (d + cos(halfFov) + 1.0f);
}

/// Projected horizontal coordinate of a direction in the Panini frame.
float paniniX(float theta, float phi, float d)
{
    return d * sin(theta) / (d + cos(theta) + cos(phi));
}

/// Projected vertical coordinate of the same direction.
float paniniY(float theta, float phi, float d)
{
    return sin(phi) / (d + cos(theta) + cos(phi));
}

/// Solves theta for a projected horizontal coordinate.
float invertTheta(float target, float halfFov, float d)
{
    float lo = 0.0f;
    float hi = halfFov;
    foreach(_; 0 .. 20)
    {
        const mid = 0.5f * (lo + hi);
        if(paniniX(mid, 0.0f, d) < target)
            lo = mid;
        else
            hi = mid;
    }
    return 0.5f * (lo + hi);
}

/// Solves phi for a projected vertical coordinate at a given theta.
float invertPhi(float theta, float target, float d)
{
    float lo = -0.5f * PI;
    float hi = 0.5f * PI;
    foreach(_; 0 .. 20)
    {
        const mid = 0.5f * (lo + hi);
        if(paniniY(theta, mid, d) < target)
            lo = mid;
        else
            hi = mid;
    }
    return 0.5f * (lo + hi);
}

/// Direction of one output pixel. `nx`, `ny` are centred device coordinates;
/// `squeeze` is the vertical squeeze S and `aspect` the view aspect.
Vector paniniDirection(float nx, float ny, float d, float squeeze,
                       float halfFov, float aspect)
{
    const xScale = paniniExtent(d, halfFov);
    const vertical = 1.0f + squeeze * abs(nx) / xScale;
    const sign = nx > 0.0f ? 1.0f : (nx < 0.0f ? -1.0f : 0.0f);
    const theta = sign * invertTheta(abs(nx), halfFov, d);
    const phi = invertPhi(theta, ny * xScale / max(aspect * vertical, 0.001f), d);
    return Vector(
        sin(theta) * cos(phi),
        sin(phi),
        -cos(theta) * cos(phi),
    );
}

/// Direction in the Panini local frame, as returned by `paniniDirection`.
struct Vector
{
    float x;
    float y;
    float z;

    float length() const => x * x + y * y + z * z;
}

unittest
{
    import std.math: approxEqual;

    enum d = 0.4f;
    enum squeeze = -0.05f;
    enum halfFov = 110.0f * PI / 180.0f;
    enum aspect = 800.0f / 600.0f;
    const extent = paniniExtent(d, halfFov);

    assert(extent > 0.0f);
    assert(approxEqual(paniniX(halfFov, 0.0f, d), extent, 1e-5f, 1e-5f));

    // Meridians are straight: theta ignores the vertical coordinate
    foreach(nx; [-0.9f, -0.3f, 0.0f, 0.4f, 0.8f])
    {
        const reference = paniniDirection(nx, 0.0f, d, squeeze, halfFov, aspect);
        foreach(ny; [-0.6f, 0.25f, 0.9f])
        {
            const other = paniniDirection(nx, ny, d, squeeze, halfFov, aspect);
            assert(approxEqual(other.x / max(abs(other.z), 0.001f),
                reference.x / max(abs(reference.z), 0.001f), 1e-4f, 1e-4f));
        }
    }
}

unittest
{
    import std.math: approxEqual;

    enum d = 0.4f;
    enum squeeze = -0.05f;
    enum halfFov = 110.0f * PI / 180.0f;
    enum aspect = 800.0f / 600.0f;

    // Parallels curve: the height of a fixed latitude changes towards the edges
    const centre = paniniDirection(0.0f, 0.5f, d, squeeze, halfFov, aspect);
    const edge = paniniDirection(0.8f, 0.5f, d, squeeze, halfFov, aspect);
    assert(!approxEqual(centre.y, edge.y, 1e-3f, 1e-3f));

    // Left/right symmetry
    const left = paniniDirection(-0.7f, 0.4f, d, squeeze, halfFov, aspect);
    const right = paniniDirection(0.7f, 0.4f, d, squeeze, halfFov, aspect);
    assert(approxEqual(left.x, -right.x, 1e-4f, 1e-4f));
    assert(approxEqual(left.y, right.y, 1e-4f, 1e-4f));
    assert(approxEqual(left.z, right.z, 1e-4f, 1e-4f));

    // D changes the compression and the field of view keeps its edge
    assert(paniniExtent(0.6f, halfFov) > paniniExtent(0.4f, halfFov));
    const wide = paniniDirection(0.9f, 0.0f, d, squeeze, halfFov, aspect);
    const narrow = paniniDirection(0.9f, 0.0f, d, squeeze, 70.0f * PI / 180.0f, aspect);
    assert(abs(wide.x) > abs(narrow.x));

    foreach(nx; [-1.0f, 0.0f, 1.0f])
    {
        const v = paniniDirection(nx, 0.0f, d, squeeze, halfFov, aspect);
        assert(approxEqual(v.length(), 1.0f, 1e-4f, 1e-4f));
    }
}
