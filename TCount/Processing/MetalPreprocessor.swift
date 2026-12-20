import Foundation
import Metal
import CoreVideo
#if canImport(TCountCore)
import TCountCore
#endif

/// GPU path for per-frame tone mapping, luma extraction, and depth alignment.
final class MetalPreprocessor: @unchecked Sendable {
    struct ToneUniforms {
        var gain: Float
        var shadowLift: Float
        var highlightCompress: Float
        var localContrast: Float
        var flickerCompensation: Float
        var denoise: Float
        var clipLimit: Float
        var colorCastR: Float
        var colorCastG: Float
        var colorCastB: Float
        var width: UInt32
        var height: UInt32
        var tileSize: UInt32
        var videoRange: UInt32
        var srcWidth: UInt32
        var srcHeight: UInt32
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let toneScalePSO: MTLComputePipelineState
    private let toneScaleYCbCrPSO: MTLComputePipelineState
    private let depthPSO: MTLComputePipelineState
    private var textureCache: CVMetalTextureCache?
    private var bufferPool: CVPixelBufferPool?
    private var poolWidth = 0
    private var poolHeight = 0

    private(set) var lastLumaMean: Float = 0.5
    private var meanHistory: [Float] = []

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        let library: MTLLibrary
        if let compiled = try? device.makeDefaultLibrary(bundle: .main) {
            library = compiled
        } else if let compiled = try? device.makeLibrary(source: ShaderSource.metal, options: nil) {
            library = compiled
        } else {
            return nil
        }
        guard let toneFn = library.makeFunction(name: "adaptiveToneScale"),
              let toneYFn = library.makeFunction(name: "adaptiveToneScaleBiPlanar"),
              let depthFn = library.makeFunction(name: "alignDepthToRGB"),
              let toneScalePSO = try? device.makeComputePipelineState(function: toneFn),
              let toneScaleYCbCrPSO = try? device.makeComputePipelineState(function: toneYFn),
              let depthPSO = try? device.makeComputePipelineState(function: depthFn) else {
            return nil
        }
        self.toneScalePSO = toneScalePSO
        self.toneScaleYCbCrPSO = toneScaleYCbCrPSO
        self.depthPSO = depthPSO
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
    }

    /// Convert, tone-map, and downscale into a reused 640 px BGRA buffer in one GPU pass.
    func prepareDetectionBuffer(
        pixelBuffer: CVPixelBuffer,
        stats: LightingStats,
        maxSide: Int = 640
    ) -> CVPixelBuffer {
        guard let cache = textureCache else { return pixelBuffer }
        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        let size = DetectionScale.detectionSize(fullWidth: srcW, fullHeight: srcH, maxSide: maxSide)
        guard let enhanced = pooledBuffer(width: size.width, height: size.height) else { return pixelBuffer }

        var dstTexRef: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, enhanced, nil,
            .bgra8Unorm, size.width, size.height, 0, &dstTexRef
        )
        guard let dstTexRef, let dstTex = CVMetalTextureGetTexture(dstTexRef),
              let command = queue.makeCommandBuffer() else {
            return pixelBuffer
        }

        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)
        let tone = LightingMath.toneParameters(for: stats)
        let videoRange = format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange
        var uniforms = ToneUniforms(
            gain: tone.gain,
            shadowLift: tone.shadowLift,
            highlightCompress: tone.highlightCompress,
            localContrast: tone.localContrast,
            flickerCompensation: tone.flickerCompensation,
            denoise: tone.denoise,
            clipLimit: tone.clipLimit,
            colorCastR: stats.colorCastR,
            colorCastG: stats.colorCastG,
            colorCastB: stats.colorCastB,
            width: UInt32(size.width),
            height: UInt32(size.height),
            tileSize: stats.mixedLighting ? 12 : 16,
            videoRange: videoRange ? 1 : 0,
            srcWidth: UInt32(srcW),
            srcHeight: UInt32(srcH)
        )

        let biPlanar = format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange
            || format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange

        if biPlanar {
            var yRef: CVMetalTexture?
            var cRef: CVMetalTexture?
            let yW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 0)
            let yH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 0)
            let cW = CVPixelBufferGetWidthOfPlane(pixelBuffer, 1)
            let cH = CVPixelBufferGetHeightOfPlane(pixelBuffer, 1)
            CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil,
                .r8Unorm, yW, yH, 0, &yRef
            )
            CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil,
                .rg8Unorm, cW, cH, 1, &cRef
            )
            guard let yRef, let cRef,
                  let yTex = CVMetalTextureGetTexture(yRef),
                  let cTex = CVMetalTextureGetTexture(cRef),
                  let encoder = command.makeComputeCommandEncoder() else {
                return pixelBuffer
            }
            encoder.setComputePipelineState(toneScaleYCbCrPSO)
            encoder.setTexture(yTex, index: 0)
            encoder.setTexture(cTex, index: 1)
            encoder.setTexture(dstTex, index: 2)
            encoder.setBytes(&uniforms, length: MemoryLayout<ToneUniforms>.stride, index: 0)
            dispatch(encoder: encoder, pipeline: toneScaleYCbCrPSO, width: size.width, height: size.height)
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            _ = yRef
            _ = cRef
        } else {
            var srcTexRef: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil,
                .bgra8Unorm, srcW, srcH, 0, &srcTexRef
            )
            guard let srcTexRef, let srcTex = CVMetalTextureGetTexture(srcTexRef),
                  let encoder = command.makeComputeCommandEncoder() else {
                return pixelBuffer
            }
            encoder.setComputePipelineState(toneScalePSO)
            encoder.setTexture(srcTex, index: 0)
            encoder.setTexture(dstTex, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<ToneUniforms>.stride, index: 0)
            dispatch(encoder: encoder, pipeline: toneScalePSO, width: size.width, height: size.height)
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            _ = srcTexRef
        }

        recordMean(stats.mean)
        _ = dstTexRef
        return enhanced
    }

    private func pooledBuffer(width: Int, height: Int) -> CVPixelBuffer? {
        if bufferPool == nil || poolWidth != width || poolHeight != height {
            let attrs: [String: Any] = [
                kCVPixelBufferPixelFormatTypeKey as String: kCVPixelFormatType_32BGRA,
                kCVPixelBufferWidthKey as String: width,
                kCVPixelBufferHeightKey as String: height,
                kCVPixelBufferMetalCompatibilityKey as String: true,
                kCVPixelBufferIOSurfacePropertiesKey as String: [:] as [String: Any],
                kCVPixelBufferPoolMinimumBufferCountKey as String: 3
            ]
            var pool: CVPixelBufferPool?
            CVPixelBufferPoolCreate(kCFAllocatorDefault, nil, attrs as CFDictionary, &pool)
            bufferPool = pool
            poolWidth = width
            poolHeight = height
        }
        guard let bufferPool else { return nil }
        var buffer: CVPixelBuffer?
        let status = CVPixelBufferPoolCreatePixelBuffer(kCFAllocatorDefault, bufferPool, &buffer)
        return status == kCVReturnSuccess ? buffer : nil
    }

    func alignDepth(_ depth: MTLTexture, rgbWidth: Int, rgbHeight: Int) -> MTLTexture? {
        let desc = MTLTextureDescriptor.texture2DDescriptor(
            pixelFormat: .r32Float, width: rgbWidth, height: rgbHeight, mipmapped: false
        )
        desc.usage = [.shaderRead, .shaderWrite]
        guard let out = device.makeTexture(descriptor: desc),
              let command = queue.makeCommandBuffer(),
              let encoder = command.makeComputeCommandEncoder() else { return nil }
        var size = SIMD2<UInt32>(UInt32(rgbWidth), UInt32(rgbHeight))
        encoder.setComputePipelineState(depthPSO)
        encoder.setTexture(depth, index: 0)
        encoder.setTexture(out, index: 1)
        encoder.setBytes(&size, length: MemoryLayout<SIMD2<UInt32>>.stride, index: 0)
        dispatch(encoder: encoder, pipeline: depthPSO, width: rgbWidth, height: rgbHeight)
        encoder.endEncoding()
        command.commit()
        command.waitUntilCompleted()
        return out
    }

    func recentMeans() -> [Float] { meanHistory }

    private func recordMean(_ mean: Float) {
        lastLumaMean = mean
        meanHistory.append(mean)
        if meanHistory.count > 12 { meanHistory.removeFirst(meanHistory.count - 12) }
    }

    private func dispatch(encoder: MTLComputeCommandEncoder, pipeline: MTLComputePipelineState, width: Int, height: Int) {
        let w = pipeline.threadExecutionWidth
        let h = max(1, pipeline.maxTotalThreadsPerThreadgroup / w)
        let threads = MTLSize(width: w, height: h, depth: 1)
        let groups = MTLSize(
            width: (width + w - 1) / w,
            height: (height + h - 1) / h,
            depth: 1
        )
        encoder.dispatchThreadgroups(groups, threadsPerThreadgroup: threads)
    }
}
