module pukan.audio3d.source;

import dlib.math: Vector3f;
import pukan.audio3d.binding;
import pukan.audio3d.buffer: SoundBuffer;
import pukan.audio3d.context: checkError;

/// One OpenAL source. A source is reusable: set a buffer, tweak gain/pitch,
/// then play it again.
final class SoundSource
{
    private immutable uint id;

    this()
    {
        uint generated;
        alGenSources(1, &generated);
        id = generated;
        checkError("SoundSource.this");
    }

    ~this()
    {
        if(id != 0)
            alDeleteSources(1, &id);
    }

    @property void buffer(SoundBuffer value)
    {
        alSourceStop(id);
        alSourcei(id, alBuffer, value.id);
        checkError("SoundSource.buffer");
    }

    @property void gain(float value)
    {
        alSourcef(id, alGain, value);
    }

    @property void pitch(float value)
    {
        alSourcef(id, alPitch, value);
    }

    @property void looping(bool value)
    {
        alSourcei(id, alLooping, value ? 1 : 0);
    }

    void position(in Vector3f value)
    {
        const float[3] v = [value.x, value.y, value.z];
        alSourcefv(id, alPosition, v.ptr);
    }

    void velocity(in Vector3f value)
    {
        const float[3] v = [value.x, value.y, value.z];
        alSourcefv(id, alVelocity, v.ptr);
    }

    /// Routes the direct path through an EFX lowpass filter; 0 bypasses it.
    void directFilter(uint value)
    {
        alSourcei(id, alDirectFilter, cast(int) value);
        checkError("SoundSource.directFilter");
    }

    /// Sends this source to both reverb slots for a smooth room crossfade.
    void sendTo(uint[2] slots)
    {
        alSource3i(id, alAuxiliarySendFilter, cast(int) slots[0], 0, 0);
        alSource3i(id, alAuxiliarySendFilter, cast(int) slots[1], 1, 0);
        checkError("SoundSource.sendTo");
    }

    void play()
    {
        alSourceStop(id);
        alSourcePlay(id);
        checkError("SoundSource.play");
    }

    void stop()
    {
        alSourceStop(id);
    }

    bool playing() const
    {
        int value;
        alGetSourcei(id, alSourceState, &value);
        return value == alPlaying;
    }
}
