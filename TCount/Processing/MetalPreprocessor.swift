import Foundation
import Metal
import MetalPerformanceShaders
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
    }

    let device: MTLDevice
    private let queue: MTLCommandQueue
    private let tonePSO: MTLComputePipelineState
    private let toneYCbCrPSO: MTLComputePipelineState
    private let lumaPSO: MTLComputePipelineState
    private let depthPSO: MTLComputePipelineState
    private var textureCache: CVMetalTextureCache?
    private let blur: MPSImageGaussianBlur
    private let scaler: MPSImageBilinearScale

    private(set) var lastLumaMean: Float = 0.5
    private var meanHistory: [Float] = []

    init?() {
        guard let device = MTLCreateSystemDefaultDevice(),
              let queue = device.makeCommandQueue() else { return nil }
        self.device = device
        self.queue = queue
        self.blur = MPSImageGaussianBlur(device: device, sigma: 1.1)
        self.scaler = MPSImageBilinearScale(device: device)

        let library: MTLLibrary
        if let compiled = try? device.makeDefaultLibrary(bundle: .main) {
            library = compiled
        } else if let compiled = try? device.makeLibrary(source: ShaderSource.metal, options: nil) {
            library = compiled
        } else {
            return nil
        }
        guard let toneFn = library.makeFunction(name: "adaptiveTone"),
              let toneYFn = library.makeFunction(name: "adaptiveToneBiPlanar"),
              let lumaFn = library.makeFunction(name: "extractLuma"),
              let depthFn = library.makeFunction(name: "alignDepthToRGB"),
              let tonePSO = try? device.makeComputePipelineState(function: toneFn),
              let toneYCbCrPSO = try? device.makeComputePipelineState(function: toneYFn),
              let lumaPSO = try? device.makeComputePipelineState(function: lumaFn),
              let depthPSO = try? device.makeComputePipelineState(function: depthFn) else {
            return nil
        }
        self.tonePSO = tonePSO
        self.toneYCbCrPSO = toneYCbCrPSO
        self.lumaPSO = lumaPSO
        self.depthPSO = depthPSO
        CVMetalTextureCacheCreate(kCFAllocatorDefault, nil, device, nil, &textureCache)
    }

    /// Returns an enhanced BGRA pixel buffer. Falls back to the source buffer if GPU work fails.
    func enhance(
        pixelBuffer: CVPixelBuffer,
        stats: LightingStats
    ) -> CVPixelBuffer {
        guard let cache = textureCache else { return pixelBuffer }
        let width = CVPixelBufferGetWidth(pixelBuffer)
        let height = CVPixelBufferGetHeight(pixelBuffer)
        let format = CVPixelBufferGetPixelFormatType(pixelBuffer)

        var enhanced: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        CVPixelBufferCreate(
            kCFAllocatorDefault, width, height,
            kCVPixelFormatType_32BGRA, attrs as CFDictionary, &enhanced
        )
        guard let enhanced else { return pixelBuffer }
        var dstTexRef: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, enhanced, nil,
            .bgra8Unorm, width, height, 0, &dstTexRef
        )
        guard let dstTexRef, let dstTex = CVMetalTextureGetTexture(dstTexRef),
              let command = queue.makeCommandBuffer() else {
            return pixelBuffer
        }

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
            width: UInt32(width),
            height: UInt32(height),
            tileSize: stats.mixedLighting ? 24 : 32,
            videoRange: videoRange ? 1 : 0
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
            encoder.setComputePipelineState(toneYCbCrPSO)
            encoder.setTexture(yTex, index: 0)
            encoder.setTexture(cTex, index: 1)
            encoder.setTexture(dstTex, index: 2)
            encoder.setBytes(&uniforms, length: MemoryLayout<ToneUniforms>.stride, index: 0)
            dispatch(encoder: encoder, pipeline: toneYCbCrPSO, width: width, height: height)
            encoder.endEncoding()
            // Keep plane texture refs alive until the GPU finishes.
            command.commit()
            command.waitUntilCompleted()
            _ = yRef
            _ = cRef
        } else {
            var srcTexRef: CVMetalTexture?
            CVMetalTextureCacheCreateTextureFromImage(
                kCFAllocatorDefault, cache, pixelBuffer, nil,
                .bgra8Unorm, width, height, 0, &srcTexRef
            )
            guard let srcTexRef, let srcTex = CVMetalTextureGetTexture(srcTexRef),
                  let encoder = command.makeComputeCommandEncoder() else {
                return pixelBuffer
            }
            encoder.setComputePipelineState(tonePSO)
            encoder.setTexture(srcTex, index: 0)
            encoder.setTexture(dstTex, index: 1)
            encoder.setBytes(&uniforms, length: MemoryLayout<ToneUniforms>.stride, index: 0)
            dispatch(encoder: encoder, pipeline: tonePSO, width: width, height: height)
            encoder.endEncoding()
            command.commit()
            command.waitUntilCompleted()
            _ = srcTexRef
        }

        if stats.veryDark {
            let desc = MTLTextureDescriptor.texture2DDescriptor(
                pixelFormat: .bgra8Unorm, width: width, height: height, mipmapped: false
            )
            desc.usage = [.shaderRead, .shaderWrite]
            if let tmp = device.makeTexture(descriptor: desc),
               let blurCmd = queue.makeCommandBuffer() {
                blur.encode(commandBuffer: blurCmd, sourceTexture: dstTex, destinationTexture: tmp)
                blurCmd.commit()
                blurCmd.waitUntilCompleted()
            }
        }

        recordMean(stats.mean)
        return enhanced
    }

    /// Downscale an enhanced BGRA buffer so Vision stays near 640 px on the long side.
    func downscaleForDetection(_ pixelBuffer: CVPixelBuffer, maxSide: Int = 640) -> CVPixelBuffer {
        guard let cache = textureCache else { return pixelBuffer }
        let srcW = CVPixelBufferGetWidth(pixelBuffer)
        let srcH = CVPixelBufferGetHeight(pixelBuffer)
        let size = DetectionScale.detectionSize(fullWidth: srcW, fullHeight: srcH, maxSide: maxSide)
        if size.width == srcW && size.height == srcH { return pixelBuffer }

        var srcRef: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, pixelBuffer, nil,
            .bgra8Unorm, srcW, srcH, 0, &srcRef
        )
        guard let srcRef, let srcTex = CVMetalTextureGetTexture(srcRef) else { return pixelBuffer }

        var scaled: CVPixelBuffer?
        let attrs: [String: Any] = [
            kCVPixelBufferMetalCompatibilityKey as String: true,
            kCVPixelBufferIOSurfacePropertiesKey as String: [:]
        ]
        CVPixelBufferCreate(
            kCFAllocatorDefault, size.width, size.height,
            kCVPixelFormatType_32BGRA, attrs as CFDictionary, &scaled
        )
        guard let scaled else { return pixelBuffer }
        var dstRef: CVMetalTexture?
        CVMetalTextureCacheCreateTextureFromImage(
            kCFAllocatorDefault, cache, scaled, nil,
            .bgra8Unorm, size.width, size.height, 0, &dstRef
        )
        guard let dstRef, let dstTex = CVMetalTextureGetTexture(dstRef),
              let command = queue.makeCommandBuffer() else { return pixelBuffer }
        scaler.encode(commandBuffer: command, sourceTexture: srcTex, destinationTexture: dstTex)
        command.commit()
        command.waitUntilCompleted()
        _ = srcRef
        _ = dstRef
        return scaled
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
