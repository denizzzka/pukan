module pukan.audio3d.reverb;

import pukan.audio3d.acoustic: AcousticRoom;
import pukan.audio3d.binding;
import pukan.audio3d.context: AudioContext, checkError;
import std.algorithm: clamp;

/// Rooms the probe can pick. Presets are the EAX/EFX neighbours of the ones
/// described for Quake II, including a couple of house-specific ones.
enum Preset
{
    room,
    bathroom,
    metalRoom,
    stoneRoom,
    hallway,
    carpetedHallway,
    stoneCorridor,
    arena,
    open,
    water,
}

/// EAX reverb settings written to an EFX effect, one field per property.
struct ReverbParams
{
    float density = 1;
    float diffusion = 1;
    float gain = 0.3162f;
    float gainHF = 0.8913f;
    float gainLF = 1;
    float decayTime = 1.49f;
    float decayHfRatio = 0.83f;
    float decayLfRatio = 1;
    float reflectionsGain = 0.05f;
    float reflectionsDelay = 0.007f;
    float lateReverbGain = 1.2589f;
    float lateReverbDelay = 0.011f;
    float airAbsorptionGainHF = 0.9943f;
    float roomRolloffFactor = 0.0f;
    int decayHfLimit = 1;
}

/// Values follow the Creative EAX preset list exposed in efx-presets.h.
private static immutable ReverbParams[Presets.count] presets = [
    /* room */             ReverbParams(0.4287f, 1, 0.3162f, 0.5929f, 1, 0.40f, 0.83f, 1, 0.1503f, 0.002f, 1.0629f, 0.003f, 0.9943f, 0, 1),
    /* bathroom */         ReverbParams(0.1715f, 1, 0.3162f, 0.2512f, 1, 1.49f, 0.54f, 1, 0.6531f, 0.007f, 3.2734f, 0.011f, 0.9943f, 0, 1),
    /* metalRoom */        ReverbParams(0.4287f, 1, 0.3162f, 1.0f, 1, 0.90f, 1.20f, 1, 0.2500f, 0.002f, 1.4000f, 0.003f, 0.9943f, 0, 1),
    /* stoneRoom */        ReverbParams(1.0f, 1, 0.3162f, 0.7079f, 1, 2.31f, 0.64f, 1, 0.4411f, 0.012f, 1.1003f, 0.017f, 0.9943f, 0, 1),
    /* hallway */          ReverbParams(0.3645f, 1, 0.3162f, 0.7079f, 1, 1.49f, 0.59f, 1, 0.2458f, 0.007f, 1.6615f, 0.011f, 0.9943f, 0, 1),
    /* carpetedHallway */  ReverbParams(0.4287f, 1, 0.3162f, 0.0100f, 1, 0.30f, 0.10f, 1, 0.1215f, 0.002f, 0.1531f, 0.030f, 0.9943f, 0, 1),
    /* stoneCorridor */    ReverbParams(1.0f, 1, 0.3162f, 0.7612f, 1, 2.70f, 0.79f, 1, 0.2472f, 0.013f, 1.5758f, 0.020f, 0.9943f, 0, 1),
    /* arena */            ReverbParams(1.0f, 1, 0.3162f, 0.4477f, 1, 7.24f, 0.33f, 1, 0.2612f, 0.020f, 1.0186f, 0.030f, 0.9943f, 0, 1),
    /* open */             ReverbParams(0.7f, 0.5f, 0.0400f, 0.4000f, 1, 0.40f, 0.55f, 1, 0.0200f, 0.005f, 0.0800f, 0.010f, 0.9943f, 0, 1),
    /* water */            ReverbParams(0.1715f, 1, 0.5000f, 0.2512f, 1, 1.49f, 0.54f, 1, 0.9000f, 0.007f, 3.2734f, 0.011f, 0.9943f, 0, 1),
];

private struct Presets
{
    enum count = Preset.max + 1;
}

/// Two EAX reverb effects crossfaded between slots, so a room change never
/// detaches the effect a playing source is hearing.
final class ReverbBus
{
    private AudioContext context;
    private uint[2] effects;
    private uint[2] slots;
    private size_t active;
    private ReverbParams current;
    private float fade;
    private bool fading;
    private bool on = true;

    /// Seconds to crossfade between two room presets.
    float fadeSeconds = 0.5f;

    this(AudioContext context)
    {
        this.context = context;
        if(!context.efx)
            return;

        foreach(i; 0 .. 2)
        {
            alGenEffects(1, &effects[i]);
            alEffecti(effects[i], alEffectType, alEffectEaxReverb);
            alGenAuxiliaryEffectSlots(1, &slots[i]);
        }

        current = presets[Preset.room];
        applyParams(effects[0], current);
        alAuxiliaryEffectSloti(slots[0], alEffectSlotEffect, cast(int) effects[0]);
        updateGains();
        checkError("ReverbBus.this");
    }

    ~this()
    {
        foreach(i; 0 .. 2)
        {
            if(slots[i] != 0)
                alDeleteAuxiliaryEffectSlots(1, &slots[i]);
            if(effects[i] != 0)
                alDeleteEffects(1, &effects[i]);
        }
    }

    bool available() const nothrow @nogc
    {
        return slots[0] != 0;
    }

    /// Both slots; sources send to each with send indices 0 and 1.
    uint[2] slotIds() const nothrow @nogc
    {
        return slots;
    }

    @property bool enabled() const nothrow @nogc
    {
        return on;
    }

    @property void enabled(bool value) nothrow @nogc
    {
        on = value;
        updateGains();
    }

    /// Blends towards the room's preset and starts a crossfade when needed.
    void apply(in AcousticRoom room, float dt)
    {
        if(!available)
            return;

        ReverbParams target = presets[room.preset];
        target.gainHF *= room.hfScale;
        target.decayHfRatio *= room.decayHfScale;
        target.reflectionsGain *= room.reflectionScale;
        target.decayTime *= clamp(room.size / 5.0f, 0.7f, 2.0f);

        target.density = clamp(target.density, 0.0f, 1.0f);
        target.diffusion = clamp(target.diffusion, 0.0f, 1.0f);
        target.gain = clamp(target.gain, 0.0f, 1.0f);
        target.gainHF = clamp(target.gainHF, 0.0f, 1.0f);
        target.gainLF = clamp(target.gainLF, 0.0f, 1.0f);
        target.decayTime = clamp(target.decayTime, 0.1f, 20.0f);
        target.decayHfRatio = clamp(target.decayHfRatio, 0.1f, 2.0f);
        target.decayLfRatio = clamp(target.decayLfRatio, 0.1f, 2.0f);
        target.reflectionsGain = clamp(target.reflectionsGain, 0.0f, 3.16f);
        target.reflectionsDelay = clamp(target.reflectionsDelay, 0.0f, 0.3f);
        target.lateReverbGain = clamp(target.lateReverbGain, 0.0f, 3.16f);
        target.lateReverbDelay = clamp(target.lateReverbDelay, 0.0f, 0.1f);
        target.airAbsorptionGainHF = clamp(target.airAbsorptionGainHF, 0.892f, 1.0f);
        target.roomRolloffFactor = clamp(target.roomRolloffFactor, 0.0f, 10.0f);

        const alpha = clamp(dt * 1.5f, 0.0f, 1.0f);
        bool changed;
        changed |= blend(current.density, target.density, alpha);
        changed |= blend(current.diffusion, target.diffusion, alpha);
        changed |= blend(current.gain, target.gain, alpha);
        changed |= blend(current.gainHF, target.gainHF, alpha);
        changed |= blend(current.gainLF, target.gainLF, alpha);
        changed |= blend(current.decayTime, target.decayTime, alpha);
        changed |= blend(current.decayHfRatio, target.decayHfRatio, alpha);
        changed |= blend(current.decayLfRatio, target.decayLfRatio, alpha);
        changed |= blend(current.reflectionsGain, target.reflectionsGain, alpha);
        changed |= blend(current.reflectionsDelay, target.reflectionsDelay, alpha);
        changed |= blend(current.lateReverbGain, target.lateReverbGain, alpha);
        changed |= blend(current.lateReverbDelay, target.lateReverbDelay, alpha);
        changed |= blend(current.airAbsorptionGainHF, target.airAbsorptionGainHF, alpha);
        changed |= blend(current.roomRolloffFactor, target.roomRolloffFactor, alpha);
        changed |= current.decayHfLimit != target.decayHfLimit;
        current.decayHfLimit = target.decayHfLimit;

        if(changed && !fading)
        {
            const next = 1 - active;
            alAuxiliaryEffectSloti(slots[next], alEffectSlotEffect, 0);
            applyParams(effects[next], current);
            alAuxiliaryEffectSloti(slots[next], alEffectSlotEffect, cast(int) effects[next]);
            fading = true;
            fade = 0.0f;
            checkError("ReverbBus.apply");
        }

        if(fading)
        {
            fade = clamp(fade + dt / fadeSeconds, 0.0f, 1.0f);
            updateGains();
            if(fade >= 1.0f)
            {
                active = 1 - active;
                fading = false;
                updateGains();
            }
        }
    }

    private void updateGains() nothrow @nogc
    {
        if(!available)
            return;
        const first = on ? (fading ? 1.0f - fade : cast(float)(active == 0)) : 0.0f;
        const second = on ? (fading ? fade : cast(float)(active == 1)) : 0.0f;
        alAuxiliaryEffectSlotf(slots[0], alEffectSlotGain, first);
        alAuxiliaryEffectSlotf(slots[1], alEffectSlotGain, second);
    }

    private static void applyParams(uint effect, in ReverbParams p)
    {
        alEffectf(effect, alEaxReverbDensity, p.density);
        alEffectf(effect, alEaxReverbDiffusion, p.diffusion);
        alEffectf(effect, alEaxReverbGain, p.gain);
        alEffectf(effect, alEaxReverbGainHf, p.gainHF);
        alEffectf(effect, alEaxReverbGainLf, p.gainLF);
        alEffectf(effect, alEaxReverbDecayTime, p.decayTime);
        alEffectf(effect, alEaxReverbDecayHfRatio, p.decayHfRatio);
        alEffectf(effect, alEaxReverbDecayLfRatio, p.decayLfRatio);
        alEffectf(effect, alEaxReverbReflectionsGain, p.reflectionsGain);
        alEffectf(effect, alEaxReverbReflectionsDelay, p.reflectionsDelay);
        alEffectf(effect, alEaxReverbLateReverbGain, p.lateReverbGain);
        alEffectf(effect, alEaxReverbLateReverbDelay, p.lateReverbDelay);
        alEffectf(effect, alEaxReverbAirAbsorptionGainHf, p.airAbsorptionGainHF);
        alEffectf(effect, alEaxReverbRoomRolloffFactor, p.roomRolloffFactor);
        alEffecti(effect, alEaxReverbDecayHfLimit, p.decayHfLimit);
    }
}

private bool blend(ref float current, float target, float alpha)
{
    const next = current + (target - current) * alpha;
    const changed = absDifference(next - current) > 0.02f;
    current = next;
    return changed;
}

private float absDifference(float value)
{
    return value < 0 ? -value : value;
}
