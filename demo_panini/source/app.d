/// Renders a longitude/latitude test pattern through the Panini projection and
/// saves one PNG. The grid makes the projection parameters readable: meridians
/// stay straight, parallels curve, and the horizontal extent is the field of
/// view. No window or scene is needed.
import pukan;
import pukan.graphics.common.frame_bindings: frameSetBindings;
import pukan.graphics.common.screenshot: Screenshot;
import pukan.graphics.g3d.panini: PaniniPost, PaniniSettings;
import pukan.graphics.g3d.panini_pattern: PaniniPattern;
import pukan.vulkan.bindings;
import pukan.vulkan.image: transitionImageLayout;
import pukan.vulkan.helpers: vkCheck;
import pukan.vulkan.logical_device: LogicalDevice;
import pukan.vulkan.pipelines: PipelineFactory;
import pukan.vulkan.requirements: Requirement;
import std.getopt: getopt;
import std.meta: AliasSeq;
import std.stdio: writeln;

debug alias DebugEntities = AliasSeq!();
else alias DebugEntities = AliasSeq!();

alias graphicsQueue = Requirement!(VkQueueFamilyProperties.queueFlags,
    VK_QUEUE_GRAPHICS_BIT);
alias appRequirements = AliasSeq!(graphicsQueue);

void main(string[] args)
{
    version(linux)
    {
        import etc.linux.memoryerror;
        registerMemoryAssertHandler();
    }

    uint width = 800;
    uint height = 600;
    uint face = 256;
    float distance = 0.4f;
    float squeeze = -0.05f;
    float hfov = 220.0f;
    bool stereo;
    bool crossEyed;
    string output = "panini-pattern.png";

    getopt(args,
        "width", &width,
        "height", &height,
        "face", &face,
        "d", &distance,
        "s", &squeeze,
        "hfov", &hfov,
        "stereo", "two side-by-side Panini views", &stereo,
        "cross-eyed", "swap the two stereo halves", &crossEyed,
        "out", &output,
    );

    const format = VK_FORMAT_R8G8B8A8_SRGB;
    const extent = VkExtent2D(width, height);

    const(char*)[] extensions;
    auto vk = Instance.createWith!DebugEntities("panini pattern demo", 1,
        extensions);
    scope(exit) destroy(vk);

    auto selected = vk.findSuitablePhysicalDevice!appRequirements();
    auto device = selected.createLogicalDevice();
    scope(exit) destroy(device);

    auto pipelines = new PipelineFactory(device, frameSetBindings, null, false);
    scope(exit) destroy(pipelines);

    VkImageCreateInfo targetInfo = {
        sType: VK_STRUCTURE_TYPE_IMAGE_CREATE_INFO,
        imageType: VK_IMAGE_TYPE_2D,
        format: format,
        tiling: VK_IMAGE_TILING_OPTIMAL,
        extent: VkExtent3D(width, height, 1),
        mipLevels: 1,
        arrayLayers: 1,
        initialLayout: VK_IMAGE_LAYOUT_UNDEFINED,
        usage: VK_IMAGE_USAGE_COLOR_ATTACHMENT_BIT
            | VK_IMAGE_USAGE_TRANSFER_SRC_BIT,
        sharingMode: VK_SHARING_MODE_EXCLUSIVE,
        samples: VK_SAMPLE_COUNT_1_BIT,
    };
    auto targetImage = device.create!ImageMemory(targetInfo,
        VK_MEMORY_PROPERTY_DEVICE_LOCAL_BIT);
    scope(exit) destroy(targetImage);

    VkImageViewCreateInfo viewInfo = {
        sType: VK_STRUCTURE_TYPE_IMAGE_VIEW_CREATE_INFO,
        image: targetImage.image,
        viewType: VK_IMAGE_VIEW_TYPE_2D,
        format: format,
        subresourceRange: VkImageSubresourceRange(
            aspectMask: VK_IMAGE_ASPECT_COLOR_BIT,
            baseMipLevel: 0,
            levelCount: 1,
            baseArrayLayer: 0,
            layerCount: 1,
        ),
    };
    auto targetView = VkObj!VkImageView(device.releaseQueue, viewInfo);
    scope(exit) destroy(targetView);

    auto pattern = new PaniniPattern(device, pipelines, format,
        VkExtent2D(face, face));
    scope(exit) destroy(pattern);

    auto post = new PaniniPost(device, pipelines, format);
    scope(exit) destroy(post);

    auto shot = new Screenshot(device, width, height, format);
    scope(exit) destroy(shot);

    auto pool = device.createCommandPool();
    scope(exit) destroy(pool);
    auto buffers = pool.allocateBuffers(1);
    scope(exit) pool.freeBuffers(buffers);

    pool.recordOneTimeAndSubmit(buffers[0], (VkCommandBuffer cb) {
        pattern.record(cb);

        transitionImageLayout(cb, targetImage.image,
            VK_IMAGE_LAYOUT_UNDEFINED,
            VK_IMAGE_LAYOUT_COLOR_ATTACHMENT_OPTIMAL,
            VK_PIPELINE_STAGE_TOP_OF_PIPE_BIT, 0,
            VK_PIPELINE_STAGE_COLOR_ATTACHMENT_OUTPUT_BIT,
            VK_ACCESS_COLOR_ATTACHMENT_WRITE_BIT);

        PaniniSettings settings;
        settings.distance = distance;
        settings.squeeze = squeeze;
        settings.hfov = hfov;
        const uint eyes = stereo ? 2u : 1u;
        const uint halfWidth = width / (stereo ? 2u : 1u);
        if(stereo)
            settings.aspect = cast(float) halfWidth / height;

        foreach(eye; 0 .. eyes)
        {
            post.setFaces(pattern.view, 0, eye);

            const uint x = stereo && (crossEyed ? eye == 0 : eye == 1)
                ? halfWidth : 0;
            const uint viewWidth = stereo
                ? (x == 0 ? halfWidth : width - halfWidth)
                : width;
            VkViewport viewport = {
                x: cast(float) x, y: 0.0f,
                width: cast(float) viewWidth,
                height: cast(float) height,
                minDepth: 0.0f, maxDepth: 1.0f,
            };
            VkRect2D scissor = {
                offset: VkOffset2D(cast(int) x, 0),
                extent: VkExtent2D(viewWidth, height),
            };
            post.record(cb, targetView.vk, extent, settings, viewport, scissor, eye);
        }

        shot.record(cb, targetImage.image);
    });

    shot.save(output);
    writeln("saved ", output);
}
