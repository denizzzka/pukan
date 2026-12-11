import pukan;
import pukan.audio3d;
import pukan.physics: CollisionWorld, Collider, CollisionShape;
import pukan.graphics.g3d.primitives_tree.cylinder: CylinderRenderer;
import pukan.graphics.g3d.primitives_tree.sphere: SphereRenderer;
import pukan.graphics.g3d.primitives_tree.mesh: LitMesh, LitVertex;
import pukan.vulkan.bindings;
import pukan.vulkan.renderpass: DrawPhase;
import pukan.vulkan.requirements: DeviceCheck, DeviceContext, DeviceFilter, Requirements, extensionNames, OptionalRequirementsFor, RequirementsFor;
import pukan.vulkan.textures: Texture;
import core.time: MonoTime;
import dlib.math: degtorad, Matrix4x4f, scaleMatrix, Vector2f, Vector3f, Vector4f, translationMatrix;
import glfw3.api;
import std.exception: enforce;
import std.getopt: defaultGetoptPrinter, getopt;
import std.meta: AliasSeq;
import std.path: buildPath, dirName;
import std.string: toStringz;
import std.stdio;

enum width = 1280;
enum height = 720;
enum cameraNear = 0.1f;
enum cameraFar = 200.0f;

alias appRequirements = Requirements!(SwapChain, GltfFactory, FrameBuilder, SphereRenderer, CylinderRenderer, CullFrame);

debug alias DebugEntities = AliasSeq!(LayerSettings);
else alias DebugEntities = AliasSeq!();

alias appEntities = AliasSeq!(DebugEntities, WindowSurface);

const(char)*[] glfwExtraExtensions(Modules...)()
{
    import std.algorithm: canFind;
    import std.conv: to;

    uint count;
    const char** required = glfwGetRequiredInstanceExtensions(&count);
    if(required is null)
        return null;

    enum declared = extensionNames!(
        RequirementsFor!(Instance, Modules),
        OptionalRequirementsFor!(Instance, Modules),
    );

    const(char)*[] ret;
    foreach(name; required[0 .. count])
        if(!declared.canFind(name.to!string))
            ret ~= name;

    return ret;
}

Scene scene;
FlyCamera camera;
CameraControls controls;

AudioContext audioContext;
ReverbBus reverbBus;
FootstepPlayer footsteps;
DelayedEventQueue events;
SoundSource doorSource;
SoundBuffer doorBuffer;
SoundBuffer[] explosionBuffers;
SurfaceTags surfaceTags;
CollisionWorld acousticWorld;
AcousticProbe acousticProbe;

bool debugAcoustics;
bool announceReverb;
bool announceProbe;
bool announceExplosion;
bool announcePropagation;
bool announcePosition;
bool propagationOn = true;
bool reverbOn = true;
int eventVoices = 12;
float pitchBase = 0.96f;
float pitchJitter = 0.15f;
float positionJitter = 0.25f;
int explosionVariants = 4;
float explosionGain = 2.5f;
string assetsDir;
string audioDevice;

MeshInstance[] instances;
LitMesh[] meshes;

string defaultAssetsDir()
{
    import std.file: thisExePath;
    return buildPath(dirName(thisExePath), "..", "audio3d", "assets");
}

void main(string[] args)
{
    assetsDir = defaultAssetsDir();

    version(linux)
    version(DigitalMars)
    {
        import etc.linux.memoryerror;
        registerMemoryAssertHandler();
    }

    uint frames;
    bool offscreen;
    string screenshotPath;
    double maxFps = 60;
    bool noReverb;

    auto getoptResult = getopt(
        args,
        "frames", "exit after N frames (0 = run forever)", &frames,
        "offscreen", "render without a window, for screenshots", &offscreen,
        "screenshot", "save the last frame to this PNG", &screenshotPath,
        "max-fps", "cap frames per second, 0 = only vsync", &maxFps,
        "no-reverb", "start with reverb disabled", &noReverb,
        "debug-acoustics", "print acoustic rooms and listener positions", &debugAcoustics,
        "assets", "directory with the sound samples", &assetsDir,
        "audio-device", "OpenAL device name; omit for the default sink", &audioDevice,
        "event-voices", "concurrent explosion voices (default: 12)", &eventVoices,
        "pitch-base", "base pitch of an explosion voice (default: 0.96)", &pitchBase,
        "pitch-jitter", "random pitch spread (default: 0.08)", &pitchJitter,
        "position-jitter", "random position spread in metres (default: 0.12)", &positionJitter,
        "explosion-gain", "event gain of the explosion (default: 2.5)", &explosionGain,
        "explosion-variants", "different explosion buffers to avoid phase cancellation (default: 4)", &explosionVariants,
    );

    if(getoptResult.helpWanted)
    {
        defaultGetoptPrinter("pukan3D audio walk", getoptResult.options);
        return;
    }

    if(offscreen && frames == 0)
        frames = 1;

    enforce(glfwInit());
    scope(exit) glfwTerminate();
    enforce(glfwVulkanSupported());

    glfwWindowHint(GLFW_CLIENT_API, GLFW_NO_API);

    GLFWwindow* window;
    if(!offscreen)
    {
        window = glfwCreateWindow(width, height, "pukan3D audio walk".toStringz, null, null);
        enforce(window, "Cannot create a window");
        glfwSetKeyCallback(window, &onKey);
        glfwSetScrollCallback(window, &onScroll);
    }

    const(char)*[] instanceExtensions = offscreen ? null : glfwExtraExtensions!appEntities();
    auto vk = Instance.createWith!appEntities("pukan3D audio walk", 1, instanceExtensions);
    scope(exit) destroy(vk);

    VkSurfaceKHR surface;
    if(!offscreen)
    {
        static import glfw3.internal;
        glfwCreateWindowSurface(
            vk.instance.vk,
            window,
            cast(glfw3.internal.VkAllocationCallbacks*) vk.allocator,
            cast(ulong*) &surface,
        );
    }

    bool surfaceCheck(ref DeviceContext ctx, out string reason)
    {
        import std.conv: to;

        enum queueFlags = VK_QUEUE_GRAPHICS_BIT | VK_QUEUE_COMPUTE_BIT;

        foreach(i, family; ctx.queueFamilies)
        {
            if((family.queueFlags & queueFlags) != queueFlags)
                continue;

            if(surface == VkSurfaceKHR.init)
                return true;

            VkBool32 supported;
            vkGetPhysicalDeviceSurfaceSupportKHR(ctx.device, cast(uint) i, surface, &supported).vkCheck;

            if(supported != VK_TRUE)
            {
                reason = "queue family " ~ i.to!string ~ " does not support presentation";
                continue;
            }

            if(chooseSurfaceFormat(ctx.device, surface, reason).format != VK_FORMAT_UNDEFINED)
                return true;
        }

        return false;
    }

    DeviceFilter filter;
    filter.checks ~= DeviceCheck("surface", &surfaceCheck);

    auto selected = vk.findSuitablePhysicalDevice!appRequirements(filter);
    auto physDevice = selected.device();

    VkSurfaceFormatKHR surfaceFormat;
    if(!offscreen)
    {
        string reason;
        surfaceFormat = physDevice.chooseSurfaceFormat(surface, reason);
        enforce(surfaceFormat.format != VK_FORMAT_UNDEFINED, reason);
    }

    auto device = selected.createLogicalDevice!(Texture)();
    scope(exit)
    {
        import core.memory: GC;

        GC.collect();
        destroy(device);
    }

    void windowSizeChanged()
    {
        if(window is null)
            return;

        int w;
        int h;
        glfwGetFramebufferSize(window, &w, &h);

        while(w == 0 || h == 0)
        {
            glfwGetFramebufferSize(window, &w, &h);
            glfwWaitEvents();
        }
    }

    if(offscreen)
        scene = new Scene(device, VkExtent2D(width, height), VK_FORMAT_R8G8B8A8_SRGB,
            "audio walk", DepthFormat.float32Stencil);
    else
        scene = new Scene(
            device,
            surface,
            &windowSizeChanged,
            surfaceFormat,
            "audio walk",
            DepthFormat.float32Stencil,
            VK_PRESENT_MODE_FIFO_KHR,
        );
    scope(exit) destroy(scene);

    scene.frameRateLimit = maxFps;
    scene.sunShadow.enabled = true;
    scene.localShadow.enabled = false;
    scene.sunShadow.fit(Boxf(Vector3f(-14.0f, -2.0f, -14.0f), Vector3f(14.0f, 8.0f, 22.0f)));

    camera = FlyCamera.lookingAt(
        Vector3f(0.0f, 1.3f, -10.0f), Vector3f(0.0f, 1.3f, 0.0f), scene.up);
    camera.fov = 55.0f;
    camera.speed = 4.0f;

    scene.setSun(Vector3f(-0.7f, 0.35f, 0.62f), Vector3f(1.0f, 0.94f, 0.82f), 6.0f);
    scene.iblIntensity = 0.4f;
    scene.background.setSky(
        Vector3f(0.02f, 0.03f, 0.06f),
        Vector3f(0.10f, 0.14f, 0.20f),
        Vector3f(0.04f, 0.05f, 0.06f),
        Vector3f(0.01f, 0.01f, 0.02f),
        1.0f,
    );
    scene.ambientLight = Vector4f(0.75f, 0.78f, 0.85f, 0.35f);

    void roomLight(Vector3f position, Vector3f color)
    {
        scene.addSpotLight(
            position,
            Vector3f(0.0f, -1.0f, 0.0f),
            color * 12.0f,
            12.0f,
            30f.degtorad,
            60f.degtorad,
        );
    }

    roomLight(Vector3f(0.0f, 2.8f, -8.0f), Vector3f(1.0f, 0.85f, 0.65f));
    roomLight(Vector3f(0.0f, 2.5f, 0.0f), Vector3f(0.65f, 0.80f, 1.0f));
    roomLight(Vector3f(0.0f, 2.6f, 8.0f), Vector3f(0.75f, 0.95f, 1.0f));
    roomLight(Vector3f(0.0f, 5.6f, 16.0f), Vector3f(1.0f, 0.90f, 0.75f));

    instances = buildAudioHouse(meshes);
    scope(exit) foreach(mesh; meshes) destroy(mesh);

    setupAudio(noReverb);
    scope(exit)
    {
        if(doorSource !is null) destroy(doorSource);
        if(events !is null) destroy(events);
        if(footsteps !is null) destroy(footsteps);
        if(reverbBus !is null) destroy(reverbBus);
        if(audioContext !is null) destroy(audioContext);
    }

    writeln("camera: WASD move, right mouse look, middle mouse pan, wheel zoom");
    writeln("audio: M toggles reverb, P toggles the acoustic log");
    writeln("events: X explosion in the hall, V toggles propagation delay and filters");
    writeln("position: L prints exact listener coordinates and the current room");
    if(debugAcoustics)
    {
        writeln("OpenAL device: ", audioContext.deviceName);
        writeln("OpenAL devices: ", AudioContext.availableDevices());
        printListener();
    }

    auto previous = MonoTime.currTime;
    float acousticElapsed = 0.0f;
    Preset lastPreset;
    bool lastPresetKnown;
    uint frameCount;
    const captureFrame = frames ? frames : 1;

    bool running = true;
    while(running && (frames == 0 || frameCount < frames))
    {
        if(!offscreen)
            glfwPollEvents();

        const now = offscreen ? previous : MonoTime.currTime;
        float dt = cast(float) (now - previous).total!"nsecs" / 1_000_000_000.0f;
        previous = now;
        if(dt > 0.1f)
            dt = 0.1f;

        if(!offscreen)
        {
            bool pressed(int key) nothrow @nogc => glfwGetKey(window, key) == GLFW_PRESS;

            CameraControlState state;
            state.forward = pressed(GLFW_KEY_W);
            state.back = pressed(GLFW_KEY_S);
            state.left = pressed(GLFW_KEY_A);
            state.right = pressed(GLFW_KEY_D);
            state.rollLeft = pressed(GLFW_KEY_Q);
            state.rollRight = pressed(GLFW_KEY_E);
            state.fast = pressed(GLFW_KEY_LEFT_SHIFT) || pressed(GLFW_KEY_RIGHT_SHIFT);
            state.slow = pressed(GLFW_KEY_LEFT_ALT) || pressed(GLFW_KEY_RIGHT_ALT);
            state.resetRoll = pressed(GLFW_KEY_R);
            state.toggleLookAxis = pressed(GLFW_KEY_H);

            int viewportWidth;
            int viewportHeight;
            glfwGetWindowSize(window, &viewportWidth, &viewportHeight);
            state.viewportWidth = cast(float) viewportWidth;
            state.viewportHeight = cast(float) viewportHeight;

            const looking = glfwGetMouseButton(window, GLFW_MOUSE_BUTTON_RIGHT) == GLFW_PRESS;
            const panning = glfwGetMouseButton(window, GLFW_MOUSE_BUTTON_MIDDLE) == GLFW_PRESS;

            double cursorX;
            double cursorY;
            glfwGetCursorPos(window, &cursorX, &cursorY);
            controls.cursorMoved(cursorX, cursorY, looking, panning);

            controls.update(camera, state, dt);
        }

        audioContext.updateListener(camera.position, camera.forward, camera.up);
        footsteps.update(camera.position, dt);

        if(announcePropagation)
        {
            events.propagationEnabled = propagationOn;
            announcePropagation = false;
            writeln("propagation: ", propagationOn ? "on" : "off");
        }
        if(announceExplosion)
        {
            announceExplosion = false;
            import std.random: uniform;
            auto variant = explosionBuffers[uniform(0, explosionBuffers.length)];
            events.post(
                SoundEvent(Vector3f(0, 1.5f, 16.0f), variant, explosionGain),
                camera.position,
            );
            writeln("event: d=", cast(int) events.lastDistance, " m, delay=",
                cast(int)(events.lastDelay * 1000.0), " ms, hf=",
                cast(float) events.lastGainHf, ", occluded=", events.lastOccluded);
            printListener();
        }
        events.update(camera.position);

        acousticElapsed += dt;
        if(acousticElapsed >= 0.1f)
        {
            const room = acousticProbe.probe(
                acousticWorld, camera.position, surfaceTags, acousticElapsed);
            reverbBus.apply(room, acousticElapsed);
            acousticElapsed = 0.0f;

            if(!lastPresetKnown || room.preset != lastPreset)
            {
                lastPreset = room.preset;
                lastPresetKnown = true;
                if(doorBuffer !is null)
                {
                    doorSource.buffer = doorBuffer;
                    doorSource.play();
                    if(debugAcoustics)
                    {
                        import core.time: MonoTime;
                        writeln("sound door t=",
                            (MonoTime.currTime - MonoTime.zero).total!"msecs");
                    }
                }
                if(debugAcoustics)
                {
                    writeln("acoustics: ", room);
                    printListener();
                }
            }
        }

        if(announceReverb)
        {
            writeln("reverb: ", reverbOn ? "on" : "off");
            announceReverb = false;
        }
        if(announceProbe)
        {
            writeln("acoustic log: ", debugAcoustics ? "on" : "off");
            announceProbe = false;
        }
        if(announcePosition)
        {
            printListener();
            announcePosition = false;
        }

        frameCount++;

        if(screenshotPath.length && frameCount == captureFrame)
            scene.captureFrame(screenshotPath);

        scene.drawNextFrame((ref FrameBuilder fb, ref Frame frame, RenderTarget target) {
            DefaultRenderPass.VariableData renderData;
            renderData.common.imageExtent = target.extent;
            renderData.common.frameBuffer = frame.frameBuffer;
            scene.renderPass.updateData(renderData);

            const aspect = target.extent.height
                ? cast(float) target.extent.width / target.extent.height : 1.0f;

            WorldTransformation wtb;
            wtb.model = Matrix4x4f.identity;
            wtb.view = camera.view;
            wtb.proj = vulkanPerspectiveMatrix(camera.fov, aspect, cameraNear, cameraFar);

            scene.updateFrameUniforms(frame, 0, wtb);

            scene.recordCommandBuffer(
                frame,
                (buf, view, layout, phase) {
                    foreach(instance; instances)
                        instance.mesh.drawingBufferFilling(
                            buf,
                            scene.litMeshFactory.graphicsPipelineCfg,
                            wtb.proj * wtb.view * wtb.model * instance.transform,
                            frame.frameSets[0].descriptorSet,
                        );
                },
                null,
                (buf, cascade) {
                    foreach(instance; instances)
                        if(instance.castShadow)
                            instance.mesh.drawingShadow(
                                buf,
                                scene.litMeshFactory.shadowGraphicsPipelineCfg,
                                scene.sunShadow.cascades.viewProj[cascade] * wtb.model * instance.transform,
                            );
                },
                null,
            );
        });

        if(!offscreen && glfwWindowShouldClose(window))
            running = false;
    }

    if(screenshotPath.length)
        writeln("screenshot saved to ", scene.lastScreenshotPath);
}

/// Rooms of the acoustic walk: concrete, metal corridor, bathroom and hall.
MeshInstance[] buildAudioHouse(out LitMesh[] houseMeshes)
{
    acousticWorld = new CollisionWorld;

    LitMesh makeMesh(Vector3f color, float roughness, float metallic)
    {
        auto box = createLitBoxVertices();
        auto mesh = scene.litMeshFactory.create(scene.frameBuilder, box[0], box[1]);
        auto material = houseMaterial(color, roughness);
        material.metallicRoughness.x = metallic;
        mesh.setMaterial(material);
        mesh.applyMaterial(scene.device);
        houseMeshes ~= mesh;
        return mesh;
    }

    auto concrete = makeMesh(Vector3f(0.38f, 0.38f, 0.36f), 0.9f, 0.0f);
    auto metal = makeMesh(Vector3f(0.30f, 0.34f, 0.38f), 0.35f, 0.8f);
    auto tile = makeMesh(Vector3f(0.48f, 0.62f, 0.66f), 0.25f, 0.0f);
    auto water = makeMesh(Vector3f(0.08f, 0.28f, 0.38f), 0.1f, 0.0f);
    auto stone = makeMesh(Vector3f(0.42f, 0.40f, 0.36f), 0.8f, 0.0f);

    auto pool = scene.device.createCommandPool();
    auto buffers = pool.allocateBuffers(1);
    foreach(mesh; houseMeshes)
        mesh.uploadToGPUImmediate(scene.device, pool, buffers[0]);
    pool.freeBuffers(buffers);
    destroy(pool);

    MeshInstance[] result;

    void add(LitMesh mesh, Vector3f center, Vector3f half, AcousticSurface surface, bool shadow = true)
    {
        Collider collider;
        collider.shape = CollisionShape.box(half * 2.0f);
        collider.transform = translationMatrix(center);
        const id = acousticWorld.add(collider);
        surfaceTags.set(id, surface);

        result ~= MeshInstance(
            mesh,
            translationMatrix(center) * (half / 0.2f).scaleMatrix,
            shadow,
        );
    }

    // Concrete room, z -12 .. -4
    add(concrete, Vector3f(0, -0.1f, -8), Vector3f(5, 0.1f, 4), AcousticSurface.concrete, false);
    add(concrete, Vector3f(0, 3.1f, -8), Vector3f(5, 0.1f, 4), AcousticSurface.concrete, false);
    add(concrete, Vector3f(0, 1.5f, -12.1f), Vector3f(5, 1.5f, 0.1f), AcousticSurface.concrete);
    add(concrete, Vector3f(-5.1f, 1.5f, -8), Vector3f(0.1f, 1.5f, 4), AcousticSurface.concrete);
    add(concrete, Vector3f(5.1f, 1.5f, -8), Vector3f(0.1f, 1.5f, 4), AcousticSurface.concrete);
    add(concrete, Vector3f(-3.25f, 1.5f, -4.1f), Vector3f(1.75f, 1.5f, 0.1f), AcousticSurface.concrete);
    add(concrete, Vector3f(3.25f, 1.5f, -4.1f), Vector3f(1.75f, 1.5f, 0.1f), AcousticSurface.concrete);
    add(concrete, Vector3f(0, 2.6f, -4.1f), Vector3f(1.5f, 0.4f, 0.1f), AcousticSurface.concrete);

    // Metal corridor, z -4 .. 4
    add(metal, Vector3f(0, -0.1f, 0), Vector3f(2, 0.1f, 4), AcousticSurface.metal, false);
    add(metal, Vector3f(0, 2.7f, 0), Vector3f(2, 0.1f, 4), AcousticSurface.metal, false);
    add(metal, Vector3f(-2.1f, 1.35f, 0), Vector3f(0.1f, 1.35f, 4), AcousticSurface.metal);
    add(metal, Vector3f(2.1f, 1.35f, 0), Vector3f(0.1f, 1.35f, 4), AcousticSurface.metal);

    // Tiled bathroom with a shallow water patch, z 4 .. 12
    add(tile, Vector3f(0, -0.1f, 8), Vector3f(5, 0.1f, 4), AcousticSurface.tile, false);
    add(water, Vector3f(0, 0.02f, 8), Vector3f(2, 0.02f, 2), AcousticSurface.water, false);
    add(tile, Vector3f(0, 2.9f, 8), Vector3f(5, 0.1f, 4), AcousticSurface.tile, false);
    add(tile, Vector3f(-5.1f, 1.5f, 8), Vector3f(0.1f, 1.5f, 4), AcousticSurface.tile);
    add(tile, Vector3f(5.1f, 1.5f, 8), Vector3f(0.1f, 1.5f, 4), AcousticSurface.tile);
    add(tile, Vector3f(-3.25f, 1.5f, 3.9f), Vector3f(1.75f, 1.5f, 0.1f), AcousticSurface.tile);
    add(tile, Vector3f(3.25f, 1.5f, 3.9f), Vector3f(1.75f, 1.5f, 0.1f), AcousticSurface.tile);
    add(tile, Vector3f(0, 2.5f, 3.9f), Vector3f(1.5f, 0.4f, 0.1f), AcousticSurface.tile);
    add(tile, Vector3f(-3.25f, 1.5f, 12.1f), Vector3f(1.75f, 1.5f, 0.1f), AcousticSurface.tile);
    add(tile, Vector3f(3.25f, 1.5f, 12.1f), Vector3f(1.75f, 1.5f, 0.1f), AcousticSurface.tile);
    add(tile, Vector3f(0, 2.5f, 12.1f), Vector3f(1.5f, 0.4f, 0.1f), AcousticSurface.tile);

    // Stone hall, z 12 .. 20
    add(stone, Vector3f(0, -0.1f, 16), Vector3f(8, 0.1f, 4), AcousticSurface.stone, false);
    add(stone, Vector3f(0, 6.1f, 16), Vector3f(8, 0.1f, 4), AcousticSurface.stone, false);
    add(stone, Vector3f(0, 3.0f, 20.1f), Vector3f(8, 3.0f, 0.1f), AcousticSurface.stone);
    add(stone, Vector3f(-8.1f, 3.0f, 16), Vector3f(0.1f, 3.0f, 4), AcousticSurface.stone);
    add(stone, Vector3f(8.1f, 3.0f, 16), Vector3f(0.1f, 3.0f, 4), AcousticSurface.stone);
    add(stone, Vector3f(-4.75f, 3.0f, 11.9f), Vector3f(3.25f, 3.0f, 0.1f), AcousticSurface.stone);
    add(stone, Vector3f(4.75f, 3.0f, 11.9f), Vector3f(3.25f, 3.0f, 0.1f), AcousticSurface.stone);
    add(stone, Vector3f(0, 4.5f, 11.9f), Vector3f(1.5f, 1.5f, 0.1f), AcousticSurface.stone);

    acousticWorld.build();
    return result;
}

Material houseMaterial(Vector3f color, float roughness)
{
    auto material = Material(color, MaterialMode.pbr);
    material.metallicRoughness.y = roughness;
    return material;
}

SoundBuffer loadSample(string name)
{
    import std.file: exists;

    const path = buildPath(assetsDir, name);
    if(!exists(path))
    {
        writeln("missing sample ", path, " - using a procedural step");
        return SoundBuffer.proceduralStep();
    }
    try
        return SoundBuffer.fromFile(path);
    catch(Exception error)
    {
        writeln("cannot decode ", path, ": ", error.msg, " - using a procedural step");
        return SoundBuffer.proceduralStep();
    }
}

SoundBuffer[] loadSteps(string[] names...)
{
    SoundBuffer[] result;
    foreach(name; names)
        result ~= loadSample(name);
    return result;
}

/// Prints the exact listener state, so a heard glitch can be located.
void printListener()
{
    const hit = acousticWorld.raycast(camera.position, Vector3f(0, -1, 0), 3.0f);
    const surface = hit.hit ? surfaceTags.get(hit.collider) : AcousticSurface.concrete;
    const forward = camera.forward;

    writefln(
        "listener: x=%.3f y=%.3f z=%.3f forward=(%.3f, %.3f, %.3f) preset=%s underfoot=%s",
        camera.position.x, camera.position.y, camera.position.z,
        forward.x, forward.y, forward.z,
        acousticProbe.currentPreset, surface,
    );
}

void setupAudio(bool noReverb)
{
    audioContext = new AudioContext(audioDevice);
    reverbBus = new ReverbBus(audioContext);
    reverbOn = !noReverb;
    reverbBus.enabled = reverbOn;
    if(!reverbBus.available)
        writeln("EFX is unavailable: playing dry sound without room reverb");

    footsteps = new FootstepPlayer(acousticWorld, surfaceTags, reverbBus);
    footsteps.debugLog = debugAcoustics;
    footsteps.sets[AcousticSurface.concrete] = loadSteps("footstep00.ogg", "footstep01.ogg", "footstep02.ogg");
    footsteps.sets[AcousticSurface.stone] = loadSteps("footstep03.ogg", "footstep04.ogg");
    footsteps.sets[AcousticSurface.metal] = loadSteps("footstep05.ogg", "footstep06.ogg");
    footsteps.sets[AcousticSurface.wood] = loadSteps("footstep07.ogg");
    footsteps.sets[AcousticSurface.soft] = loadSteps("footstep07.ogg");
    footsteps.sets[AcousticSurface.tile] = loadSteps("footstep08.ogg");
    footsteps.sets[AcousticSurface.water] = loadSteps("footstep09.ogg");
    footsteps.reset(camera.position);

    doorSource = new SoundSource;
    doorBuffer = loadSample("doorOpen_1.ogg");

    events = new DelayedEventQueue(acousticWorld, reverbBus, eventVoices);
    events.debugLog = debugAcoustics;
    events.pitchBase = pitchBase;
    events.pitchJitter = pitchJitter;
    events.positionJitter = positionJitter;
    events.maxGain = 8.0f;
    if(explosionVariants < 1)
        explosionVariants = 1;
    foreach(i; 0 .. explosionVariants)
        explosionBuffers ~= SoundBuffer.proceduralExplosion(cast(float) i);
}

/// One instance of a shared mesh
struct MeshInstance
{
    LitMesh mesh;
    Matrix4x4f transform;
    bool castShadow = true;
}

/// A cube spanning -0.2 to 0.2
auto createLitBoxVertices()
{
    import dlib.math: cross;
    import std.typecons: tuple;

    const positions = [
        Vector3f(-0.2f, -0.2f, -0.2f),
        Vector3f(-0.2f, -0.2f,  0.2f),
        Vector3f( 0.2f, -0.2f, -0.2f),
        Vector3f( 0.2f, -0.2f,  0.2f),
        Vector3f( 0.2f,  0.2f, -0.2f),
        Vector3f( 0.2f,  0.2f,  0.2f),
        Vector3f(-0.2f,  0.2f,  0.2f),
        Vector3f(-0.2f,  0.2f, -0.2f),
    ];

    const ushort[] triangleIndices = [
        2, 1, 0, 1, 2, 3,
        2, 4, 3, 3, 4, 5,
        3, 5, 6, 1, 3, 6,
        4, 7, 6, 4, 6, 5,
        0, 1, 6, 0, 6, 7,
        0, 7, 2, 2, 7, 4,
    ];

    LitVertex[] vertices;
    ushort[] indices;

    foreach(t; 0 .. triangleIndices.length / 3)
    {
        const a = positions[triangleIndices[t * 3 + 0]];
        const b = positions[triangleIndices[t * 3 + 1]];
        const c = positions[triangleIndices[t * 3 + 2]];
        const normal = cross(b - a, c - a).normalized;

        const base = cast(ushort) vertices.length;

        foreach(p; [a, b, c])
            vertices ~= LitVertex(p, normal, Vector3f(1, 1, 1), Vector2f(0, 0));

        indices ~= [base, cast(ushort) (base + 2), cast(ushort) (base + 1)];
    }

    return tuple(vertices, indices);
}

extern(C) void onScroll(GLFWwindow*, double, double yoffset) nothrow @nogc
{
    controls.scroll(cast(float) yoffset);
}

extern(C) void onKey(GLFWwindow* window, int key, int, int action, int) nothrow @nogc
{
    if(action != GLFW_PRESS)
        return;

    switch(key)
    {
        case GLFW_KEY_ESCAPE:
            glfwSetWindowShouldClose(window, GLFW_TRUE);
            break;

        case GLFW_KEY_M:
            reverbOn = !reverbOn;
            if(reverbBus !is null)
                reverbBus.enabled = reverbOn;
            announceReverb = true;
            break;

        case GLFW_KEY_P:
            debugAcoustics = !debugAcoustics;
            announceProbe = true;
            break;

        case GLFW_KEY_X:
            announceExplosion = true;
            break;

        case GLFW_KEY_V:
            propagationOn = !propagationOn;
            announcePropagation = true;
            break;

        case GLFW_KEY_L:
            announcePosition = true;
            break;

        default:
            break;
    }
}
