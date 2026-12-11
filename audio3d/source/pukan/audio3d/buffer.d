module pukan.audio3d.buffer;

import audioformats: AudioStream;
import pukan.audio3d.binding;
import pukan.audio3d.context: checkError;
import std.algorithm: clamp;
import std.exception: enforce;
import std.math: sin;
import std.path: buildPath;
import std.stdio: File;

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
        stream.openFromFile(path);
        enforce(!stream.isError, "cannot decode " ~ path);

        const channels = stream.getNumChannels();
        enforce(channels >= 1 && channels <= 2, "unsupported channel count in " ~ path);
        const rate = cast(int) stream.getSamplerate();
        enforce(rate > 0, "invalid sample rate in " ~ path);

        short[] pcm;
        float[4096] scratch;
        while(true)
        {
            const frames = stream.readSamplesFloat(scratch.ptr, cast(int)(scratch.length / channels));
            if(frames <= 0)
                break;

            foreach(frame; 0 .. frames)
            {
                float sample;
                foreach(channel; 0 .. channels)
                    sample += scratch[frame * channels + channel];
                sample /= channels;
                pcm ~= cast(short)(clamp(sample, -1.0f, 1.0f) * 32767.0f);
            }
        }

        enforce(pcm.length > 0, "empty audio file " ~ path);
        return upload(pcm, rate);
    }

    /// A short filtered-noise step, used when sample files are unavailable.
    static SoundBuffer proceduralStep(float seed = 0.0f)
    {
        enum rate = 22050;
        short[] pcm;
        pcm.length = cast(size_t)(rate * 0.14f);

        float low;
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

    private static SoundBuffer upload(const(short)[] pcm, int rate)
    {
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
