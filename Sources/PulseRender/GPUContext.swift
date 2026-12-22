import Foundation
import Metal
import CoreVideo
import PulseCore

/// Device, queue, compiled pipelines and the CoreVideo texture cache.
///
/// Synchronization: every property is immutable after `init`; Metal devices,
/// queues and pipeline states are thread-safe, and `CVMetalTextureCache` is
/// safe to use from multiple threads.
final class GPUContext: @unchecked Sendable {
    static let pixelFormat: MTLPixelFormat = .bgra8Unorm

    let device: MTLDevice
    let queue: MTLCommandQueue
    /// Indexed by `GeneratorKind.shaderIndex`.
    let generatorPipelines: [MTLRenderPipelineState]
    let mediaPipeline: MTLRenderPipelineState
    let fxPipeline: MTLRenderPipelineState
    let ledPipeline: MTLRenderPipelineState
    let presentPipeline: MTLRenderPipelineState
    let stageSamplePipeline: MTLRenderPipelineState
    let bloomDownPipeline: MTLRenderPipelineState
    let bloomBlurPipeline: MTLRenderPipelineState
    /// Alpha-blended (preview overlay only).
    let outlinePipeline: MTLRenderPipelineState
    let testPatternPipeline: MTLRenderPipelineState
    /// Projection mapping (alpha-blended): warped surfaces and alignment lines.
    let surfacePipeline: MTLRenderPipelineState
    let aidPipeline: MTLRenderPipelineState
    let textureCache: CVMetalTextureCache

    init() throws {
        guard let device = MTLCreateSystemDefaultDevice() else { throw RenderEngineError.noMetalDevice }
        // Layer compositing uses programmable blending (framebuffer fetch).
        guard device.supportsFamily(.apple7) else { throw RenderEngineError.unsupportedGPU(device.name) }
        guard let queue = device.makeCommandQueue(maxCommandBufferCount: 64) else {
            throw RenderEngineError.resource("command queue")
        }
        queue.label = "PulseRender"
        self.device = device
        self.queue = queue

        let options = MTLCompileOptions()
        options.languageVersion = .version3_0
        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: ShaderSource.all, options: options)
        } catch {
            throw RenderEngineError.shaderCompilation(log: (error as NSError).localizedDescription)
        }

        // Build every pipeline in parallel (each is a backend compile).
        struct Spec { let fragment: String; let formats: [MTLPixelFormat]; var blended = false; var vertex = "fullscreen_vertex" }
        let single = [GPUContext.pixelFormat]
        var specs = GeneratorKind.allCases.map { Spec(fragment: "\($0.rawValue)_frag", formats: single) }
        specs.append(Spec(fragment: "media_frag", formats: single))
        specs.append(Spec(fragment: "fx_frag", formats: [GPUContext.pixelFormat, GPUContext.pixelFormat]))
        specs.append(Spec(fragment: "led_frag", formats: single))
        specs.append(Spec(fragment: "present_frag", formats: single))
        specs.append(Spec(fragment: "stage_sample_frag", formats: single))
        specs.append(Spec(fragment: "outline_frag", formats: single, blended: true))
        specs.append(Spec(fragment: "bloom_down_frag", formats: single))
        specs.append(Spec(fragment: "bloom_blur_frag", formats: single))
        specs.append(Spec(fragment: "test_pattern_frag", formats: single))
        specs.append(Spec(fragment: "surface_frag", formats: single, blended: true, vertex: "surface_vertex"))
        specs.append(Spec(fragment: "aid_frag", formats: single, blended: true, vertex: "aid_vertex"))

        final class Results: @unchecked Sendable {
            // Guarded by `lock`; written once per index from concurrentPerform.
            let lock = UnfairLock()
            var states: [Result<MTLRenderPipelineState, RenderEngineError>?]
            init(count: Int) { states = Array(repeating: nil, count: count) }
        }
        let results = Results(count: specs.count)
        let specsCopy = specs
        let lib = library
        DispatchQueue.concurrentPerform(iterations: specsCopy.count) { i in
            let spec = specsCopy[i]
            let result: Result<MTLRenderPipelineState, RenderEngineError>
            if let vertex = lib.makeFunction(name: spec.vertex), let fragment = lib.makeFunction(name: spec.fragment) {
                let desc = MTLRenderPipelineDescriptor()
                desc.label = spec.fragment
                desc.vertexFunction = vertex
                desc.fragmentFunction = fragment
                for (j, format) in spec.formats.enumerated() {
                    desc.colorAttachments[j].pixelFormat = format
                    let ca = desc.colorAttachments[j]!
                    ca.isBlendingEnabled = spec.blended
                    if spec.blended {
                        ca.sourceRGBBlendFactor = .sourceAlpha
                        ca.destinationRGBBlendFactor = .oneMinusSourceAlpha
                        ca.sourceAlphaBlendFactor = .one
                        ca.destinationAlphaBlendFactor = .oneMinusSourceAlpha
                    }
                }
                do {
                    result = .success(try device.makeRenderPipelineState(descriptor: desc))
                } catch {
                    result = .failure(.pipeline(function: spec.fragment, message: (error as NSError).localizedDescription))
                }
            } else {
                result = .failure(.pipeline(function: spec.fragment, message: "function not found in library"))
            }
            results.lock.withLock { results.states[i] = result }
        }
        var states: [MTLRenderPipelineState] = []
        for r in results.states {
            switch r {
            case .success(let s): states.append(s)
            case .failure(let e): throw e
            case nil: throw RenderEngineError.resource("pipeline")
            }
        }
        let g = GeneratorKind.allCases.count
        generatorPipelines = Array(states[0..<g])
        mediaPipeline = states[g]
        fxPipeline = states[g + 1]
        ledPipeline = states[g + 2]
        presentPipeline = states[g + 3]
        stageSamplePipeline = states[g + 4]
        outlinePipeline = states[g + 5]
        bloomDownPipeline = states[g + 6]
        bloomBlurPipeline = states[g + 7]
        testPatternPipeline = states[g + 8]
        surfacePipeline = states[g + 9]
        aidPipeline = states[g + 10]

        var cache: CVMetalTextureCache?
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &cache)
        guard let cache else { throw RenderEngineError.resource("CVMetalTextureCache") }
        textureCache = cache
    }

    func makeTarget(width: Int, height: Int, label: String) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(pixelFormat: GPUContext.pixelFormat,
                                                            width: max(1, width), height: max(1, height),
                                                            mipmapped: false)
        desc.usage = [.renderTarget, .shaderRead]
        desc.storageMode = .private
        let t = device.makeTexture(descriptor: desc)
        t?.label = label
        return t
    }
}
