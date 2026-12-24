module pukan.gltf.factory;

import pukan.gltf;
import pukan.gltf.loader: GltfAsset, GltfLoadOptions, createGltfInstance, loadGltfAsset;
import pukan.graphics.g3d.pbr.factory: PbrFactory;
import pukan.graphics.g3d.pbr.pipelines: PbrPipelines, PbrProfile, pipelineWarmupPerScene;
import pukan.vulkan.bindings;
import pukan.vulkan.requirements: FormatRequirement, ImageFormatRequirement, Requirement;
import std.conv: to;
import std.format: format;
import std.meta: AliasSeq;

/// Caches parsed glTF assets and creates instances from them. An instance is
/// owned by the caller; the factory owns only the shared asset.
class GltfFactory
{
    import pukan.gltf.skin_matrices: SkinMatrices;

    private alias requirements = AliasSeq!(
        SkinMatrices.requirements,
        Requirement!(VkPhysicalDeviceFeatures.fragmentStoresAndAtomics),
        Requirement!(VkPhysicalDeviceExtendedDynamicStateFeaturesEXT.extendedDynamicState),
        Requirement!(VkQueueFamilyProperties.queueFlags, VK_QUEUE_GRAPHICS_BIT),
        ImageFormatRequirement!(VK_FORMAT_R8G8B8A8_SRGB, VK_IMAGE_TYPE_2D, VK_IMAGE_TILING_OPTIMAL,
            VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_SAMPLED_BIT),
        FormatRequirement!(VK_FORMAT_R8G8B8A8_SRGB,
            VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT | VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT
            | VK_FORMAT_FEATURE_BLIT_SRC_BIT | VK_FORMAT_FEATURE_BLIT_DST_BIT),
        ImageFormatRequirement!(VK_FORMAT_R8G8B8A8_UNORM, VK_IMAGE_TYPE_2D, VK_IMAGE_TILING_OPTIMAL,
            VK_IMAGE_USAGE_TRANSFER_SRC_BIT | VK_IMAGE_USAGE_TRANSFER_DST_BIT | VK_IMAGE_USAGE_SAMPLED_BIT),
        FormatRequirement!(VK_FORMAT_R8G8B8A8_UNORM,
            VK_FORMAT_FEATURE_SAMPLED_IMAGE_BIT | VK_FORMAT_FEATURE_SAMPLED_IMAGE_FILTER_LINEAR_BIT
            | VK_FORMAT_FEATURE_BLIT_SRC_BIT | VK_FORMAT_FEATURE_BLIT_DST_BIT),
    );

    private PbrFactory pbr;
    private PbrPipelines pipelines;
    private immutable bool computeJointsOnGPU;
    private GltfAsset[string] assetCache;
    GltfLoadOptions loadOptions;
    /// Whether loading also queues the shadow variants
    bool preloadShadows = true;
    /// Profile this factory draws with
    enum pbrProfile = PbrProfile.gltf;

    this(PbrFactory pbr, PbrPipelines pipelines, bool computeJointsOnGPU = true)
    {
        this.pbr = pbr;
        this.pipelines = pipelines;
        this.computeJointsOnGPU = computeJointsOnGPU;
    }

    /// Creates an instance the caller owns. It has its own allocator and joint
    /// buffers, so destroy it before the device; the factory caches only the asset.
    auto create(string filename)
    {
        assert(pbr.device);

        const filterKey = loadOptions.meshFilter is null
            ? "all"
            : format("%s:%s", cast(size_t) loadOptions.meshFilter.funcptr,
                     cast(size_t) loadOptions.meshFilter.ptr);
        const key = filename ~ "|" ~ loadOptions.extensions.to!string ~
            "|" ~ loadOptions.modeOverride.to!string ~ "|" ~ filterKey;

        GltfAsset asset;

        if(auto cached = key in assetCache)
            asset = *cached;
        else
        {
            try
                asset = loadGltfAsset(filename, pbr.device, loadOptions);
            catch(Exception e)
            {
                e.msg = filename ~ ": " ~ e.msg;
                throw e;
            }

            assetCache[key] = asset;
        }

        auto allocator = pbr.createAllocator();

        auto instance = createGltfInstance(
            asset,
            allocator,
            pbr.resources.materials,
            pbr.device,
            pipelines,
            pbr.resources.fakeTexture,
            pbr.resources.fallbackVertex.buf,
            computeJointsOnGPU,
            loadOptions,
        );

        static if(pipelineWarmupPerScene)
            instance.warmPipelines(preloadShadows);

        return instance;
    }

    /// Number of parsed glTF files currently shared by instances
    size_t cachedAssetCount() const => assetCache.length;

    /// Releases cached file content before the device is destroyed. Live
    /// instances still reference it, so destroy them first.
    void destroyAssets()
    {
        foreach(ref asset; assetCache)
            destroy(asset);

        assetCache = null;
    }

    ~this()
    {
        destroyAssets();
    }
}
