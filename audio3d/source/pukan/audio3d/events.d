module pukan.audio3d.events;

import core.time: MonoTime;
import dlib.math: Vector3f;
import pukan.audio3d.binding;
import pukan.audio3d.buffer: SoundBuffer;
import pukan.audio3d.context: checkError;
import pukan.audio3d.reverb: ReverbBus;
import pukan.audio3d.source: SoundSource;
import pukan.physics: CollisionWorld;
import std.algorithm: clamp, max;
import std.random: uniform;

/// Seconds for sound to travel `distance` world units.
float delayFor(float distance, float speedOfSound = 343.0f)
{
    return distance / speedOfSound;
}

/// High-frequency gain of the direct path after travelling `distance`.
/// No loss up to 20 units, about 0.36 at 100 and 0.044 at 300.
float gainHfFor(float distance)
{
    if(distance <= 20.0f)
        return 1.0f;
    const excess = (distance - 20.0f) / 60.0f;
    return 1.0f / (1.0f + excess * excess);
}

/// A sound fired at a world position and heard later by the listener.
struct SoundEvent
{
    Vector3f position;
    SoundBuffer buffer;
    float gain = 1.0f;
    bool instant;
}

/// Plays queued events after the flight time and filters distant ones.
final class DelayedEventQueue
{
    /// World units per second.
    float speedOfSound = 343.0f;
    /// Direct-path gain when a collider blocks the line to the event.
    float occlusionGain = 0.35f;
    /// Logs every started event with its applied gain.
    bool debugLog;
    /// Upper bound for one voice after distance and occlusion.
    float maxGain = 4.0f;
    /// Pitch of a voice is `pitchBase + uniform(0, pitchJitter)`.
    float pitchBase = 0.96f;
    float pitchJitter = 0.08f;
    /// Horizontal spread of a voice around its event position.
    float positionJitter = 0.12f;

    private struct Pending
    {
        SoundEvent sound;
        Vector3f listener;
        double playAt;
    }

    private Pending[] pending;
    private SoundSource[] sources;
    private uint[] filters;
    private size_t nextSource;
    private CollisionWorld world;
    private ReverbBus bus;
    private bool propagation = true;

    /// Values of the last event posted, for a debug overlay.
    double lastDistance;
    double lastDelay;
    double lastGainHf;
    bool lastOccluded;

    /// `voiceCount` is the number of events that can sound at once.
    this(CollisionWorld world, ReverbBus bus, int voiceCount = 12)
    {
        this.world = world;
        this.bus = bus;

        if(voiceCount < 1)
            voiceCount = 1;
        foreach(_; 0 .. voiceCount)
            sources ~= new SoundSource;

        if(bus.available)
        {
            filters.length = sources.length;
            foreach(ref generated; filters)
            {
                alGenFilters(1, &generated);
                alFilteri(generated, alFilterType, alFilterLowpass);
            }
            checkError("DelayedEventQueue.this");
        }
    }

    @property size_t voiceCount() const
    {
        return sources.length;
    }

    ~this()
    {
        foreach(filter; filters)
            if(filter != 0)
                alDeleteFilters(1, &filter);
    }

    @property void propagationEnabled(bool value)
    {
        propagation = value;
    }

    @property bool propagationEnabled() const
    {
        return propagation;
    }

    /// Remembers an event; `listener` is the position at the moment of firing.
    void post(SoundEvent sound, in Vector3f listener)
    {
        const distance = (sound.position - listener).length;
        lastDistance = distance;
        lastGainHf = gainHfFor(distance);
        lastOccluded = isOccluded(listener, sound.position);

        if(!propagation || sound.instant)
        {
            lastDelay = 0.0;
            play(sound, listener);
            return;
        }

        lastDelay = delayFor(distance, speedOfSound);
        pending ~= Pending(sound, listener, nowSeconds() + lastDelay);
    }

    /// Starts events whose flight time has elapsed. Call once per frame.
    void update(in Vector3f listener)
    {
        if(pending.length == 0)
            return;

        const now = nowSeconds();
        size_t remaining;
        foreach(p; pending)
        {
            if(p.playAt <= now)
                play(p.sound, listener);
            else
                pending[remaining++] = p;
        }
        pending.length = remaining;
    }

    private size_t activeVoiceCount()
    {
        size_t count;
        foreach(source; sources)
            if(source.playing())
                count++;
        return count;
    }

    /// Returns null when every voice is busy, so a playing sound is never cut.
    private SoundSource acquire(out size_t index)
    {
        foreach(offset; 0 .. sources.length)
        {
            const candidate = (nextSource + offset) % sources.length;
            if(!sources[candidate].playing())
            {
                nextSource = (candidate + 1) % sources.length;
                index = candidate;
                return sources[candidate];
            }
        }
        return null;
    }

    private void play(SoundEvent sound, in Vector3f listener)
    {
        const distance = (sound.position - listener).length;
        const occluded = isOccluded(listener, sound.position);
        lastGainHf = gainHfFor(distance);
        lastOccluded = occluded;

        const active = activeVoiceCount();
        const appliedGain = clamp(sound.gain * (occluded ? occlusionGain : 1.0f)
            / (1.0f + distance * 0.005f), 0.0f, maxGain)
            / cast(float) max(1, active);
        size_t index;
        auto source = acquire(index);
        if(source is null)
        {
            if(debugLog)
            {
                import std.stdio: writeln;
                writeln("sound event dropped: all voices busy");
            }
            return;
        }

        source.pitch = pitchBase + uniform(0.0f, pitchJitter);
        const spread = positionJitter;
        source.position = sound.position + Vector3f(
            uniform(-spread, spread),
            uniform(-spread * 0.4f, spread * 0.4f),
            uniform(-spread, spread));

        if(debugLog)
        {
            import core.time: MonoTime;
            import std.stdio: writefln;
            writefln("sound event t=%d d=%.3f gain=%.3f hf=%.3f occluded=%s slot=%d active=%d",
                (MonoTime.currTime - MonoTime.zero).total!"msecs", distance, appliedGain,
                lastGainHf, occluded, index, active);
        }

        source.buffer = sound.buffer;
        source.position = sound.position;
        source.gain = appliedGain;

        const filter = filters.length ? filters[index] : 0;
        if(filter != 0)
        {
            alFilterf(filter, alLowpassGain, 1.0f);
            alFilterf(filter, alLowpassGainHf, cast(float) lastGainHf);
            source.directFilter(filter);
        }
        else
            source.directFilter(0);

        if(bus.available)
            source.sendTo(bus.slotIds);
        source.play();
    }

    private bool isOccluded(in Vector3f listener, in Vector3f position)
    {
        if(world is null)
            return false;

        const direction = position - listener;
        const distance = direction.length;
        if(distance < 0.01f)
            return false;

        return world.raycast(listener, direction / distance, distance - 0.01f).hit;
    }
}

private double nowSeconds()
{
    return cast(double) (MonoTime.currTime - MonoTime.zero).total!"nsecs" * 1e-9;
}

unittest
{
    assert(delayFor(343.0f) == 1.0f);
    assert(delayFor(100.0f) < 0.3f);
    assert(delayFor(0.0f) == 0.0f);

    assert(gainHfFor(10.0f) == 1.0f);
    assert(gainHfFor(20.0f) == 1.0f);
    assert(gainHfFor(100.0f) > 0.3f && gainHfFor(100.0f) < 0.4f);
    assert(gainHfFor(300.0f) > 0.04f && gainHfFor(300.0f) < 0.05f);
    assert(gainHfFor(500.0f) < gainHfFor(300.0f));
}
