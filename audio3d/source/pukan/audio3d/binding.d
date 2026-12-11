/// Minimal OpenAL 1.1 + EFX binding. Kept private so the public API stays D-ish.
module pukan.audio3d.binding;

extern(C) nothrow @nogc
{
    void* alcOpenDevice(const(char)* name);
    const(char)* alcGetString(void* device, int param);
    char alcCloseDevice(void* device);
    void* alcCreateContext(void* device, const(int)* attrs);
    char alcMakeContextCurrent(void* context);
    void alcDestroyContext(void* context);
    char alcIsExtensionPresent(void* device, const(char)* name);
    void alcGetIntegerv(void* device, int param, int size, int* values);
    int alcGetError(void* device);

    void alGenBuffers(int n, uint* buffers);
    void alDeleteBuffers(int n, const(uint)* buffers);
    void alBufferData(uint buffer, int format, const(void)* data, int size, int frequency);
    void alGenSources(int n, uint* sources);
    void alDeleteSources(int n, const(uint)* sources);
    void alSourcef(uint source, int param, float value);
    void alSourcei(uint source, int param, int value);
    void alSource3i(uint source, int param, int a, int b, int c);
    void alSourcefv(uint source, int param, const(float)* values);
    void alGetSourcei(uint source, int param, int* value);
    void alSourcePlay(uint source);
    void alSourceStop(uint source);
    void alListenerf(int param, float value);
    void alListenerfv(int param, const(float)* values);
    void alDopplerFactor(float value);
    void alDistanceModel(int model);
    int alGetError();

    void alGenFilters(int n, uint* filters);
    void alDeleteFilters(int n, const(uint)* filters);
    void alFilteri(uint filter, int param, int value);
    void alFilterf(uint filter, int param, float value);
    void alGenEffects(int n, uint* effects);
    void alDeleteEffects(int n, const(uint)* effects);
    void alEffecti(uint effect, int param, int value);
    void alEffectf(uint effect, int param, float value);
    void alGenAuxiliaryEffectSlots(int n, uint* slots);
    void alDeleteAuxiliaryEffectSlots(int n, const(uint)* slots);
    void alAuxiliaryEffectSloti(uint slot, int param, int value);
    void alAuxiliaryEffectSlotf(uint slot, int param, float value);
}

enum : int
{
    alNoError = 0,
    alcDefaultDeviceSpecifier = 0x1004,
    alcDeviceSpecifier = 0x1005,
    alcDefaultAllDevicesSpecifier = 0x1012,
    alcAllDevicesSpecifier = 0x1013,
    alFormatMono16 = 0x1101,
    alFormatStereo16 = 0x1103,
    alPitch = 0x1003,
    alPosition = 0x1004,
    alVelocity = 0x1006,
    alLooping = 0x1007,
    alBuffer = 0x1009,
    alGain = 0x100A,
    alOrientation = 0x100F,
    alSourceState = 0x1010,
    alPlaying = 0x1012,
    alInverseDistanceClamped = 0xD002,
    alcMaxAuxiliarySends = 0x20003,
    alDirectFilter = 0x20005,
    alAuxiliarySendFilter = 0x20006,
    alFilterType = 0x8001,
    alFilterLowpass = 0x0001,
    alLowpassGain = 0x0001,
    alLowpassGainHf = 0x0002,
    alEffectType = 0x8001,
    alEffectEaxReverb = 0x8000,
    alEffectSlotEffect = 0x0001,
    alEffectSlotGain = 0x0002,
    alEffectSlotSendAuto = 0x0003,
    alEaxReverbDensity = 0x0001,
    alEaxReverbDiffusion = 0x0002,
    alEaxReverbGain = 0x0003,
    alEaxReverbGainHf = 0x0004,
    alEaxReverbGainLf = 0x0005,
    alEaxReverbDecayTime = 0x0006,
    alEaxReverbDecayHfRatio = 0x0007,
    alEaxReverbDecayLfRatio = 0x0008,
    alEaxReverbReflectionsGain = 0x0009,
    alEaxReverbReflectionsDelay = 0x000A,
    alEaxReverbLateReverbGain = 0x000C,
    alEaxReverbLateReverbDelay = 0x000D,
    alEaxReverbAirAbsorptionGainHf = 0x0013,
    alEaxReverbRoomRolloffFactor = 0x0016,
    alEaxReverbDecayHfLimit = 0x0017,
}
