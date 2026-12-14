module pukan.gltf;

import dlib.math;
import pukan.gltf.animation: AnimationSupport;
public import pukan.gltf.factory: GltfFactory;
public import pukan.gltf.loader: GltfAsset, LoadStats, createGltfInstance, loadGltfAsset;
import pukan.gltf.loader;
import pukan.gltf.material: applyGltfMaterial;
import pukan.gltf.skin_matrices: SkinMatrices;
import pukan.graphics.common.misc: Boxf, hasBounds, isVisible, mergePartAabb, pointsAabb;
import pukan.graphics.g3d.cell_index: Bounded, MeshParts;
import pukan.graphics.g3d.material: AlphaMode, Material, MaterialBuffer, MaterialMode, runtimeMaterialOverride;
import pukan.graphics.g3d.mesh: mirrors;
import pukan.graphics.g3d.pbr.accessor;
import pukan.graphics.g3d.pbr.lod: generateLevels;
import pukan.graphics.g3d.pbr.mesh: PbrMesh, MeshClass = PbrMesh, IndicesDescr, MeshStreams, applyWinding;
import pukan.graphics.g3d.custom_pass: DrawSubject, activeCustomPass, passDataOffset;
import pukan.graphics.g3d.pbr.pipelines: LazyPipeline, PbrPipelineVariants, PbrPipelines, PbrProfile, LightingMode, lightingMode, oitPass, plainShading, transmissionPass;
import pukan.graphics.g3d.tree: BaseNode = Node, Walk, walkTree;
import pukan.vulkan.bindings;
import pukan.vulkan.commands: CommandPool;
import pukan.vulkan.logical_device: LogicalDevice;
import pukan.vulkan.memory: ReadableTransferBuffer, TransferBuffer;
import pukan.vulkan.pipelines: DescriptorAllocator, GraphicsPipelineCfg;
import pukan.vulkan.renderpass: Blended, DrawPhase, DrawableByVulkan, PipelineWarmup;
import pukan.vulkan.textures: Texture;
import std.algorithm;
import std.array;
import std.conv: to;
import std.exception: enforce;
import std.range;
import vibe.data.json;

alias LoaderNode = pukan.gltf.loader.Node;

private bool isSkinAnimated(GltfContent content, LoaderNode[] nodes)
{
    if(content.skins.length == 0 || content.animations.length == 0)
        return false;

    int[] parents;
    parents.length = nodes.length;
    parents[] = -1;

    foreach(i, ref node; nodes)
        foreach(child; node.childrenNodeIndices)
            parents[child] = cast(int) i;

    bool[] animated;
    animated.length = nodes.length;

    foreach(ref animation; content.animations)
        foreach(ref channel; animation.channels)
            if(channel.targetNode < nodes.length)
                animated[channel.targetNode] = true;

    foreach(ref skin; content.skins)
        foreach(joint; skin.nodesIndices)
        {
            int current = cast(int) joint;

            while(current >= 0)
            {
                if(animated[current])
                    return true;

                current = parents[current];
            }
        }

    return false;
}

private Boxf accessorAabb(in Accessor accessor)
{
    if(accessor.min_max == Json.emptyObject)
        return Boxf.init;

    return Boxf(
        Vector3f(accessor.min_max["min"].deserializeJson!(float[3])),
        Vector3f(accessor.min_max["max"].deserializeJson!(float[3])),
    );
}

/// Mixes two node transforms; a part that is not authored counts as its neutral value.
private Trans blendTrans(in Trans from, in Trans to, float alpha)
{
    import dlib.math: slerp;
    import std.math.traits: isNaN;

    Trans result;

    const fromTransl = from.transl.x.isNaN ? Vector3f(0, 0, 0) : from.transl;
    const toTransl = to.transl.x.isNaN ? Vector3f(0, 0, 0) : to.transl;
    result.transl = fromTransl + (toTransl - fromTransl) * alpha;

    const fromRot = from.rot.x.isNaN ? Quaternionf.identity : from.rot;
    const toRot = to.rot.x.isNaN ? Quaternionf.identity : to.rot;
    result.rot = slerp(fromRot, toRot, alpha);

    const fromScale = from.scale.x.isNaN ? Vector3f(1, 1, 1) : from.scale;
    const toScale = to.scale.x.isNaN ? Vector3f(1, 1, 1) : to.scale;
    result.scale = fromScale + (toScale - fromScale) * alpha;

    return result;
}

struct Trans
{
    Vector3f transl;
    Quaternionf rot;
    Vector3f scale;

    static Trans identity()
    {
        Trans r;
        r.transl = Vector3f(0, 0, 0);

        return r;
    }

    Matrix4x4f calcMatrix() /*const*/
    {
        //TODO: perfomance of this calculations can be increased
        import std.math.traits: isNaN;

        Matrix4x4f r = Matrix4x4f.identity;

        if(!transl.x.isNaN) r *= transl.translationMatrix;
        if(!rot.x.isNaN) r *= rot.toMatrix4x4;
        if(!scale.x.isNaN) r *= scale.scaleMatrix;

        return r;
    }
}

class Node : BaseNode
{
    NodePayload payload;
    alias this = payload;

    Trans* trans;
    package Matrix4x4f* transFromRoot; // used for skin calculation
    MeshClass[] meshes;

    this(NodePayload pa)
    {
        payload = pa;
    }

    void traversal(void delegate(Node) dg)
    {
        super.traversal((n){
            dg(cast(Node) n);
        });
    }

    /// For correct result must be called on root node only
    package void refreshTransFromRootValues()
    {
        walkTree!Node(this, Matrix4x4f.identity, n => n.trans.calcMatrix, (n, world, local) {
            if(n.transFromRoot !is null)
                *n.transFromRoot = world;

            return Walk.descend;
        });
    }
}

class GlTF : DrawableByVulkan, Blended, Bounded, PipelineWarmup, MeshParts
{
    /// Interface overload: the first scene is the default.
    bool eachStaticMesh(scope void delegate(PbrMesh mesh, in Matrix4x4f world) sink)
    {
        return eachStaticMesh(sink, 0);
    }

    /// Hands the static meshes to the parent, unless a skinned one needs the CPU
    bool eachStaticMesh(scope void delegate(PbrMesh mesh, in Matrix4x4f world) sink,
        size_t sceneIndex)
    {
        bool skinned;
        auto root = sceneRoot(sceneIndex);

        walkTree!Node(root, Matrix4x4f.identity, n => n.trans.calcMatrix, (n, world, local) {
            foreach(mesh; n.meshes)
                if(mesh.hasSkin)
                {
                    skinned = true;

                    return Walk.stop;
                }

            return Walk.descend;
        });

        if(skinned)
            return false;

        walkTree!Node(root, Matrix4x4f.identity, n => n.trans.calcMatrix, (n, world, local) {
            foreach(mesh; n.meshes)
                sink(mesh, world);

            return Walk.descend;
        });

        return true;
    }

    LoadStats loadStats;

    private bool uploaded;
    private bool skinsBaked;

    private Node[] sceneRoots;
    private Trans[] sceneRootTrans;
    private Node[] instanceNodes;

    package GltfContent content;
    alias this = content;

    /// Parsed content the drawable was built from, for reading clips and the skeleton
    GltfAsset asset;
    private VkDescriptorImageInfo[] texturesDescrInfos;
    private VkDescriptorImageInfo fakeTextureInfo;
    private VkBuffer vertexFallback;
    private GltfLoadOptions loadOptions;
    private PbrPipelines pipelines;

    private MeshClass[] meshes;

    static if(runtimeMaterialOverride)
        private Material[] authoredMaterials;
    private DescriptorAllocator allocator;
    private MaterialBuffer materialBuffer;

    version(assert)
        package ReadableTransferBuffer[] jointMatricesBufs;
    else
        package TransferBuffer[] jointMatricesBufs;

    private VkDescriptorBufferInfo[] jointsUboInfos;

    /// Node transforms in glTF root space, shared by every skin
    protected Matrix4x4f[] nodeTransforms;

    private Trans[] baseNodeTranslations;
    private AnimationSupport animation;
    /// Clip chosen with `playAnimation`, -1 while the model picks one itself
    private int playingClip = -1;
    private float playingTime;
    /// Pose being blended out of after a jump
    private AnimationSupport fading;
    private int fadingClip = -1;
    private float fadingTime;
    private float blendDuration;
    private float blendRemaining;
    /// Node whose horizontal motion the caller applies itself, -1 to keep it in the pose
    private int rootMotionNode = -1;

    // TODO: create GlTF class which uses LoaderNode[] as base for internal tree for faster loading
    // The downside of this is that such GlTF characters will not be able to pick up objects in their hands and so like.
    package this(
        PbrPipelines pipelines,
        DescriptorAllocator allocator,
        MaterialBuffer materialBuffer,
        LogicalDevice device,
        GltfAsset asset,
        Texture fakeTexture,
        VkBuffer vertexFallback,
        GltfLoadOptions loadOptions,
    )
    {
        this.loadOptions = loadOptions;
        this.pipelines = pipelines;
        this.allocator = allocator;
        this.materialBuffer = materialBuffer;
        this.vertexFallback = vertexFallback;
        this.asset = asset;
        content = asset.content;

        fakeTextureInfo = VkDescriptorImageInfo(
            imageLayout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
            imageView: fakeTexture.imageView,
            sampler: fakeTexture.sampler,
        );

        assert(content.meshes.length > 0);

        animation = AnimationSupport(&content, asset.nodes.length);
        fading = AnimationSupport(&content, asset.nodes.length);
        skinsBaked = content.skins.length > 0 && !isSkinAnimated(content, asset.nodes);

        {
            baseNodeTranslations.length = asset.nodes.length;

            foreach(i, ref node; asset.nodes)
                baseNodeTranslations[i] = node.trans;

            // Vaules if object is not animated:
            animation.perNodeTranslations[0 .. $] = baseNodeTranslations;
        }

        {
            initJointMatricesBuffer(device, asset.nodes);

            // One instance per glTF node, shared by every scene. Animations
            // and skins address nodes by their original index, so the array
            // must keep that order.
            instanceNodes.length = asset.nodes.length;
            foreach(i, ref ln; asset.nodes)
            {
                auto nn = new Node(ln.payload);
                nn.trans = &animation.perNodeTranslations[i];
                setupNodeTransFromRoot(nn, i);
                instanceNodes[i] = nn;
            }
            foreach(i, ref ln; asset.nodes)
                foreach(idx; ln.childrenNodeIndices)
                    instanceNodes[i].addChildNode(instanceNodes[idx]);

            // A scene root is a light node whose children are the shared
            // instances listed in that glTF scene.
            sceneRoots.length = asset.sceneRoots.length;
            sceneRootTrans.length = asset.sceneRoots.length;
            foreach(i, ref sr; asset.sceneRoots)
            {
                sceneRootTrans[i] = Trans.identity;
                auto rn = new Node(sr.payload);
                rn.trans = &sceneRootTrans[i];
                foreach(idx; sr.childrenNodeIndices)
                    rn.addChildNode(instanceNodes[idx]);
                sceneRoots[i] = rn;
            }
        }

        // Textures:
        {
            if(textures.length == 0)
            {
                /*
                A fake texture is only needed if there are no textures
                at all to substitute texture data that is unconditionally
                passed to the shader.
                */
                texturesDescrInfos.length = 1;
                texturesDescrInfos[0] = fakeTextureInfo;
            }
            else
            {
                texturesDescrInfos.length = textures.length;

                foreach(i, ref descrInfo; texturesDescrInfos)
                    descrInfo = VkDescriptorImageInfo(
                        imageLayout: VK_IMAGE_LAYOUT_SHADER_READ_ONLY_OPTIMAL,
                        imageView: textures[i].imageView,
                        sampler: textures[i].sampler,
                    );
            }
        }

        // Baked skins need the bind-pose joint transforms. Every node is
        // uploaded once even if only one scene draws it.
        refreshAllSceneTransforms;

        foreach(node; instanceNodes)
            setUpEachNode(node, device);

        // Raw glTF indices keep the counter-clockwise winding of the file
        foreach(root; sceneRoots)
            applyWinding!Node(root, true, node => node.trans.calcMatrix);
    }

    protected void initJointMatricesBuffer(LogicalDevice device, LoaderNode[] nodes)
    {
        // A file without skins still binds MATERIAL_JOINTS in the shader
        Matrix4x4f[] identityBuf;
        identityBuf.length = nodes.length;
        identityBuf[0..$] = Matrix4x4f.identity;

        auto buffer = createJointMatricesBuf(device, identityBuf.length);
        buffer.cpuBuf[0 .. $] = identityBuf;

        jointMatricesBufs = [buffer];
        jointsUboInfos = [jointMatricesInfo(buffer)];
    }

    private static auto createJointMatricesBuf(LogicalDevice device, size_t jointsCount)
    {
        version(assert)
            return device.create!ReadableTransferBuffer(Matrix4x4f.sizeof * jointsCount, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT);
        else
            return device.create!TransferBuffer(Matrix4x4f.sizeof * jointsCount, VK_BUFFER_USAGE_STORAGE_BUFFER_BIT);
    }

    private static VkDescriptorBufferInfo jointMatricesInfo(TransferBuffer buffer)
    {
        return VkDescriptorBufferInfo(
            buffer: buffer.gpuBuffer,
            offset: 0,
            range: buffer.length,
        );
    }

    protected void setupNodeTransFromRoot(Node node, size_t idx)
    {
        // no skin in base GlTF
    }

    ~this()
    {
        // The descriptor sets sample the textures and buffers below, so free them first
        if(allocator)
            destroy(allocator);

        foreach(ref buffer; jointMatricesBufs)
            if(buffer)
                destroy(buffer);
    }

    string possibleName() const
    {
        if(sceneRoots.length && sceneRoots[0].name.length)
            return sceneRoots[0].name;

        //looking for first mesh name
        foreach(m; meshes)
            if(m.name.length)
                return m.name;

        // no name found
        return null;
    }

    bool isAnimated() const => animation.animations.length > 0;

    /// Keeps the drawn pose in place: the horizontal motion of `node` is dropped, because the
    /// caller moves the character itself. The root bone of a locomotion clip is that node.
    void setRootMotionNode(int node)
    {
        rootMotionNode = node;
    }

    /// Number of clips the model carries.
    size_t animationCount() const
    {
        return content.animations.length;
    }

    /// Plays `clip` from `time` seconds; from then on the model advances only when asked.
    void playAnimation(size_t clip, float time)
    {
        enforce(clip < content.animations.length, "the model has no such clip");

        playingClip = cast(int) clip;
        playingTime = time;
    }

    /// Blends into `clip` at `time` over `duration` seconds: the pose playing now fades out
    /// while the new one fades in, so a jump between clips reads as a transition.
    void blendToAnimation(size_t clip, float time, float duration)
    {
        enforce(clip < content.animations.length, "the model has no such clip");

        if(playingClip >= 0 && duration > 0)
        {
            fadingClip = playingClip;
            fadingTime = playingTime;
            blendDuration = duration;
            blendRemaining = duration;
        }

        playAnimation(clip, time);
    }

    /// Advances the clip being played by `dt` seconds; the time wraps over the clip.
    void advanceAnimation(float dt)
    {
        if(playingClip < 0)
            return;

        playingTime += dt;

        const float length = clipLength(playingClip);

        if(length > 0)
        {
            playingTime %= length;

            if(playingTime < 0)
                playingTime += length;
        }

        if(blendRemaining > 0)
        {
            blendRemaining -= dt;
            fadingTime += dt;
        }
    }

    /// Length of a clip, the latest key of any of its samplers.
    float clipLength(size_t clip)
    {
        enforce(clip < content.animations.length, "the model has no such clip");

        float result = 0;

        foreach(ref sampler; content.animations[clip].samplers)
        {
            auto timeline = content.rangify!float(sampler.inputAcc);

            if(timeline.length > 0 && timeline[$ - 1] > result)
                result = timeline[$ - 1];
        }

        return result;
    }

    static if(runtimeMaterialOverride)
    {
        /// Applies one material to every mesh, remembering the authored ones
        void setMaterialOverride(Material material)
        {
            if(authoredMaterials.length != meshes.length)
            {
                authoredMaterials.length = meshes.length;

                foreach(i, mesh; meshes)
                    authoredMaterials[i] = mesh.material;
            }

            foreach(mesh; meshes)
                mesh.setMaterial(material);
        }

        /// Restores the materials the file declared
        void clearMaterialOverride()
        {
            foreach(i, mesh; meshes)
                if(i < authoredMaterials.length)
                    mesh.setMaterial(authoredMaterials[i]);
        }
    }

    /// Bounds of the parts that report extents; used for shadows and placement
    Boxf calcAABB() => collectBounds(false, 0);

    Boxf calcAABB(size_t sceneIndex) => collectBounds(false, sceneIndex);

    Boxf localBounds() => calcAABB;

    Boxf localBoundsForScene(size_t sceneIndex) => calcAABB(sceneIndex);

    /// Bounds for cell placement: a part without bounds still contributes its origin
    Boxf cellBounds() => collectBounds(true, 0);

    Boxf cellBoundsForScene(size_t sceneIndex) => collectBounds(true, sceneIndex);

    private Boxf collectBounds(bool byOrigin, size_t sceneIndex)
    {
        Boxf result;
        auto root = sceneRoot(sceneIndex);

        walkTree!Node(root, Matrix4x4f.identity, n => n.trans.calcMatrix, (n, world, local) {
            foreach(mesh; n.meshes)
                mergePartAabb(result, mesh.localAABB, world, byOrigin);

            return Walk.descend;
        });

        return result;
    }

    //TODO: private
    void uploadToGPUImmediate(LogicalDevice device, CommandPool commandPool, scope VkCommandBuffer commandBuffer)
    {
        import core.time: MonoTime;

        if(uploaded)
            return;

        auto start = MonoTime.currTime;

        commandPool.recordOneTimeAndSubmit(commandBuffer, (buf) {
            foreach(ref piece; asset.gpuBuffs[asset.uploadedBuffers .. $])
                if(piece)
                    piece.recordUpload(buf);

            asset.uploadedBuffers = asset.gpuBuffs.length;

            materialBuffer.recordUpload(buf);

            uploadSkinMatricesStatic(buf);
        });

        loadStats.uploadNs += cast(ulong) (MonoTime.currTime - start).total!"nsecs";

        foreach(ref mesh; meshes)
            mesh.updateDescriptorSetsAndUniformBuffers(device);

        uploaded = true;
    }

    private void setUpEachNode(ref Node node, LogicalDevice device)
    {
        // Node without mesh attached
        if(node.meshIdx < 0) return;

        const mesh = &content.meshes[node.meshIdx];

        foreach(primitive; mesh.primitives)
        {
            auto m = createPrimitiveMesh(device, *mesh, primitive, node.skinIdx);
            node.meshes ~= m;
            meshes ~= m;
        }
    }

    private MeshClass createPrimitiveMesh(
        LogicalDevice device,
        in Mesh mesh,
        in Primitive primitive,
        int skinIdx,
    )
    {
        MeshStreams uplVert;

        {
            const vertIdx = primitive.attributes["POSITION"].get!ushort;
            auto vertices = &accessors[vertIdx];

            enforce(vertices.count > 0);
            debug assert(vertices.type == "VEC3");
            enforce(vertices.componentType == ComponentType.FLOAT);

            import dlib.math: Vector3f;
            static assert(Vector3f.sizeof == float.sizeof * 3);

            uplVert.vertices = content.getAccess!(Type.VEC3, Vector3f)(*vertices);
            uplVert.aabb = accessorAabb(*vertices);

            // glTF requires min/max on a POSITION accessor; a file without them is broken
            assert(hasBounds(uplVert.aabb), "position accessor without bounds");
        }

        const vertexCount = uplVert.vertices.count;
        bool hasSkin = ("WEIGHTS_0" in primitive.attributes) !is null;

        if(hasSkin)
        {
            const jointAccessor = accessors[primitive.attributes["JOINTS_0"].get!uint];

            if(jointAccessor.componentType == ComponentType.UNSIGNED_BYTE)
            {
                alias Vector4ub = Vector!(ubyte, 4);

                const access = content.getAccess!(Type.VEC4, Vector4ub)(jointAccessor);
                auto range = content.rangify!Vector4ub(access);

                Vector4us[] joints;
                joints.length = jointAccessor.count;

                foreach(i; 0 .. jointAccessor.count)
                {
                    const joint = range[i];
                    joints[i] = Vector4us(joint.x, joint.y, joint.z, joint.w);
                }

                uplVert.joints = createVertexBuffer(device, joints, asset.gpuBuffs);
            }
            else
                uplVert.joints = content.getAccess!(Type.VEC4, Vector4us)(jointAccessor);

            uplVert.weights = content.getAccess!(Type.VEC4, Vector4f)(
                primitive.attributes["WEIGHTS_0"].get!uint
            );
        }

        const hasNormals = ("NORMAL" in primitive.attributes) !is null;
        if(hasNormals)
        {
            const normalIdx = primitive.attributes["NORMAL"].get!ushort;
            auto normals = &accessors[normalIdx];

            enforce(normals.count > 0);
            debug assert(normals.type == "VEC3");
            enforce(normals.componentType == ComponentType.FLOAT);

            uplVert.normals = content.getAccess!(Type.VEC3, Vector3f)(*normals);
        }
        // If indexed mesh:
        if(primitive.indicesAccessorIdx >= 0)
        {
            auto indices = accessors[ primitive.indicesAccessorIdx ];

            debug enforce(indices.type == Type.SCALAR, indices.type);

            if(indices.componentType == ComponentType.UNSIGNED_BYTE)
            {
                const byteAccess = content.getAccess(indices);
                auto range = AccessRange!(ubyte, false)(content.bufferViews[byteAccess.viewIdx].buf, byteAccess);
                ushort[] widened;

                foreach(value; range)
                    widened ~= value;

                const widenedAccess = createVertexBuffer(device, widened, asset.gpuBuffs, VK_BUFFER_USAGE_INDEX_BUFFER_BIT);
                uplVert.indices = IndicesDescr(widenedAccess, VK_INDEX_TYPE_UINT16);
            }
            else
            {
                const indicesAccessor = content.getAccess(indices);
                createGpuBufIfNeed(device, indicesAccessor, VK_BUFFER_USAGE_INDEX_BUFFER_BIT);

                uplVert.indices = IndicesDescr(indicesAccessor, indices.componentType == ComponentType.UNSIGNED_INT ? VK_INDEX_TYPE_UINT32 : VK_INDEX_TYPE_UINT16);
            }
        }

        const hasTexCoords = ("TEXCOORD_0" in primitive.attributes) !is null;
        if(hasTexCoords)
        {
            const texCoordsIdx = primitive.attributes["TEXCOORD_0"].get!ushort;
            auto texCoords = &accessors[texCoordsIdx];

            enforce(texCoords.count > 0);
            debug assert(texCoords.type == "VEC2");
            debug assert(texCoords.componentType == ComponentType.FLOAT);

            uplVert.texCoords = content.getAccess!(Type.VEC2, Vector2f)(*texCoords);
            createGpuBufIfNeed(device, uplVert.texCoords, VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
        }

        // The plain lit and unlit modes sample a single UV set
        const secondUvSetWanted = loadOptions.modeOverride != cast(int) MaterialMode.lit
            && loadOptions.modeOverride != cast(int) MaterialMode.unlit;

        const hasTexCoords1 = secondUvSetWanted && ("TEXCOORD_1" in primitive.attributes) !is null;
        if(hasTexCoords1)
        {
            const texCoordsIdx = primitive.attributes["TEXCOORD_1"].get!ushort;
            auto texCoords = &accessors[texCoordsIdx];

            enforce(texCoords.count > 0);
            debug assert(texCoords.type == "VEC2");
            debug assert(texCoords.componentType == ComponentType.FLOAT);

            uplVert.texCoords1 = content.getAccess!(Type.VEC2, Vector2f)(*texCoords);
            createGpuBufIfNeed(device, uplVert.texCoords1, VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
        }

        const hasVertexColors = ("COLOR_0" in primitive.attributes) !is null;
        if(hasVertexColors)
        {
            const colorIdx = primitive.attributes["COLOR_0"].get!ushort;
            auto colors = &accessors[colorIdx];
            enforce(colors.count == vertexCount);
            debug assert(colors.type == Type.VEC3 || colors.type == Type.VEC4);

            const view = content.bufferViews[colors.viewIdx];
            const stride = view.stride ? view.stride : colors.typeSizeOf;
            const ubyte* data = view.buf.ptr + colors.offset;

            uint[] packed;
            packed.length = colors.count;

            float component(const ubyte* p, size_t index) const
            {
                with(ComponentType)
                switch(colors.componentType)
                {
                    case FLOAT:          return (cast(const float*) p)[index];
                    case UNSIGNED_BYTE:  return p[index] / 255.0f;
                    case UNSIGNED_SHORT: return (cast(const ushort*) p)[index] / 65535.0f;
                    default: assert(0);
                }
            }

            foreach(i; 0 .. colors.count)
            {
                const p = data + i * stride;
                const a = colors.type == Type.VEC4 ? component(p, 3) : 1.0f;
                packed[i] =
                    packColorComponent(component(p, 0)) |
                    (packColorComponent(component(p, 1)) << 8) |
                    (packColorComponent(component(p, 2)) << 16) |
                    (packColorComponent(a) << 24);
            }

            uplVert.colors = createVertexBuffer(device, packed, asset.gpuBuffs);
        }

        // Tangent data is only needed when a normal map samples it
        const hasTangents = hasNormals
            && hasTexCoords
            && hasNormalTexture(primitive.material)
            && ("TANGENT" in primitive.attributes) !is null;

        if(hasTangents)
        {
            const tangentIdx = primitive.attributes["TANGENT"].get!ushort;
            auto tangents = &accessors[tangentIdx];

            enforce(tangents.count > 0);
            debug assert(tangents.type == "VEC4");
            enforce(tangents.componentType == ComponentType.FLOAT);

            uplVert.tangents = content.getAccess!(Type.VEC4, Vector4f)(*tangents);
        }

        if(hasSkin && skinsBaked)
        {
            enforce(skinIdx >= 0, "a skinned primitive needs a node with a skin");

            const jointMatrices = content.skins[skinIdx].calculateJointMatrices(nodeTransforms);

            Vector3f[] bakedPositions;
            bakedPositions.length = vertexCount;

            auto positionRange = AccessRange!(Vector3f, false)(
                content.bufferViews[uplVert.vertices.viewIdx].buf,
                uplVert.vertices,
            );
            auto jointRange = AccessRange!(Vector4us, false)(
                content.bufferViews[uplVert.joints.viewIdx].buf,
                uplVert.joints,
            );
            auto weightRange = AccessRange!(Vector4f, false)(
                content.bufferViews[uplVert.weights.viewIdx].buf,
                uplVert.weights,
            );

            foreach(i; 0 .. vertexCount)
            {
                const p = positionRange.front;
                positionRange.popFront;
                const j = jointRange.front;
                jointRange.popFront;
                const w = weightRange.front;
                weightRange.popFront;

                const baked = Vector4f(p.x, p.y, p.z, 1) * skinMatrix(jointMatrices, j, w);
                bakedPositions[i] = Vector3f(baked.x, baked.y, baked.z);
            }

            if(hasNormals)
            {
                Vector3f[] bakedNormals;
                bakedNormals.length = vertexCount;

                auto normalRange = AccessRange!(Vector3f, false)(
                    content.bufferViews[uplVert.normals.viewIdx].buf,
                    uplVert.normals,
                );
                auto normalJointRange = AccessRange!(Vector4us, false)(
                    content.bufferViews[uplVert.joints.viewIdx].buf,
                    uplVert.joints,
                );
                auto normalWeightRange = AccessRange!(Vector4f, false)(
                    content.bufferViews[uplVert.weights.viewIdx].buf,
                    uplVert.weights,
                );

                foreach(i; 0 .. vertexCount)
                {
                    const n = normalRange.front;
                    normalRange.popFront;
                    const j = normalJointRange.front;
                    normalJointRange.popFront;
                    const w = normalWeightRange.front;
                    normalWeightRange.popFront;

                    const baked = Vector4f(n.x, n.y, n.z, 0) * skinMatrix(jointMatrices, j, w);
                    bakedNormals[i] = Vector3f(baked.x, baked.y, baked.z).normalized;
                }

                uplVert.normals = createVertexBuffer(device, bakedNormals, asset.gpuBuffs);
            }

            if(hasTangents)
            {
                Vector4f[] bakedTangents;
                bakedTangents.length = vertexCount;

                auto tangentRange = AccessRange!(Vector4f, false)(
                    content.bufferViews[uplVert.tangents.viewIdx].buf,
                    uplVert.tangents,
                );
                auto tangentJointRange = AccessRange!(Vector4us, false)(
                    content.bufferViews[uplVert.joints.viewIdx].buf,
                    uplVert.joints,
                );
                auto tangentWeightRange = AccessRange!(Vector4f, false)(
                    content.bufferViews[uplVert.weights.viewIdx].buf,
                    uplVert.weights,
                );

                foreach(i; 0 .. vertexCount)
                {
                    const t = tangentRange.front;
                    tangentRange.popFront;
                    const j = tangentJointRange.front;
                    tangentJointRange.popFront;
                    const w = tangentWeightRange.front;
                    tangentWeightRange.popFront;

                    const baked = Vector4f(t.x, t.y, t.z, 0) * skinMatrix(jointMatrices, j, w);
                    const n = Vector3f(baked.x, baked.y, baked.z).normalized;
                    bakedTangents[i] = Vector4f(n.x, n.y, n.z, t.w);
                }

                uplVert.tangents = createVertexBuffer(device, bakedTangents, asset.gpuBuffs);
            }

            uplVert.vertices = createVertexBuffer(device, bakedPositions, asset.gpuBuffs);

            // The baked positions replace the authored ones, so their bounds replace the accessor ones
            uplVert.aabb = pointsAabb(bakedPositions);
            hasSkin = false;
        }
        else
        {
            createGpuBufIfNeed(device, uplVert.vertices, VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);

            if(hasNormals)
                createGpuBufIfNeed(device, uplVert.normals, VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);

            if(hasTangents)
                createGpuBufIfNeed(device, uplVert.tangents, VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);

            if(hasSkin)
            {
                createGpuBufIfNeed(device, uplVert.joints, VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
                createGpuBufIfNeed(device, uplVert.weights, VK_BUFFER_USAGE_VERTEX_BUFFER_BIT);
            }
        }

        // Every mesh binds MATERIAL_JOINTS; without a skin the shader ignores it
        VkDescriptorBufferInfo jointsUboInfo = jointsUboInfos[skinIdx >= 0 ? skinIdx : 0];

        auto m = new PbrMesh(
            mesh.name,
            uplVert,
            allocator,
            materialBuffer,
            fakeTextureInfo,
            hasSkin,
            vertexFallback,
            jointsUboInfo,
        );

        applyGltfMaterial(m, primitive.material, texturesDescrInfos, hasTexCoords, hasTexCoords1, hasNormals, hasTangents, hasVertexColors, loadOptions);

        if(!hasSkin)
            addGeneratedLevels(device, m, uplVert);

        m.buildGeometry(asset.gpuBuffs);
        m.geometryReady = true;
        return m;
    }

    /// Adds coarser index lists to a static mesh, so a distant draw costs less
    private void addGeneratedLevels(LogicalDevice device, PbrMesh mesh, in MeshStreams streams)
    {
        if(streams.indices.accessor.count == 0 || streams.vertices.count == 0)
            return;

        auto positions = AccessRange!(Vector3f, false)(
            asset.gpuBuffs[streams.vertices.viewIdx].buffer.cpuBuf,
            streams.vertices,
        );

        Vector3f delegate(size_t) positionAt = (size_t i) => positions[i];

        const indexBuf = asset.gpuBuffs[streams.indices.accessor.viewIdx].buffer.cpuBuf;
        uint[] indices;

        if(streams.indices.indexType == VK_INDEX_TYPE_UINT16)
        {
            auto range = AccessRange!(ushort, false)(indexBuf, streams.indices.accessor);
            indices.reserve(range.length);

            foreach(value; range)
                indices ~= value;
        }
        else
        {
            auto range = AccessRange!(uint, false)(indexBuf, streams.indices.accessor);
            indices.reserve(range.length);

            foreach(value; range)
                indices ~= value;
        }

        auto levels = generateLevels(positionAt, streams.vertices.count, indices, streams.aabb);

        foreach(level; levels)
        {
            const accessor = createVertexBuffer(device, level.indices, asset.gpuBuffs,
                VK_BUFFER_USAGE_INDEX_BUFFER_BIT);
            mesh.geometry.addIndexLevel(accessor, VK_INDEX_TYPE_UINT32, level.error);
        }
    }

    private static bool hasNormalTexture(in Json json)
    {
        return json.type == Json.Type.object && ("normalTexture" in json) !is null;
    }

    private static ubyte packColorComponent(float value)
    {
        import std.algorithm: max, min;
        return cast(ubyte) (min(max(value, 0.0f), 1.0f) * 255.0f + 0.5f);
    }

    private static Matrix4x4f skinMatrix(
        const Matrix4x4f[] jointMatrices,
        Vector4us joints,
        Vector4f weights,
    )
    {
        Matrix4x4f result = jointMatrices[joints.x] * weights.x;
        result += jointMatrices[joints.y] * weights.y;
        result += jointMatrices[joints.z] * weights.z;
        result += jointMatrices[joints.w] * weights.w;

        return result;
    }

    private BufAccess createVertexBuffer(T)(
        LogicalDevice device,
        T[] data,
        ref BufferPieceOnGPU[] gpuBuffs,
        VkBufferUsageFlags usage = VK_BUFFER_USAGE_VERTEX_BUFFER_BIT,
    )
    {
        auto piece = new BufferPieceOnGPU;
        piece.buffer = new TransferBuffer(device, T.sizeof * data.length, usage);
        (cast(T[]) piece.buffer.cpuBuf)[] = data;
        gpuBuffs ~= piece;

        return BufAccess(cast(ptrdiff_t)(gpuBuffs.length - 1), 0, cast(ubyte) T.sizeof, cast(uint) data.length);
    }

    private auto createGpuBufIfNeed(LogicalDevice device, in BufAccess ac, VkBufferUsageFlags flags)
    {
        if(asset.gpuBuffs[ac.viewIdx] is null)
            asset.gpuBuffs[ac.viewIdx] = content.bufferViews[ac.viewIdx].createGPUBuffer(device, flags);

        return &asset.gpuBuffs[ac.viewIdx];
    }

    void refreshBuffers(VkCommandBuffer buf)
    {
        if(isAnimated)
        {
            if(playingClip >= 0)
            {
                animation.currTime = playingTime;
                animation.setPose(&animations[playingClip], baseNodeTranslations);

                if(blendRemaining > 0 && fadingClip >= 0)
                {
                    fading.currTime = fadingTime;
                    fading.setPose(&animations[fadingClip], baseNodeTranslations);

                    const float alpha = blendRemaining >= blendDuration
                        ? 0
                        : 1 - blendRemaining / blendDuration;

                    foreach(i; 0 .. animation.perNodeTranslations.length)
                        animation.perNodeTranslations[i] = blendTrans(
                            fading.perNodeTranslations[i],
                            animation.perNodeTranslations[i],
                            alpha,
                        );
                }
            }
            else
            {
                // No clip was chosen, so the model walks its last one on its own
                animation.currTime += 0.005;
                applyAnimation();
            }

            if(rootMotionNode >= 0)
            {
                auto root = &animation.perNodeTranslations[rootMotionNode];
                root.transl.x = 0;
                root.transl.z = 0;
            }

            refreshAllSceneTransforms;
        }

        refreshSkinMatrices(buf);

        foreach(e; meshes)
            e.refreshBuffers(buf);
    }

    private void applyAnimation()
    {
        animation.setPose(&animations[$-1], baseNodeTranslations);
    }

    /// Number of glTF scenes in the file.
    size_t sceneCount() const
    {
        return sceneRoots.length;
    }

    private Node sceneRoot(size_t index)
    {
        import std.exception: enforce;

        enforce(index < sceneRoots.length, "glTF scene index out of range");
        return sceneRoots[index];
    }

    /// Triangles of the meshes this scene actually draws, counted once.
    size_t sceneTriangleCount(size_t index)
    {
        size_t triangles;
        walkTree!Node(sceneRoot(index), Matrix4x4f.identity,
            n => n.trans.calcMatrix, (n, world, local) {
                if(n.meshIdx >= 0 && n.meshIdx < content.meshes.length)
                    foreach(primitive; content.meshes[n.meshIdx].primitives)
                    {
                        const size_t count = primitive.indicesAccessorIdx >= 0
                            ? accessors[primitive.indicesAccessorIdx].count
                            : cast(size_t) primitive.attributes["POSITION"].get!uint;
                        triangles += count / 3;
                    }
                return Walk.descend;
            });
        return triangles;
    }

    /// Number of nodes with meshes reachable from this scene.
    size_t sceneNodeCount(size_t index)
    {
        size_t count;
        walkTree!Node(sceneRoot(index), Matrix4x4f.identity,
            n => n.trans.calcMatrix, (n, world, local) {
                if(n.meshes.length)
                    ++count;
                return Walk.descend;
            });
        return count;
    }

    private void refreshAllSceneTransforms()
    {
        foreach(root; sceneRoots)
            root.refreshTransFromRootValues;
    }

    bool isBlended() const
    {
        if(plainShading)
            return false;

        foreach(mesh; meshes)
            if(mesh.alphaMode == AlphaMode.blend)
                return true;

        return false;
    }

    void drawingBufferFilling(
        VkCommandBuffer buf,
        Matrix4x4f trans,
        VkDescriptorSet frameSet,
        DrawPhase phase,
    )
    {
        drawingBufferFilling(buf, trans, frameSet, phase, 0);
    }

    /// A non-negative `ghostAlpha` draws the model with a translucent shader
    /// variant; the multiplier reaches its fragment stage as a push constant.
    void drawingBufferFilling(
        VkCommandBuffer buf,
        Matrix4x4f trans,
        VkDescriptorSet frameSet,
        DrawPhase phase,
        size_t sceneIndex,
        float ghostAlpha = -1,
    )
    {
        static struct MeshDraw
        {
            MeshClass mesh;
            Matrix4x4f trans;
            float depth;
        }

        MeshDraw[] draws;
        const bool ghost = ghostAlpha >= 0;
        // The node chain is what `applyWinding` baked into `mesh.mirrored`
        const placedMirror = trans.mirrors;
        auto root = sceneRoot(sceneIndex);

        walkTree!Node(root, trans, n => n.trans.calcMatrix, (n, world, local) {
            debug
                foreach(mesh; n.meshes)
                    assert(mesh.mirrored == (world.mirrors != placedMirror),
                        "mesh winding does not match its transform");

            foreach(mesh; n.meshes)
            {
                //TODO: cull skinned meshes by their posed bounds
                if(!mesh.hasSkin && !isVisible(mesh.localAABB, world))
                    continue;

                const clip = Vector4f(0, 0, 0, 1) * world;
                draws ~= MeshDraw(mesh, world, clip.w);
            }

            return Walk.descend;
        });

        // Back to front only matters for the in-place blend path
        if(phase == DrawPhase.blended)
            draws.sort!((a, b) => a.depth > b.depth);

        if(phase == DrawPhase.surface || phase == DrawPhase.shadow || phase == DrawPhase.custom)
        {
            MeshClass[] order;
            Matrix4x4f[][MeshClass] groups;

            foreach(draw; draws)
            {
                if(!matchesPhase(draw.mesh, phase, ghost))
                    continue;

                //TODO: batch skinned meshes that share a pose
                if(draw.mesh.hasSkin)
                {
                    draw.mesh.draw(buf, selectPipeline(draw.mesh, phase, buf, ghostAlpha), draw.trans, frameSet);
                    continue;
                }

                if(auto group = draw.mesh in groups)
                    *group ~= draw.trans;
                else
                {
                    order ~= draw.mesh;
                    groups[draw.mesh] = [draw.trans];
                }
            }

            foreach(mesh; order)
                mesh.drawBatch(buf, selectPipeline(mesh, phase, buf, ghostAlpha), groups[mesh], frameSet);
        }
        else
            foreach(draw; draws)
                if(matchesPhase(draw.mesh, phase, ghost))
                    draw.mesh.draw(buf, selectPipeline(draw.mesh, phase, buf, ghostAlpha), draw.trans, frameSet);
    }

    private static DrawSubject drawSubject(const MeshClass mesh, DrawPhase phase, bool ghost = false)
    {
        const blended = !plainShading && (ghost || mesh.alphaMode == AlphaMode.blend);
        const transmissive = !plainShading && mesh.material.transmission.x > 0.0f;
        const ownPass = transmissive && transmissionPass;

        return DrawSubject(
            phase,
            PbrProfile.gltf,
            mesh.alphaMode,
            !blended && !ownPass,
            mesh.doubleSided,
            mesh.hasSkin,
            !plainShading && mesh.material.mode == MaterialMode.pbr,
        );
    }

    private static bool matchesPhase(const MeshClass mesh, DrawPhase phase, bool ghost = false)
    {
        if(ghost)
            return phase == DrawPhase.blended;

        const blended = !plainShading && mesh.alphaMode == AlphaMode.blend;
        const transmissive = !plainShading && mesh.material.transmission.x > 0.0f;
        // Without its own pass, a transmissive mesh draws where the opaque ones do
        const ownPass = transmissive && transmissionPass;

        if(phase == DrawPhase.custom)
            return activeCustomPass !is null && activeCustomPass.claims(drawSubject(mesh, phase));

        if(phase == DrawPhase.transmission)
            return transmissive;

        if(phase == DrawPhase.blended)
            return blended && !ownPass;

        if(phase == DrawPhase.shadow)
            return !blended && !transmissive &&
                (mesh.alphaMode == AlphaMode.opaque || mesh.alphaMode == AlphaMode.mask);

        return !blended && !ownPass;
    }

    private LazyPipeline* selectPipelineSlot(
        const MeshClass mesh,
        DrawPhase phase,
        LightingMode mode = lightingMode,
        bool oit = oitPass,
        bool ghost = false,
    )
    {
        if(phase == DrawPhase.shadow)
            return mesh.alphaMode == AlphaMode.mask
                ? (mesh.hasSkin ? &pipelines.skinnedMaskShadow : &pipelines.unskinnedMaskShadow)
                : (mesh.hasSkin ? &pipelines.skinnedShadow : &pipelines.unskinnedShadow);

        auto modes = mesh.hasSkin ? &pipelines.skinned : &pipelines.unskinned;

        if(plainShading && !ghost)
            return mesh.doubleSided ? &modes.lit.doubleSided : &modes.lit.opaque;

        if(mesh.material.mode == MaterialMode.unlit || mode == LightingMode.unlit)
            return selectVariantSlot(modes.unlit, mesh, oit, ghost);

        if(mesh.material.mode == MaterialMode.lit)
            return selectVariantSlot(modes.lit, mesh, oit, ghost);

        auto pbr = mesh.material.needsExtendedShading ? &modes.pbr : &modes.pbrCore;

        auto variants = mode == LightingMode.analytic ? &pbr.analytic
            : mode == LightingMode.none ? &pbr.none
            : &pbr.ibl;

        // A mesh may request a depth-biased surface for coplanar geometry.
        if(phase == DrawPhase.surface && mesh.depthBiasedSurface)
            return mesh.doubleSided ? &variants.depthBiasedDoubleSided
                                    : &variants.depthBiasedOpaque;

        return selectVariantSlot(*variants, mesh, oit, ghost);
    }

    private static LazyPipeline* selectVariantSlot(ref PbrPipelineVariants variants, const MeshClass mesh, bool oit, bool ghost = false)
    {
        if(ghost)
            return mesh.doubleSided ? &variants.doubleSidedGhostBlend : &variants.ghostBlend;

        if(mesh.alphaMode == AlphaMode.blend)
        {
            if(oit)
                return mesh.doubleSided ? &variants.doubleSidedOit : &variants.oit;

            return mesh.doubleSided ? &variants.doubleSidedBlend : &variants.blend;
        }

        return mesh.doubleSided ? &variants.doubleSided : &variants.opaque;
    }

    /// Resolves the pipeline of one draw; an active pass may claim it and
    /// leaves its data in the command buffer for the draw that follows
    private GraphicsPipelineCfg selectPipeline(const MeshClass mesh, DrawPhase phase, VkCommandBuffer buf,
        float ghostAlpha = -1)
    {
        const bool ghost = ghostAlpha >= 0;

        // A pass-data block would overwrite the ghost multiplier at the same offset.
        if(!ghost && activeCustomPass !is null)
        {
            auto over = activeCustomPass.overridePipeline(drawSubject(mesh, phase, ghost));

            if(over.claimed)
            {
                auto cfg = over.pipeline.get(mesh.name);

                if(over.data.length)
                    vkCmdPushConstants(buf, cfg.pipelineLayout, VK_SHADER_STAGE_FRAGMENT_BIT,
                        passDataOffset, cast(uint) over.data.length, cast(void*) over.data.ptr);

                return cfg;
            }
        }

        auto cfg = selectPipelineSlot(mesh, phase, lightingMode, oitPass, ghost).get(mesh.name);

        if(ghost)
            vkCmdPushConstants(buf, cfg.pipelineLayout, VK_SHADER_STAGE_FRAGMENT_BIT,
                passDataOffset, float.sizeof, &ghostAlpha);

        return cfg;
    }

    void warmPipelines(bool shadows)
    {
        foreach(mesh; meshes)
        {
            foreach(mode; [LightingMode.ibl, LightingMode.analytic, LightingMode.none, LightingMode.unlit])
                foreach(oit; [true, false])
                {
                    if(matchesPhase(mesh, DrawPhase.surface))
                        selectPipelineSlot(mesh, DrawPhase.surface, mode, oit).request();

                    if(matchesPhase(mesh, DrawPhase.transmission))
                        selectPipelineSlot(mesh, DrawPhase.transmission, mode, oit).request();

                    if(matchesPhase(mesh, DrawPhase.blended))
                        selectPipelineSlot(mesh, DrawPhase.blended, mode, oit).request();
                }

            if(shadows && matchesPhase(mesh, DrawPhase.shadow))
                selectPipelineSlot(mesh, DrawPhase.shadow).request();
        }
    }

    protected void uploadSkinMatricesStatic(scope VkCommandBuffer commandBuffer)
    {
    }

    protected void refreshSkinMatrices(VkCommandBuffer buf)
    {
        foreach(ref buffer; jointMatricesBufs)
            buffer.recordUpload(buf);
    }
}

class SkinnedGlTF : GlTF
{
    package this(
        PbrPipelines pipelines,
        DescriptorAllocator allocator,
        MaterialBuffer materialBuffer,
        LogicalDevice device,
        GltfAsset asset,
        Texture fakeTexture,
        VkBuffer vertexFallback,
        GltfLoadOptions loadOptions,
    )
    {
        super(pipelines, allocator, materialBuffer, device, asset, fakeTexture, vertexFallback, loadOptions);
    }

    protected override void initJointMatricesBuffer(LogicalDevice device, LoaderNode[] nodes)
    {
        nodeTransforms.length = nodes.length;

        // A skin is placed by the node that references it, so its inverse is
        // taken from the first such node
        foreach(i, ref node; nodes)
            if(node.skinIdx >= 0 && content.skins[node.skinIdx].skinRootNodeIdx < 0)
                content.skins[node.skinIdx].skinRootNodeIdx = cast(int) i;

        jointMatricesBufs.length = content.skins.length;
        jointsUboInfos.length = content.skins.length;

        foreach(i, ref skin; content.skins)
        {
            auto buffer = createJointMatricesBuf(device, skin.nodesIndices.length);
            assert(buffer.length > 0);

            jointMatricesBufs[i] = buffer;
            jointsUboInfos[i] = jointMatricesInfo(buffer);
        }
    }

    protected override void setupNodeTransFromRoot(Node node, size_t idx)
    {
        node.transFromRoot = &nodeTransforms[idx];
    }

    protected override void refreshSkinMatrices(VkCommandBuffer buf)
    {
        if(skinsBaked)
            return;

        recalcSkin();

        foreach(ref buffer; jointMatricesBufs)
            buffer.recordUpload(buf);
    }

    private void recalcSkin()
    {
        // TODO: move animated skin matrix updates to the GPU.
        assert(content.skins.length > 0);

        foreach(i, ref skin; content.skins)
        {
            assert(jointMatricesBufs[i].length > 0);
            jointMatricesBufs[i].cpuBuf[0 .. $] = skin.calculateJointMatrices(nodeTransforms);
        }
    }
}

/// Uses GPU to calculate skin joints
class SkinnedGlTF_skinJointsGPU : SkinnedGlTF
{
    package SkinMatrices[] skinMatrices;

    package this(
        PbrPipelines pipelines,
        DescriptorAllocator allocator,
        MaterialBuffer materialBuffer,
        LogicalDevice device,
        GltfAsset asset,
        Texture fakeTexture,
        VkBuffer vertexFallback,
        GltfLoadOptions loadOptions,
    )
    {
        super(pipelines, allocator, materialBuffer, device, asset, fakeTexture, vertexFallback, loadOptions);
    }

    protected override void initJointMatricesBuffer(LogicalDevice device, LoaderNode[] nodes)
    {
        super.initJointMatricesBuffer(device, nodes);

        if(skinsBaked)
            return;

        skinMatrices.length = content.skins.length;

        foreach(i, ref skin; content.skins)
        {
            Matrix4x4f[] invBindArr;
            invBindArr.length = skin.inverseBindMatrices.length;
            foreach(j; 0 .. invBindArr.length)
                invBindArr[j] = skin.inverseBindMatrices[j];

            skinMatrices[i] = new SkinMatrices(
                device,
                pipelines.factory,
                cast(uint) nodes.length,
                skin.nodesIndices,
                invBindArr,
                jointMatricesBufs[i].gpuBuffer,
                jointMatricesBufs[i].length,
            );
        }
    }

    protected override void refreshSkinMatrices(VkCommandBuffer buf)
    {
        if(skinsBaked)
            return;

        foreach(i, ref skin; content.skins)
        {
            Matrix4x4f skinRootInverse = Matrix4x4f.identity;
            if(skin.skinRootNodeIdx >= 0)
                skinRootInverse = nodeTransforms[skin.skinRootNodeIdx].inverse;

            skinMatrices[i].setTransFromRoot(nodeTransforms);
            skinMatrices[i].run(buf, skinRootInverse);
        }
    }

    protected override void uploadSkinMatricesStatic(scope VkCommandBuffer commandBuffer)
    {
        foreach(ref matrices; skinMatrices)
            if(matrices)
                matrices.recordStatic(commandBuffer);
    }

    /// Debug-only: downloads GPU-computed joint matrices and compares them against the CPU path.
    /// Must be called after submitting the command buffer that records `refreshBuffers`.
    version(assert)
    void debugVerifySkinJoints(LogicalDevice device, CommandPool commandPool, scope ref VkCommandBuffer commandBuffer)
    {
        if(skinsBaked)
            return;

        import std.math: abs;
        import std.algorithm: max;

        enum maxAllowedError = 1e-4;

        foreach(i, ref skin; content.skins)
        {
            jointMatricesBufs[i].downloadImmediate(commandPool, commandBuffer);

            auto gpuData = cast(const(float)[]) jointMatricesBufs[i].cpuBuf;
            auto cpuData = cast(const(float)[]) skin.calculateJointMatrices(nodeTransforms);

            assert(gpuData.length == cpuData.length);

            foreach(j; 0 .. gpuData.length)
            {
                const err = abs(gpuData[j] - cpuData[j]);
                assert(err < maxAllowedError, "joint matrix error " ~ err.to!string ~ " at " ~ j.to!string);
            }
        }
    }
}

///
alias Vector4us = Vector!(ushort, 4);
