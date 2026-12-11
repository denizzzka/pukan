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
    float maxDistance = 12.0f;
    float confirmSeconds = 0.3f;
    float smoothing = 5.0f;

    private Preset stable = Preset.room;
    private Preset candidate = Preset.room;
    private float candidateTime = 0.0f;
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
        // An open side is capped at the probe range so a doorway does not make
        // the next room look like one enormous hall
        if(left.hit || right.hit)
            spanX = (left.hit ? left.t : maxDistance) + (right.hit ? right.t : maxDistance);
        if(front.hit || back.hit)
            spanZ = (front.hit ? front.t : maxDistance) + (back.hit ? back.t : maxDistance);

        const size = min(spanX, spanZ);
        const longSpan = max(spanX, spanZ);
        const height = floorDistance + ceilingDistance;
        const open = !up.hit || tags.get(up.collider) == AcousticSurface.sky;
        const wet = down.hit && tags.get(down.collider) == AcousticSurface.water;

        int metalCount;
        int stoneCount;
        int softCount;
        int tileCount;
        int concreteCount;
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
                case concrete: concreteCount++; break;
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
        else if(stoneCount > 0 || concreteCount > 0)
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
        else if(height > 5.5f && size > 12.0f)
            wanted = Preset.arena;
        else if(size < 4.5f && longSpan > 8.0f)
            wanted = softCount > 0 ? Preset.carpetedHallway : Preset.stoneCorridor;
        else if(height > 4.5f && size > 8.0f)
            wanted = Preset.hallway;
        else if(tileCount > 0 && height < 4.0f)
            wanted = Preset.bathroom;
        else if(size < 6.0f && height < 3.5f)
        {
            if(metalCount > 0)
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

unittest
{
    import dlib.math: translationMatrix;
    import pukan.physics: Collider, CollisionShape;

    auto world = new CollisionWorld;

    Collider floor;
    floor.shape = CollisionShape.box(Vector3f(4, 0.2f, 4));
    floor.transform = translationMatrix(Vector3f(0, -0.1f, 0));
    const floorId = world.add(floor);

    Collider ceiling;
    ceiling.shape = CollisionShape.box(Vector3f(4, 0.2f, 4));
    ceiling.transform = translationMatrix(Vector3f(0, 3.1f, 0));
    world.add(ceiling);

    foreach(x; [-2.1f, 2.1f])
    {
        Collider wall;
        wall.shape = CollisionShape.box(Vector3f(0.2f, 3.2f, 4));
        wall.transform = translationMatrix(Vector3f(x, 1.5f, 0));
        world.add(wall);
    }
    foreach(z; [-2.1f, 2.1f])
    {
        Collider wall;
        wall.shape = CollisionShape.box(Vector3f(4, 3.2f, 0.2f));
        wall.transform = translationMatrix(Vector3f(0, 1.5f, z));
        world.add(wall);
    }

    world.build();

    SurfaceTags tags;
    tags.set(floorId, AcousticSurface.tile);

    AcousticProbe probe;
    AcousticRoom room;
    foreach(_; 0 .. 5)
        room = probe.probe(world, Vector3f(0, 1.3f, 0), tags, 0.1f);

    assert(room.preset == Preset.bathroom);
    assert(!room.wet);
    assert(room.height > 2.9f && room.height < 3.3f);

    Collider water;
    water.shape = CollisionShape.box(Vector3f(2, 0.04f, 2));
    water.transform = translationMatrix(Vector3f(0, 0.02f, 0));
    const waterId = world.add(water);
    world.build();
    tags.set(waterId, AcousticSurface.water);

    room = probe.probe(world, Vector3f(0, 1.3f, 0), tags, 0.1f);
    assert(room.wet);
    assert(room.preset == Preset.water);
}
