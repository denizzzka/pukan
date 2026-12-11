module pukan.audio3d.buffer;

import audioformats: AudioStream;
import pukan.audio3d.binding;
import pukan.audio3d.context: checkError;
import pukan.audio3d.exceptions: AudioDecodeException, AudioException;
import std.algorithm: clamp;
import std.exception: enforce;
import std.math: exp, sin;

/// Decoded mono PCM uploaded to OpenAL. Positional sources need mono buffers.
final class SoundBuffer
{
    immutable uint id;
    immutable int frequency;
    immutable float duration;

    private this(uint id, int frequency, size_t samples)
    {
        this.id = id;
        this.frequency = frequency;
        duration = cast(float) samples / frequency;
    }

    static SoundBuffer fromFile(string path)
    {
        AudioStream stream;
        try
            stream.openFromFile(path);
        catch(Exception error)
            throw new AudioDecodeException("cannot open " ~ path ~ ": " ~ error.msg,
                __FILE__, __LINE__, error);

        enforce!AudioDecodeException(!stream.isError, "cannot decode " ~ path);

        const channels = stream.getNumChannels();
        enforce!AudioDecodeException(channels >= 1 && channels <= 2,
            "unsupported channel count in " ~ path);
        const rate = cast(int) stream.getSamplerate();
        enforce!AudioDecodeException(rate > 0, "invalid sample rate in " ~ path);

        short[] pcm;
        float[4096] scratch;
        while(true)
        {
            const frames = stream.readSamplesFloat(scratch.ptr, cast(int)(scratch.length / channels));
            if(frames <= 0)
                break;

            foreach(frame; 0 .. frames)
            {
                float sample = 0.0f;
                foreach(channel; 0 .. channels)
                    sample += scratch[frame * channels + channel];
                sample /= channels;
                pcm ~= cast(short)(clamp(sample, -1.0f, 1.0f) * 32767.0f);
            }
        }

        enforce!AudioException(pcm.length > 0, "empty audio file " ~ path);
        return upload(pcm, rate);
    }

    /// A short filtered-noise step, used when sample files are unavailable.
    static SoundBuffer proceduralStep(float seed = 0.0f)
    {
        enum rate = 22050;
        short[] pcm;
        pcm.length = cast(size_t)(rate * 0.14f);

        float low = 0.0f;
        foreach(i; 0 .. pcm.length)
        {
            const t = cast(float) i / rate;
            const noise = (sin((i + 1) * 12.9898f + seed * 78.233f) * 43758.5453f) % 1.0f;
            low = low * 0.86f + noise * 0.14f;
            const envelope = (1.0f - t / (cast(float) pcm.length / rate)) ^^ 3;
            pcm[i] = cast(short)(clamp(low * envelope * 1.6f, -1.0f, 1.0f) * 32767.0f);
        }

        return upload(pcm, rate);
    }

    /// A low-frequency blast with a long tail, used for the delayed-event demo.
    static SoundBuffer proceduralExplosion(float seed = 0.0f)
    {
        enum rate = 22050;
        short[] pcm;
        pcm.length = cast(size_t)(rate * 1.5f);

        float low = 0.0f;
        float mid = 0.0f;
        foreach(i; 0 .. pcm.length)
        {
            const t = cast(float) i / rate;
            const noise = (sin((i + 1) * 12.9898f + seed * 78.233f) * 43758.5453f) % 1.0f;
            low = low * 0.97f + noise * 0.03f;
            mid = mid * 0.85f + noise * 0.15f;
            const envelope = exp(-t * 3.0f);
            pcm[i] = cast(short)(clamp((low * 2.6f + mid * 0.8f) * envelope, -1.0f, 1.0f) * 32767.0f);
        }

        return upload(pcm, rate);
    }

    private static SoundBuffer upload(const(short)[] pcm, int rate)
    {
        debug
        {
            bool audible;
            foreach(sample; pcm)
                if(sample != 0)
                {
                    audible = true;
                    break;
                }
            enforce!AudioException(audible, "audio buffer contains only silence");
        }

        uint id;
        alGenBuffers(1, &id);
        checkError("SoundBuffer.upload");
        alBufferData(id, alFormatMono16, pcm.ptr, cast(int)(pcm.length * short.sizeof), rate);
        checkError("SoundBuffer.upload");
        return new SoundBuffer(id, rate, pcm.length);
    }

    ~this()
    {
        if(id != 0)
            alDeleteBuffers(1, &id);
    }
}

unittest
{
    bool caught;
    try
        cast(void) SoundBuffer.fromFile("/no/such/sound.ogg");
    catch(AudioDecodeException)
        caught = true;
    assert(caught);
}
