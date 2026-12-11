module pukan.audio3d.context;

import dlib.math: Vector3f;
import pukan.audio3d.binding;
import pukan.audio3d.exceptions: AudioException, OpenAlException;
import std.exception: enforce;
import std.string: fromStringz, toStringz;

/// OpenAL device and listener. Audio calls need a live context; the destructor
/// releases it when the owner goes away.
final class AudioContext
{
    private void* device;
    private void* context;

    /// EFX is optional: without it sources still play, but without reverb.
    immutable bool efx;
    immutable int maxAuxiliarySends;
    string deviceName;

    /// Names OpenAL reports, for choosing a non-default sink.
    static string[] availableDevices()
    {
        const list = alcGetString(null, alcAllDevicesSpecifier);
        if(list is null)
            return null;

        string[] result;
        const(char)* cursor = list;
        while(*cursor != '\0')
        {
            const name = cursor.fromStringz.idup;
            result ~= name;
            cursor += name.length + 1;
        }
        return result;
    }

    this(string name = null)
    {
        device = alcOpenDevice(name is null || name.length == 0 ? null : name.toStringz);
        enforce!AudioException(device !is null, "cannot open an OpenAL device");
        deviceName = alcGetString(device, alcDefaultDeviceSpecifier).fromStringz.idup;

        context = alcCreateContext(device, null);
        enforce!AudioException(context !is null, "cannot create an OpenAL context");
        enforce!AudioException(alcMakeContextCurrent(context) != 0, "cannot make the OpenAL context current");

        efx = alcIsExtensionPresent(device, "ALC_EXT_EFX\0".ptr) != 0;

        int sends;
        if(efx)
        {
            alcGetIntegerv(device, alcMaxAuxiliarySends, 1, &sends);
            maxAuxiliarySends = sends;
        }
        else
            maxAuxiliarySends = 0;

        alDistanceModel(alInverseDistanceClamped);
        alDopplerFactor(1.0f);
        checkError("AudioContext.this");
    }

    ~this()
    {
        if(context !is null)
        {
            alcMakeContextCurrent(null);
            alcDestroyContext(context);
            context = null;
        }
        if(device !is null)
        {
            alcCloseDevice(device);
            device = null;
        }
    }

    void makeCurrent()
    {
        enforce!AudioException(alcMakeContextCurrent(context) != 0, "cannot make the OpenAL context current");
    }

    /// Orientation follows the OpenAL convention: forward and up in world space.
    void updateListener(
        in Vector3f position,
        in Vector3f forward,
        in Vector3f up,
        in Vector3f velocity = Vector3f(0, 0, 0),
    )
    {
        const float[6] orientation = [
            forward.x, forward.y, forward.z,
            up.x, up.y, up.z,
        ];
        const float[3] p = [position.x, position.y, position.z];
        const float[3] v = [velocity.x, velocity.y, velocity.z];

        alListenerfv(alOrientation, orientation.ptr);
        alListenerfv(alPosition, p.ptr);
        alListenerfv(alVelocity, v.ptr);
        checkError("AudioContext.updateListener");
    }
}

/// Throws on an OpenAL error; `where` names the call site in the message.
void checkError(string where)
{
    const error = alGetError();
    if(error != alNoError)
        throw new OpenAlException(error, where ~ ": " ~ errorText(error));
}

private string errorText(int error)
{
    switch(error)
    {
        case 0xA001: return "invalid name";
        case 0xA002: return "invalid enum";
        case 0xA003: return "invalid value";
        case 0xA004: return "invalid operation";
        case 0xA005: return "out of memory";
        default: return "unknown";
    }
}
