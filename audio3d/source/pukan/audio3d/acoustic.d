module pukan.audio3d.acoustic;

import dlib.math: Vector3f;
import pukan.audio3d.reverb: Preset;
import pukan.physics.world: CollisionWorld, RayHit;
import std.algorithm: clamp, max, min;

/// Surface of a collider, used to pick the acoustic character of its room.
enum AcousticSurface
{
    concrete,
    stone,
    metal,
    wood,
    tile,
    soft,
    water,
    sky,
}

/// Side table of collider id to surface. Kept out of `Collider` so core pukan
/// has no audio dependency.
struct SurfaceTags
{
    private AcousticSurface[uint] tags;

    void set(uint colliderId, AcousticSurface surface)
    {
        tags[colliderId] = surface;
    }

    AcousticSurface get(uint colliderId, AcousticSurface fallback = AcousticSurface.concrete) const
    {
        const found = colliderId in tags;
        return found is null ? fallback : *found;
    }
}

/// Result of one acoustic probe, also what the reverb bus applies.
struct AcousticRoom
{
    Preset preset;
    /// Smoothed horizontal room span in world units.
    float size;
    float height;
    /// No ceiling hit: a street or an open hall.
    bool open;
    /// Water right under the listener, including shallow water.
    bool wet;
    /// High-frequency multiplier from the hit materials.
    float hfScale = 1.0f;
    /// Decay-high-ratio multiplier from the hit materials.
    float decayHfScale = 1.0f;
    /// Early-reflection multiplier, raised over water.
    float reflectionScale = 1.0f;

    string toString() const
    {
        import std.format: format;
        return format!("%s size=%.1f height=%.1f hf=%.2f wet=%s open=%s")(
            preset, size, height, hfScale, wet, open);
    }
}

/// Casts six rays around the listener and classifies the room they describe.
/// Preset changes need three confirmations within `confirmSeconds` so walking
/// through a doorway does not make the reverb flicker. Water is immediate.
struct AcousticProbe
{
    float maxDistance = 20.0f;
    float confirmSeconds = 0.3f;
    float smoothing = 5.0f;

    private Preset stable = Preset.room;
    private Preset candidate = Preset.room;
    private float candidateTime;
    private float smoothSize = 4.0f;
    private float smoothHeight = 3.0f;

    AcousticRoom probe(
        in CollisionWorld world,
        in Vector3f eye,
        in SurfaceTags tags,
        float dt,
    )
    {
        const RayHit down = world.raycast(eye, Vector3f(0, -1, 0), maxDistance);
        const RayHit up = world.raycast(eye, Vector3f(0, 1, 0), maxDistance);
        const RayHit left = world.raycast(eye, Vector3f(-1, 0, 0), maxDistance);
        const RayHit right = world.raycast(eye, Vector3f(1, 0, 0), maxDistance);
        const RayHit front = world.raycast(eye, Vector3f(0, 0, -1), maxDistance);
        const RayHit back = world.raycast(eye, Vector3f(0, 0, 1), maxDistance);

        const RayHit[6] rays = [down, up, left, right, front, back];

        float floorDistance = maxDistance;
        float ceilingDistance = maxDistance;
        float spanX = maxDistance * 2;
        float spanZ = maxDistance * 2;
        if(down.hit) floorDistance = down.t;
        if(up.hit) ceilingDistance = up.t;
        if(left.hit && right.hit) spanX = left.t + right.t;
        if(front.hit && back.hit) spanZ = front.t + back.t;

        const size = min(spanX, spanZ);
        const longSpan = max(spanX, spanZ);
        const height = floorDistance + ceilingDistance;
        const open = !up.hit || tags.get(up.collider) == AcousticSurface.sky;
        const wet = down.hit && tags.get(down.collider) == AcousticSurface.water;

        int metalCount;
        int stoneCount;
        int softCount;
        int tileCount;
        foreach(hit; rays)
        {
            if(!hit.hit)
                continue;
            final switch(tags.get(hit.collider)) with(AcousticSurface)
            {
                case metal:   metalCount++; break;
                case stone:   stoneCount++; break;
                case soft:    softCount++;  break;
                case tile:    tileCount++;  break;
                case wood:    softCount++;  break;
                case concrete: stoneCount++; break;
                case water:
                case sky:     break;
            }
        }

        AcousticRoom result;
        result.size = smoothSize;
        result.height = smoothHeight;
        result.open = open;
        result.wet = wet;

        if(metalCount > 0 && metalCount >= stoneCount && metalCount >= softCount)
        {
            result.hfScale = 1.35f;
            result.decayHfScale = 1.3f;
        }
        else if(softCount > 0 && softCount >= stoneCount)
        {
            result.hfScale = 0.55f;
            result.decayHfScale = 0.65f;
        }
        else if(stoneCount > 0)
        {
            result.hfScale = 0.75f;
            result.decayHfScale = 0.85f;
        }

        if(tileCount > 0 || wet)
            result.reflectionScale = 1.4f;

        Preset wanted;
        if(wet)
            wanted = Preset.water;
        else if(open)
            wanted = Preset.open;
        else if(height > 8.0f || longSpan > 24.0f)
            wanted = Preset.arena;
        else if(size < 3.5f && longSpan > 8.0f)
            wanted = softCount > 0 ? Preset.carpetedHallway : Preset.stoneCorridor;
        else if(height > 4.5f && size > 8.0f)
            wanted = Preset.hallway;
        else if(size < 6.0f && height < 3.5f)
        {
            if(tileCount > 0)
                wanted = Preset.bathroom;
            else if(metalCount > 0)
                wanted = Preset.metalRoom;
            else if(softCount > 0)
                wanted = Preset.carpetedHallway;
            else
                wanted = Preset.room;
        }
        else
            wanted = stoneCount > 0 ? Preset.stoneRoom : Preset.room;

        candidate = wanted;
        candidateTime = candidate == stable ? 0.0f : candidateTime + dt;
        if(candidateTime >= confirmSeconds || wet)
        {
            stable = candidate;
            candidateTime = 0.0f;
        }
        result.preset = stable;

        const alpha = clamp(dt * smoothing, 0.0f, 1.0f);
        smoothSize += (size - smoothSize) * alpha;
        smoothHeight += (height - smoothHeight) * alpha;
        result.size = smoothSize;
        result.height = smoothHeight;

        return result;
    }

    /// Called when the listener teleports, so the old room does not linger.
    void reset(in Vector3f eye, in CollisionWorld world, in SurfaceTags tags)
    {
        smoothSize = 4.0f;
        smoothHeight = 3.0f;
        candidateTime = 0.0f;
        stable = Preset.room;
        probe(world, eye, tags, confirmSeconds);
    }

    Preset currentPreset() const
    {
        return stable;
    }
}
