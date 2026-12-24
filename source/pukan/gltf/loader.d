module pukan.gltf.loader;

import dlib.math;
import pukan.exceptions: PukanException;
import pukan.gltf: GlTF, SkinnedGlTF, SkinnedGlTF_skinJointsGPU, Trans;
import pukan.gltf.animation;
import pukan.graphics.common.misc: linearFormat;
import pukan.graphics.g3d.material: MaterialBuffer;
import pukan.graphics.g3d.pbr.accessor;
import pukan.graphics.g3d.pbr.pipelines: PbrPipelines;
import pukan.vulkan.bindings;
import pukan.vulkan.commands: beginOneTimeCommandBuffer, endCommandBuffer;
import pukan.vulkan.image: ImageMemory, loadImageToMemory;
import pukan.vulkan.logical_device: LogicalDevice;
import pukan.vulkan.memory: MemoryBufferMappedToCPU, TransferBuffer;
import pukan.vulkan.pipelines: DescriptorAllocator;
import pukan.vulkan.textures: Texture, requiredAnisotropy;
import std.algorithm;
import std.array;
import std.conv: to;
import std.exception: enforce;

static import std.file;
static import std.path;
static import std.uri;
import vibe.data.json;

/// Options for loading glTF materials
struct GltfLoadOptions
{
    /// Parse the KHR_materials_* extensions
    bool extensions = true;
    /// Forces this mode on every material; negative keeps the authored one
    int modeOverride = -1;
    /// Optional hook called for each glTF mesh name during parsing. Returning
    /// false drops the mesh primitives and its node before any GPU buffer is
    /// allocated. Mesh indices are preserved so node references stay valid.
    bool delegate(string meshName) meshFilter = null;
}

/// Whether a mesh with this name passes the load options filter.
bool shouldLoadMesh(string meshName, GltfLoadOptions options)
{
    return options.meshFilter is null || options.meshFilter(meshName);
}

/// Time spent loading one file, in nanoseconds.
struct LoadStats
{
    ulong readNs;
    ulong parseNs;
    ulong decodeNs;
    ulong uploadNs;
}

private struct Header
{
    uint magic;
    uint ver;
    uint length;

    bool isBinaryFile() const
    {
        return magic == 0x46546C67 && ver == 2;
    }
}

private auto readGltfFile(string filename, out ulong readNs, out ulong parseNs)
{
    import core.time: MonoTime;

    auto readStart = MonoTime.currTime;
    const fileContent = std.file.read(filename);
    enforce(fileContent.length > 12);

    const header = cast(Header*) &fileContent[0];

    static struct Result
    {
        Json json;
        ubyte[] buffer;
    }

    Result ret;
    const(void)[] jsonText;

    if(!header.isBinaryFile)
        jsonText = fileContent;
    else
    {
        enforce(fileContent.length == header.length);

        size_t curr = Header.sizeof;
        const jsonHdr = cast(ChunkHeader*) &fileContent[curr];
        enforce(jsonHdr.isJson);

        curr += ChunkHeader.sizeof;
        jsonText = fileContent[curr .. curr + jsonHdr.chunkLength];

        curr += jsonHdr.chunkLength;
        const binHdr = cast(ChunkHeader*) &fileContent[curr];
        enforce(!binHdr.isJson);

        curr += ChunkHeader.sizeof;
        ret.buffer = cast(ubyte[]) fileContent[curr .. curr + binHdr.chunkLength];
    }

    readNs = cast(ulong) (MonoTime.currTime - readStart).total!"nsecs";

    auto parseStart = MonoTime.currTime;
    ret.json = (cast(string) jsonText).parseJsonString;
    parseNs = cast(ulong) (MonoTime.currTime - parseStart).total!"nsecs";

    return ret;
}

private struct ChunkHeader
{
    uint chunkLength;
    uint chunkType;

    bool isJson() const
    {
        switch(chunkType)
        {
            case 0x4E4F534A: return true; // Structured JSON content
            case 0x004E4942: return false; // Binary buffer
            default: enforce(false, "unknown chunk type");
        }

        assert(0);
    }
}

private enum GltfFilter: uint
{
    nearest = 9728,
    linear = 9729,
    nearestMipmapNearest = 9984,
    linearMipmapNearest = 9985,
    nearestMipmapLinear = 9986,
    linearMipmapLinear = 9987,
}

private enum GltfWrap: uint
{
    clampToEdge = 33071,
    mirroredRepeat = 33648,
    repeat = 10497,
}

/// Unspecified glTF sampler fields fall back to REPEAT and LINEAR
private VkSamplerCreateInfo gltfSampler(const Json sampler)
{
    VkSamplerCreateInfo info = {
        sType: VK_STRUCTURE_TYPE_SAMPLER_CREATE_INFO,
        magFilter: VK_FILTER_LINEAR,
        minFilter: VK_FILTER_LINEAR,
        mipmapMode: VK_SAMPLER_MIPMAP_MODE_LINEAR,
        addressModeU: VK_SAMPLER_ADDRESS_MODE_REPEAT,
        addressModeV: VK_SAMPLER_ADDRESS_MODE_REPEAT,
        addressModeW: VK_SAMPLER_ADDRESS_MODE_REPEAT,
        anisotropyEnable: VK_TRUE,
        maxAnisotropy: requiredAnisotropy,
        borderColor: VK_BORDER_COLOR_INT_OPAQUE_BLACK,
        unnormalizedCoordinates: VK_FALSE,
        compareEnable: VK_FALSE,
        compareOp: VK_COMPARE_OP_ALWAYS,
        minLod: 0,
        maxLod: VK_LOD_CLAMP_NONE,
    };

    if(sampler.type == Json.Type.undefined)
        return info;

    VkFilter filter(GltfFilter value)
    {
        return value == GltfFilter.nearest ? VK_FILTER_NEAREST : VK_FILTER_LINEAR;
    }

    if(auto value = "magFilter" in sampler)
        info.magFilter = filter(cast(GltfFilter) value.get!uint);

    if(auto value = "minFilter" in sampler)
    {
        const minFilter = cast(GltfFilter) value.get!uint;
        info.minFilter = filter(minFilter);
        info.mipmapMode = minFilter == GltfFilter.nearestMipmapNearest
            || minFilter == GltfFilter.linearMipmapNearest
            ? VK_SAMPLER_MIPMAP_MODE_NEAREST
            : VK_SAMPLER_MIPMAP_MODE_LINEAR;
    }

    if(auto value = "wrapS" in sampler)
        info.addressModeU = wrapMode(cast(GltfWrap) value.get!uint);

    if(auto value = "wrapT" in sampler)
        info.addressModeV = wrapMode(cast(GltfWrap) value.get!uint);

    info.addressModeW = info.addressModeV;

    return info;
}

private VkSamplerAddressMode wrapMode(GltfWrap value)
{
    final switch(value)
    {
        case GltfWrap.clampToEdge: return VK_SAMPLER_ADDRESS_MODE_CLAMP_TO_EDGE;
        case GltfWrap.mirroredRepeat: return VK_SAMPLER_ADDRESS_MODE_MIRRORED_REPEAT;
        case GltfWrap.repeat: return VK_SAMPLER_ADDRESS_MODE_REPEAT;
    }
}

/// An extension such as EXT_texture_webp supplies the image instead of the texture
private size_t imageOfTexture(in Json texture)
{
    if(auto source = "source" in texture)
        return source.get!size_t;

    if(auto extensions = "extensions" in texture)
        foreach(ref extension; *extensions)
            if(auto source = "source" in extension)
                return source.get!size_t;

    throw new PukanException("glTF texture has no source image");
}

/// Images sampled by data maps skip the sRGB decode; shared color images keep it
private bool[] linearImages(in Json json, bool extensions)
{
    auto images = "images" in json;
    auto textures = "textures" in json;
    auto materials = "materials" in json;

    if(images is null || textures is null || materials is null)
        return null;

    bool[] usedAsColor;
    bool[] usedAsData;
    usedAsColor.length = images.length;
    usedAsData.length = images.length;

    size_t imageOf(in Json texture)
    {
        const tx = (*textures)[texture["index"].get!size_t];
        return imageOfTexture(tx);
    }

    foreach(ref material; *materials)
    {
        if(auto pbr = "pbrMetallicRoughness" in material)
        {
            if(auto texture = "baseColorTexture" in *pbr)
                usedAsColor[imageOf(*texture)] = true;

            if(auto texture = "metallicRoughnessTexture" in *pbr)
                usedAsData[imageOf(*texture)] = true;
        }

        if(auto texture = "normalTexture" in material)
            usedAsData[imageOf(*texture)] = true;

        if(auto texture = "occlusionTexture" in material)
            usedAsData[imageOf(*texture)] = true;

        if(auto texture = "emissiveTexture" in material)
            usedAsColor[imageOf(*texture)] = true;

        const materialExtensions = extensions ? "extensions" in material : null;

        if(materialExtensions !is null)
        {
            if(auto specular = "KHR_materials_specular" in *materialExtensions)
            {
                if(auto texture = "specularTexture" in *specular)
                    usedAsData[imageOf(*texture)] = true;

                if(auto texture = "specularColorTexture" in *specular)
                    usedAsColor[imageOf(*texture)] = true;
            }

            if(auto clearcoat = "KHR_materials_clearcoat" in *materialExtensions)
            {
                if(auto texture = "clearcoatTexture" in *clearcoat)
                    usedAsData[imageOf(*texture)] = true;

                if(auto texture = "clearcoatRoughnessTexture" in *clearcoat)
                    usedAsData[imageOf(*texture)] = true;

                if(auto texture = "clearcoatNormalTexture" in *clearcoat)
                    usedAsData[imageOf(*texture)] = true;
            }

            if(auto sheen = "KHR_materials_sheen" in *materialExtensions)
            {
                if(auto texture = "sheenColorTexture" in *sheen)
                    usedAsColor[imageOf(*texture)] = true;

                if(auto texture = "sheenRoughnessTexture" in *sheen)
                    usedAsData[imageOf(*texture)] = true;
            }

            if(auto anisotropy = "KHR_materials_anisotropy" in *materialExtensions)
                if(auto texture = "anisotropyTexture" in *anisotropy)
                    usedAsData[imageOf(*texture)] = true;

            if(auto iridescence = "KHR_materials_iridescence" in *materialExtensions)
            {
                if(auto texture = "iridescenceTexture" in *iridescence)
                    usedAsData[imageOf(*texture)] = true;

                if(auto texture = "iridescenceThicknessTexture" in *iridescence)
                    usedAsData[imageOf(*texture)] = true;
            }

            if(auto transmission = "KHR_materials_transmission" in *materialExtensions)
                if(auto texture = "transmissionTexture" in *transmission)
                    usedAsData[imageOf(*texture)] = true;

            if(auto volume = "KHR_materials_volume" in *materialExtensions)
                if(auto texture = "thicknessTexture" in *volume)
                    usedAsData[imageOf(*texture)] = true;
        }
    }

    bool[] result;
    result.length = images.length;

    foreach(i; 0 .. result.length)
        result[i] = usedAsData[i] && !usedAsColor[i];

    return result;
}

unittest
{
    const json = parseJsonString(`{
        "images": [{}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}, {}],
        "textures": [
            {"source": 0}, {"source": 1}, {"source": 2},
            {"source": 3}, {"source": 4}, {"source": 5},
            {"source": 6}, {"source": 7}, {"source": 8},
            {"source": 9}, {"source": 10}, {"source": 11},
            {"source": 12}, {"source": 13}, {"source": 14}
        ],
        "materials": [{
            "pbrMetallicRoughness": {
                "baseColorTexture": {"index": 0},
                "metallicRoughnessTexture": {"index": 1}
            },
            "normalTexture": {"index": 2},
            "occlusionTexture": {"index": 3},
            "emissiveTexture": {"index": 0}
        }, {
            "normalTexture": {"index": 0}
        }, {
            "extensions": {
                "KHR_materials_specular": {
                    "specularTexture": {"index": 5},
                    "specularColorTexture": {"index": 4}
                }
            }
        }, {
            "extensions": {
                "KHR_materials_clearcoat": {
                    "clearcoatTexture": {"index": 6},
                    "clearcoatRoughnessTexture": {"index": 7},
                    "clearcoatNormalTexture": {"index": 8}
                }
            }
        }, {
            "extensions": {
                "KHR_materials_sheen": {
                    "sheenColorTexture": {"index": 9},
                    "sheenRoughnessTexture": {"index": 10}
                }
            }
        }, {
            "extensions": {
                "KHR_materials_anisotropy": {
                    "anisotropyTexture": {"index": 11}
                }
            }
        }, {
            "extensions": {
                "KHR_materials_iridescence": {
                    "iridescenceTexture": {"index": 12},
                    "iridescenceThicknessTexture": {"index": 13}
                },
                "KHR_materials_transmission": {
                    "transmissionTexture": {"index": 14}
                }
            }
        }]
    }`);

    // Image 0 serves a color map too, so it keeps the sRGB decode; the specular
    // color map is color data, the specular strength map is not
    assert(linearImages(json, true) == [
        false, true, true, true, false, true, true, true, true, false, true, true, true, true, true,
    ]);

    // Without the extensions only the core textures mark an image as data
    assert(linearImages(json, false) == [
        false, true, true, true, false, false, false, false, false, false, false, false, false, false,
        false,
    ]);
}

unittest
{
    import std.exception: assertThrown;

    auto json = parseJsonString(`{
        "textures": [
            {"source": 3},
            {"extensions": {"EXT_texture_webp": {"source": 5}}},
            {"sampler": 0}
        ]
    }`);

    const textures = &json["textures"];
    assert(imageOfTexture((*textures)[0]) == 3);
    assert(imageOfTexture((*textures)[1]) == 5);
    assertThrown(imageOfTexture((*textures)[2]));

    // Godot writes nested texture paths as textures%2Fname.webp
    assert(std.path.buildPath("root", std.uri.decodeComponent("textures%2Fgrass.webp"))
        == "root" ~ std.path.dirSeparator ~ "textures/grass.webp");
}

/// Returns -1 if the mesh referenced by a node was dropped by the filter.
private int filteredMeshIdx(int meshIdx, const(Mesh)[] meshes)
    pure nothrow @safe
{
    if(meshIdx < 0 || cast(size_t) meshIdx >= meshes.length)
        return -1;
    return meshes[cast(size_t) meshIdx].primitives.length ? meshIdx : -1;
}

///
package GltfAsset loadGltfAsset(
    string filename,
    LogicalDevice device,
    GltfLoadOptions options,
)
{
    import core.time: MonoTime;

    LoadStats stats;
    auto gltfFile = readGltfFile(filename, stats.readNs, stats.parseNs);
    const json = gltfFile.json;
    const dir = std.path.dirName(filename);

    auto walkStart = MonoTime.currTime;
    ulong walkReadNs;

    {
        const ver = json["asset"]["version"].get!string;
        enforce(ver == "2.0", "glTF version "~ver~" unsupported");
    }

    Buffer[] buffers;
    GltfContent ret;
    auto content = &ret; //TODO: replace by ref
    Node[] nodes;
    Node rootSceneNode;

    if(gltfFile.buffer)
        buffers ~= Buffer(buf: gltfFile.buffer);
    else
        foreach(buf; json["buffers"])
        {
            auto start = MonoTime.currTime;
            buffers ~= readBufUri(dir, buf);
            walkReadNs += cast(ulong) (MonoTime.currTime - start).total!"nsecs";
        }

    foreach(v; json["bufferViews"])
    {
        const idx = v["buffer"].get!uint;
        ret.bufferViews ~= buffers[idx].createView(idx, v);
    }

    foreach(a; json["accessors"])
    {
        const idx = a["bufferView"].get!uint;
        ret.accessors ~= ret.bufferViews[idx].createAccessor(idx, a);
    }

    foreach(mesh; json["meshes"])
    {
        const name = mesh["name"].opt!string;
        Primitive[] primitives;
        if(shouldLoadMesh(name, options))
            foreach(primitive; mesh["primitives"])
            {
                enforce(primitive["mode"].opt!ushort(4) == 4, "only supported mode = 4 (TRIANGLES)");
                const indicesAccessorIdx = primitive["indices"].opt!int(-1);

                Json material;
                const materialIdx = primitive["material"].opt!int(-1);
                if(materialIdx >= 0)
                    material = json["materials"][cast(size_t) materialIdx];

                primitives ~= Primitive(
                    indicesAccessorIdx: indicesAccessorIdx,
                    attributes: primitive["attributes"],
                    material: material,
                );
            }

        ret.meshes ~= Mesh(name: name, primitives: primitives);
    }

    const skins = "skins" in json;
    if(skins) foreach(ref skin; *skins)
    {
        uint[] joints;
        foreach(j; skin["joints"])
            joints ~= j.get!uint;

            auto invAcc = content.getAccess!(Type.MAT4)(
                skin["inverseBindMatrices"].get!uint
            );

        ret.skins ~= Skin(
            inverseBindMatrices: content.rangify!Matrix4x4f(invAcc),
            nodesIndices: joints,
        );
    }

    foreach(node; json["nodes"])
    {
        ushort[] childrenIdxs;
        const children = "children" in node;
        if(children)
            foreach(child; *children)
                childrenIdxs ~= child.get!ushort;

        nodes ~= Node(
            childrenNodeIndices: childrenIdxs,
            trans: readNodeTrans(node),
            payload: NodePayload(
                name: node["name"].opt!string,
                meshIdx: filteredMeshIdx(node["mesh"].opt!int(-1), ret.meshes),
                skinIdx: node["skin"].opt!int(-1),
            ),
        );
    }

    auto scenes = json["scenes"].byValue.array;
    enforce(scenes.length > 0, "glTF has no scenes");

    Node[] sceneRoots;
    sceneRoots.length = scenes.length;
    foreach(i, rootScene; scenes)
    {
        sceneRoots[i].name = rootScene["name"].opt!string;
        sceneRoots[i].trans = Trans.identity;
        sceneRoots[i].childrenNodeIndices = rootScene["nodes"]
            .byValue.map!((e) => cast(ushort) e.get!ushort)
            .array;
    }
    rootSceneNode = sceneRoots[json["scene"].opt!ushort(0)];

    auto commandPool = device.createCommandPool();
    auto commandBufs = commandPool.allocateBuffers(1);
    scope(exit)
    {
        commandPool.freeBuffers(commandBufs);
        destroy(commandPool);
    }

    stats.readNs += walkReadNs;
    stats.parseNs += cast(ulong) (MonoTime.currTime - walkStart).total!"nsecs" - walkReadNs;

    auto images = "images" in json;
    if(images)
    {
        const linear = linearImages(json, options.extensions);
        MemoryBufferMappedToCPU[] staging;

        auto decodeStart = MonoTime.currTime;
        beginOneTimeCommandBuffer(commandBufs[0]);
        {
            foreach(ref img; *images) //FIXME: indent
            {
                const viewIdxPtr = "bufferView" in img;

                import pukan.graphics.common.misc: loadImageFromMemory;
                import std.traits: ReturnType;

                ReturnType!loadImageFromMemory extFormatImg;
                VkFormat format;

                if(viewIdxPtr !is null)
                {
                    const mime = "mimeType" in img;
                    enforce(mime);
                    enforceImageMime(mime.get!string);

                    const View view = ret.bufferViews[viewIdxPtr.get!ushort];

                    extFormatImg = loadImageFromMemory(view.buf, format);
                }
                else
                    extFormatImg = loadImageFromUri(dir, img["uri"].get!string, format);

                ret.images ~= loadImageToMemory(
                    device,
                    commandBufs[0],
                    extFormatImg,
                    linear !is null && linear[ret.images.length] ? linearFormat(format) : format,
                    staging,
                );
            }
        }
        endCommandBuffer(commandBufs[0]);
        stats.decodeNs += cast(ulong) (MonoTime.currTime - decodeStart).total!"nsecs";

        auto submitStart = MonoTime.currTime;
        commandPool.submitBuffers(commandBufs);

        foreach(buf; staging)
            destroy(buf);

        stats.uploadNs += cast(ulong) (MonoTime.currTime - submitStart).total!"nsecs";
    }

    auto postStart = MonoTime.currTime;

    auto samplers = "samplers" in json;
    auto textures = "textures" in json;
    if(textures) foreach(tx; *textures)
    {
        VkSamplerCreateInfo samplerInfo = gltfSampler(Json.init);

        if(auto samplerIndex = "sampler" in tx)
        {
            enforce(samplers !is null, "glTF texture references a missing sampler");
            samplerInfo = gltfSampler((*samplers)[samplerIndex.get!size_t]);
        }

        auto image = ret.images[imageOfTexture(tx)];
        ret.textures ~= device.create!Texture(image, samplerInfo);
    }

    // Load animations
    {
        auto animations = "animations" in json;
        if(animations) foreach(animation; *animations)
        {
            Animation r;
            r.name = animation["name"].opt!string;

            foreach(sampler; animation["samplers"])
            {
                r.samplers ~= AnimationSampler(
                    inputAcc: content.getAccess!(Type.SCALAR)(sampler["input"].get!uint),
                    outputAcc: content.getAccess(sampler["output"].get!uint),
                    interpolation: sampler["interpolation"].opt!string(InterpolationType.LINEAR).to!InterpolationType,
                );
            }

            foreach(channel; animation["channels"])
            {
                const target = channel["target"];

                r.channels ~= Channel(
                    samplerIdx: channel["sampler"].get!uint,
                    targetPath: target["path"].get!string.to!TRSType,
                    targetNode: target["node"].get!uint,
                );
            }

            ret.animations ~= r;
        }
    }

    stats.decodeNs += cast(ulong) (MonoTime.currTime - postStart).total!"nsecs";

    auto asset = new GltfAsset;
    asset.content = ret;
    asset.nodes = nodes;
    asset.sceneRoots = sceneRoots;
    asset.rootSceneNode = rootSceneNode;
    asset.gpuBuffs.length = ret.bufferViews.length;
    asset.loadStats = stats;

    return asset;
}

GlTF createGltfInstance(
    GltfAsset asset,
    DescriptorAllocator allocator,
    MaterialBuffer materialBuffer,
    LogicalDevice device,
    PbrPipelines pipelines,
    Texture fakeTexture,
    VkBuffer vertexFallback,
    bool computeJointsOnGPU,
    GltfLoadOptions options,
)
{
    GlTF result;

    if(asset.content.skins.length > 0)
    {
        if(computeJointsOnGPU)
            result = new SkinnedGlTF_skinJointsGPU(pipelines, allocator, materialBuffer, device, asset, fakeTexture, vertexFallback, options);
        else
            result = new SkinnedGlTF(pipelines, allocator, materialBuffer, device, asset, fakeTexture, vertexFallback, options);
    }
    else
        result = new GlTF(pipelines, allocator, materialBuffer, device, asset, fakeTexture, vertexFallback, options);

    result.loadStats = asset.loadStats;
    return result;
}

private Trans readNodeTrans(in Json node)
{
    import dlib.math;

    auto matrixJson = "matrix" in node;
    if(matrixJson !is null)
    {
        auto mat = ((*matrixJson).deserializeJson!(float[16])).Matrix4x4f;

        const s = scaling(mat);
        assert(s.x != 0);
        assert(s.y != 0);
        assert(s.z != 0);

        const sm = scaleMatrix(Vector3f(1,1,1) / s);

        Trans r;
        r.transl = translation(mat.transposed);
        r.rot = Quaternionf.fromMatrix(sm * mat);
        r.scale = s;

        return r;
    }

    Trans r;

    {
        auto json = "translation" in node;
        if(json is null)
            r.transl = Vector3f(0, 0, 0);
        else
        {
            auto a = (*json).deserializeJson!(float[3]);
            r.transl = Vector3f(a[0], a[1], a[2]);
        }
    }

    {
        auto json = "rotation" in node;
        if(json is null)
            r.rot = Quaternionf.identity;
        else
        {
            auto a = (*json).deserializeJson!(float[4]);
            r.rot = Quaternionf(Vector4f(a[0], a[1], a[2], a[3]));
        }
    }

    {
        auto json = "scale" in node;
        if(json is null)
            r.scale = Vector3f(1, 1, 1);
        else
        {
            auto a = (*json).deserializeJson!(float[3]);
            r.scale = Vector3f(a[0], a[1], a[2]);
        }
    }

    return r;
}

struct Buffer
{
    ubyte[] buf;

    View createView(size_t idx, Json view)
    {
        return View(
            buffer: buf,
            length: view["byteLength"].get!uint,
            offset: view["byteOffset"].opt!uint,
            stride: view["byteStride"].opt!ubyte,
        );
    }
}

struct View
{
    const ubyte[] buf;
    const ubyte stride; // distance between start points of each element
    const uint buffOffset;

    this(in ubyte[] buffer, uint length, uint offset, ubyte stride)
    {
        buffOffset = offset;
        buf = buffer[offset .. offset + length];
        this.stride = stride;
    }

    Accessor createAccessor(size_t idx, Json accessor)
    {
        enforce("sparse" !in accessor);
        const normalized = accessor["normalized"].opt!bool(false);
        enforce(!normalized);

        Json min_max;
        if("min" !in accessor)
            min_max = Json.emptyObject;
        else
        {
            min_max = Json([
                "min": accessor["min"],
                "max": accessor["max"],
            ]);
        }

        auto r = Accessor(
            viewIdx: idx,
            count: accessor["count"].get!uint,
            min_max: min_max,
            offset: accessor["byteOffset"].opt!uint,
            type: accessor["type"].get!string.to!Type,
            componentType: accessor["componentType"].get!ComponentType,
        );

        enforce(buffOffset % r.componentSizeOf == 0);
        enforce(r.offset % r.componentSizeOf == 0);

        return r;
    }

    auto createGPUBuffer(LogicalDevice device, VkBufferUsageFlags flags) const
    {
        auto r = new BufferPieceOnGPU;
        r.buffer = device.create!TransferBuffer(buf.length, flags);

        r.buffer.cpuBuf[0 .. $] = cast(void[]) buf;

        return r;
    }
}

enum ComponentType : short
{
    BYTE = 5120,
    UNSIGNED_BYTE = 5121,
    SHORT = 5122,
    UNSIGNED_SHORT = 5123,
    UNSIGNED_INT = 5125,
    FLOAT = 5126,
}

enum Type : string
{
    undef = null,
    SCALAR = "SCALAR",
    VEC2 = "VEC2",
    VEC3 = "VEC3",
    VEC4 = "VEC4",
    MAT2 = "MAT2",
    MAT3 = "MAT3",
    MAT4 = "MAT4",
}

struct Accessor
{
    const size_t viewIdx;
    uint offset;
    uint count;
    Json min_max;
    Type type;
    ComponentType componentType;

    ubyte componentSizeOf() const => .componentSizeOf(componentType);
    ubyte typeSizeOf() const
    {
        ubyte compNum;

        with(Type)
        final switch(type)
        {
            case SCALAR: compNum = 1; break;
            case VEC2: compNum = 2; break;
            case VEC3: compNum = 3; break;
            case VEC4:
            case MAT2: compNum = 4; break;
            case MAT3: compNum = 9; break;
            case MAT4: compNum = 16; break;

            case undef: assert(0);
        }

        return cast(ubyte) (componentSizeOf * compNum);
    }
}

ubyte componentSizeOf(in ComponentType componentType)
{
    with(ComponentType)
    final switch(componentType)
    {
        case BYTE:          return 1;
        case UNSIGNED_BYTE: return 1;
        case SHORT:         return 2;
        case UNSIGNED_SHORT:return 2;
        case UNSIGNED_INT:  return 4;
        case FLOAT:         return 4;
    }
}

struct Mesh
{
    string name;
    Primitive[] primitives;
}

struct Primitive
{
    int indicesAccessorIdx = -1;
    Json attributes;
    Json material;
}

//TODO: (dlib) make Matrix4x4f.inverse() const:

struct Skin
{
    package uint[] nodesIndices; /// skin joints
    package int skinRootNodeIdx = -1;
    //TODO: const
    package AccessRange!(Matrix4x4f, false) inverseBindMatrices;

    /// `nodeTransforms` holds every node in glTF root space
    Matrix4x4f[] calculateJointMatrices(const Matrix4x4f[] nodeTransforms) const
    {
        Matrix4x4f[] jointMatrices;
        jointMatrices.length = nodesIndices.length;

        assert(inverseBindMatrices.length == jointMatrices.length);

        Matrix4x4f skinRootInverse = Matrix4x4f.identity;
        if(skinRootNodeIdx >= 0)
        {
            Matrix4x4f skinRootGlobal = nodeTransforms[skinRootNodeIdx];
            skinRootInverse = skinRootGlobal.inverse;
        }

        foreach(i, jointIdx; nodesIndices)
        {
            debug
            {
                // Fourth row is fixed and described in the spec, check it:
                const row = inverseBindMatrices[i].getRow(3);
                const diff = row - Vector4f([0.0, 0.0, 0.0, 1.0]);
                assert(diff.length.isConsiderZero);
            }

            // Speed up processing if skinRootInverse is the identity matrix
            //TODO: It is sufficient to check this once before entering the loop
            if(skinRootNodeIdx >= 0)
                jointMatrices[i] = skinRootInverse * nodeTransforms[jointIdx] * inverseBindMatrices[i];
            else
                jointMatrices[i] = nodeTransforms[jointIdx] * inverseBindMatrices[i];
        }

        return jointMatrices;
    }
}

struct NodePayload
{
    string name; /// Not a unique name
    int meshIdx = -1;
    int skinIdx = -1;
}

struct Node
{
    ushort[] childrenNodeIndices;
    Trans trans;
    NodePayload payload;
    alias this = payload;
}

/// Parsed and GPU-resident content of one glTF file, shared by instances
final class GltfAsset
{
    GltfContent content;
    Node[] nodes;
    Node[] sceneRoots;
    Node rootSceneNode;
    BufferPieceOnGPU[] gpuBuffs;
    size_t uploadedBuffers;
    LoadStats loadStats;

    ~this()
    {
        foreach(ref piece; gpuBuffs)
            if(piece && piece.buffer)
                destroy(piece.buffer);

        foreach(ref texture; content.textures)
            if(texture)
                destroy(texture);
    }
}

struct GltfContent
{
    //FIXME: remove, not needed t store it in GlTF object:
    View[] bufferViews;
    Accessor[] accessors;
    Mesh[] meshes;
    ImageMemory[] images;
    Texture[] textures;
    Animation[] animations;
    Skin[] skins;

    const BufAccess getAccess(Type type = Type.undef, T = void)(in uint accessorIdx)
    {
        auto acc = accessors[accessorIdx];

        return getAccess!(type, T)(acc);
    }

    const BufAccess getAccess(Type type = Type.undef, T = void)(in Accessor accessor)
    {
        static if(type != Type.undef)
            debug assert(accessor.type == type, accessor.type~" != "~type);

        const view = bufferViews[accessor.viewIdx];

        static if(!is(T == void))
        {
            const stride = view.stride ? view.stride : accessor.typeSizeOf;
            assert(stride >= T.sizeof);
        }
        else
        {
            // tightly packed data of unknown type
            const stride = 0;
        }

        return BufAccess(
            offset: accessor.offset,
            stride: stride,
            viewIdx: accessor.viewIdx,
            count: accessor.count,
        );
    }

    auto rangify(T, bool isOutput = false)(BufAccess bufAccessor) const
    {
        assert(bufAccessor.viewIdx >= 0);

        return AccessRange!(T, isOutput)(bufferViews[bufAccessor.viewIdx].buf, bufAccessor);
    }
}

private Buffer readBufUri(string dir, in Json fileDescr)
{
    import std.algorithm.searching: startsWith;

    const len = fileDescr["byteLength"].get!ulong;
    const uri = fileDescr["uri"].get!string;

    Buffer ret;

    if(!uri.startsWith("data:"))
        ret.buf = cast(ubyte[]) std.file.read(std.path.buildPath(dir, std.uri.decodeComponent(uri)));
    else
        ret.buf = parseDataUri(uri).payload;

    enforce(ret.buf.length == len);

    return ret;
}

private struct DataUri
{
    string mimeType;
    ubyte[] payload;
}

private DataUri parseDataUri(string uri)
{
    import std.algorithm.searching: countUntil, startsWith;
    import std.base64: Base64;

    enum prefix = "data:";
    enforce(uri.startsWith(prefix), "not a data URI");

    const comma = uri.countUntil(',');
    enforce(comma >= 0, "malformed data URI");

    const header = uri[prefix.length .. comma];
    const paramsEnd = header.countUntil(';');
    enforce(paramsEnd > 0, "data URI has no MIME type");
    enforce(header[paramsEnd .. $] == ";base64", "data URI must be base64-encoded");

    return DataUri(header[0 .. paramsEnd], Base64.decode(uri[comma + 1 .. $]));
}

private void enforceImageMime(string mime)
{
    enforce(
        mime == "image/jpeg" || mime == "image/png",
        "Unsupported image type: "~mime
    );
}

private auto loadImageFromUri(string dir, string uri, out VkFormat format)
{
    import pukan.graphics.common.misc: loadImageFromFile, loadImageFromMemory;
    import std.algorithm.searching: startsWith;

    if(!uri.startsWith("data:"))
        return loadImageFromFile(std.path.buildPath(dir, std.uri.decodeComponent(uri)), format);

    const data = parseDataUri(uri);
    enforceImageMime(data.mimeType);

    return loadImageFromMemory(data.payload, format);
}

unittest
{
    import std.exception: assertThrown;
    import vibe.data.json: Json;

    VkFormat format;
    loadImageFromUri("",
        "data:image/png;base64,iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAYAAAAfFcSJAAAADUlEQVR42mP8z8DwHwAFAAH/q842iQAAAABJRU5ErkJggg==",
        format);
    assert(format == VK_FORMAT_R8G8B8A8_SRGB);

    assertThrown(loadImageFromUri("", "data:image/png,raw", format));
    assertThrown(loadImageFromUri("", "data:image/gif;base64,R0lGODlh", format));

    auto bufDescr = Json.emptyObject;
    bufDescr["uri"] = "data:application/octet-stream;base64,AAEC";
    bufDescr["byteLength"] = 3;
    assert(readBufUri("", bufDescr).buf == [ubyte(0), 1, 2]);
}

unittest
{
    GltfLoadOptions opts;
    assert(shouldLoadMesh("rebar", opts));

    opts.meshFilter = (string name) => name != "rebar" && name != "loops";
    assert(shouldLoadMesh("concrete", opts));
    assert(!shouldLoadMesh("rebar", opts));
    assert(!shouldLoadMesh("loops", opts));

    auto meshes = [
        Mesh("concrete", [Primitive()]),
        Mesh("rebar", []),
        Mesh("loops", []),
    ];
    assert(filteredMeshIdx(0, meshes) == 0);
    assert(filteredMeshIdx(1, meshes) == -1);
    assert(filteredMeshIdx(2, meshes) == -1);
    assert(filteredMeshIdx(5, meshes) == -1);
}
