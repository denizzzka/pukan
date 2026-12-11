module pukan.audio3d.footsteps;

import dlib.math: Vector3f;
import pukan.audio3d.acoustic: AcousticSurface, SurfaceTags;
import pukan.audio3d.buffer: SoundBuffer;
import pukan.audio3d.reverb: ReverbBus;
import pukan.audio3d.source: SoundSource;
import pukan.physics.world: CollisionWorld;
import std.algorithm: max;
import std.math: sqrt;
import std.random: uniform;

/// Plays a step after every `stepDistance` of horizontal travel. The sample set
/// comes from a ray under the listener, so a wooden floor and a tiled bathroom
/// sound different.
final class FootstepPlayer
{
    /// Samples indexed by `AcousticSurface`. A surface with no samples stays silent.
    SoundBuffer[][AcousticSurface.max + 1] sets;

    float stepDistance = 0.7f;
    float gain = 0.8f;
    /// Logs every step with its surface and applied gain.
    bool debugLog;

    private SoundSource[] sources;
    private size_t nextSource;
    private CollisionWorld world;
    private SurfaceTags tags;
    private ReverbBus bus;
    private Vector3f last;
    private bool hasLast;
    private float travelled;
    private size_t stepIndex;

    this(CollisionWorld world, SurfaceTags tags, ReverbBus bus)
    {
        this.world = world;
        this.tags = tags;
        this.bus = bus;
        foreach(_; 0 .. 3)
            sources ~= new SoundSource;
    }

    /// Used on a teleport so the jump does not count as a step.
    void reset(in Vector3f position)
    {
        last = position;
        hasLast = true;
        travelled = 0.0f;
    }

    void update(in Vector3f position, float dt)
    {
        if(!hasLast)
        {
            reset(position);
            return;
        }

        const dx = position.x - last.x;
        const dz = position.z - last.z;
        travelled += sqrt(dx * dx + dz * dz);
        last = position;

        if(travelled < stepDistance)
            return;
        travelled -= stepDistance;

        const hit = world.raycast(position, Vector3f(0, -1, 0), 3.0f);
        const surface = hit.hit ? tags.get(hit.collider) : AcousticSurface.concrete;
        auto available = sets[surface];
        if(available.length == 0)
            return;

        auto source = sources[nextSource];
        nextSource = (nextSource + 1) % sources.length;
        source.buffer = available[stepIndex++ % available.length];
        source.pitch = 0.94f + uniform(0.0f, 0.12f);
        size_t active;
        foreach(voice; sources)
            if(voice.playing())
                active++;
        const stepGain = gain * (surface == AcousticSurface.water ? 0.75f : 1.0f)
            / cast(float) max(1, active);
        source.gain = stepGain;
        if(debugLog)
        {
            import core.time: MonoTime;
            import std.stdio: writefln;
            writefln("sound step t=%d surface=%s gain=%.3f",
                (MonoTime.currTime - MonoTime.zero).total!"msecs", surface, stepGain);
        }
        source.position = position;
        if(bus.available)
            source.sendTo(bus.slotIds);
        source.play();
    }
}
