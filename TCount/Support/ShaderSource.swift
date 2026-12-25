import Foundation

/// Runtime fallback if the compiled metallib is unavailable (simulator edge cases).
enum ShaderSource {
    static let metal = """
    #include <metal_stdlib>
    using namespace metal;
    struct ToneUniforms {
        float gain; float shadowLift; float highlightCompress; float localContrast;
        float flickerCompensation; float denoise; float clipLimit;
        float colorCastR; float colorCastG; float colorCastB;
        uint width; uint height; uint tileSize; uint videoRange;
        uint srcWidth; uint srcHeight;
    };
    static inline uint2 sourceCoord(uint2 gid, constant ToneUniforms &u) {
        uint sw = max(u.srcWidth, 1u); uint sh = max(u.srcHeight, 1u);
        uint dw = max(u.width, 1u); uint dh = max(u.height, 1u);
        return uint2(min(sw - 1, (gid.x * sw + dw / 2) / dw), min(sh - 1, (gid.y * sh + dh / 2) / dh));
    }
    static inline float luma601(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
    static inline float3 rgbFromYCbCr(float y, float2 cbcr, uint videoRange) {
        float Y = y; float Cb = cbcr.x; float Cr = cbcr.y;
        if (videoRange != 0) {
            Y = (Y - 16.0/255.0) * (255.0/219.0);
            Cb = (Cb - 128.0/255.0) * (255.0/224.0);
            Cr = (Cr - 128.0/255.0) * (255.0/224.0);
        } else { Cb -= 0.5; Cr -= 0.5; }
        return clamp(float3(Y + 1.4020*Cr, Y - 0.344136*Cb - 0.714136*Cr, Y + 1.7720*Cb), 0.0, 1.0);
    }
    static inline float3 applyTone(float3 rgbIn, float localMean, float stddev, constant ToneUniforms &u) {
        float3 cast = float3(max(u.colorCastR, 0.25), max(u.colorCastG, 0.25), max(u.colorCastB, 0.25));
        float3 rgb = clamp(rgbIn / cast, 0.0, 1.4);
        float L = luma601(rgb);
        float contrastGain = min(max(u.clipLimit, 1.0), 1.0 / max(stddev * 4.0, 0.12));
        float stretched = clamp((L - localMean) * mix(1.0, contrastGain, u.localContrast) + localMean, 0.0, 1.0);
        float retinex = clamp(L / max(localMean, 0.04) * 0.46, 0.0, 1.0);
        float mixed = mix(stretched, retinex, u.localContrast * 0.55);
        mixed *= u.gain;
        mixed = mixed + u.shadowLift * (1.0 - mixed) * (1.0 - mixed);
        if (mixed > 0.75) {
            float t = (mixed - 0.75) / 0.25;
            mixed = 0.75 + (1.0 - u.highlightCompress) * t * 0.25;
        }
        mixed = mix(mixed, 0.5 * mixed + 0.5 * localMean, u.flickerCompensation * 0.35);
        float scale = (L > 1e-4) ? (mixed / L) : 1.0;
        return clamp(rgb * scale, 0.0, 1.0);
    }
    kernel void adaptiveTone(texture2d<float, access::read> src [[texture(0)]],
                             texture2d<float, access::write> dst [[texture(1)]],
                             constant ToneUniforms &u [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= u.width || gid.y >= u.height) { return; }
        float3 cast = float3(max(u.colorCastR, 0.25), max(u.colorCastG, 0.25), max(u.colorCastB, 0.25));
        uint tile = max(u.tileSize, 8u);
        uint x0 = (gid.x / tile) * tile; uint y0 = (gid.y / tile) * tile;
        uint x1 = min(u.width, x0 + tile); uint y1 = min(u.height, y0 + tile);
        float sum = 0.0, sumSq = 0.0, n = 0.0;
        for (uint y = y0; y < y1; y += 2) {
            for (uint x = x0; x < x1; x += 2) {
                float L = luma601(src.read(uint2(x, y)).rgb / cast);
                sum += L; sumSq += L * L; n += 1.0;
            }
        }
        float mean = n > 0.0 ? sum / n : luma601(src.read(gid).rgb);
        float var = n > 0.0 ? max(0.0, sumSq / n - mean * mean) : 0.0;
        dst.write(float4(applyTone(src.read(gid).rgb, mean, sqrt(var), u), 1.0), gid);
    }
    kernel void adaptiveToneBiPlanar(texture2d<float, access::read> luma [[texture(0)]],
                                     texture2d<float, access::read> chroma [[texture(1)]],
                                     texture2d<float, access::write> dst [[texture(2)]],
                                     constant ToneUniforms &u [[buffer(0)]],
                                     uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= u.width || gid.y >= u.height) { return; }
        uint tile = max(u.tileSize, 8u);
        uint x0 = (gid.x / tile) * tile; uint y0 = (gid.y / tile) * tile;
        uint x1 = min(u.width, x0 + tile); uint y1 = min(u.height, y0 + tile);
        float sum = 0.0, sumSq = 0.0, n = 0.0;
        for (uint y = y0; y < y1; y += 2) {
            for (uint x = x0; x < x1; x += 2) {
                float Y = luma.read(uint2(x, y)).r;
                float2 CbCr = chroma.read(uint2(x / 2, y / 2)).rg;
                float L = luma601(rgbFromYCbCr(Y, CbCr, u.videoRange));
                sum += L; sumSq += L * L; n += 1.0;
            }
        }
        float mean = n > 0.0 ? sum / n : 0.5;
        float var = n > 0.0 ? max(0.0, sumSq / n - mean * mean) : 0.0;
        float Y = luma.read(gid).r;
        float2 CbCr = chroma.read(uint2(gid.x / 2, gid.y / 2)).rg;
        float3 rgb = rgbFromYCbCr(Y, CbCr, u.videoRange);
        dst.write(float4(applyTone(rgb, mean, sqrt(var), u), 1.0), gid);
    }
    kernel void adaptiveToneScale(texture2d<float, access::read> src [[texture(0)]],
                                  texture2d<float, access::write> dst [[texture(1)]],
                                  constant ToneUniforms &u [[buffer(0)]],
                                  uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= u.width || gid.y >= u.height) { return; }
        float3 cast = float3(max(u.colorCastR, 0.25), max(u.colorCastG, 0.25), max(u.colorCastB, 0.25));
        uint tile = max(u.tileSize, 8u);
        uint x0 = (gid.x / tile) * tile; uint y0 = (gid.y / tile) * tile;
        uint x1 = min(u.width, x0 + tile); uint y1 = min(u.height, y0 + tile);
        float sum = 0.0, sumSq = 0.0, n = 0.0;
        for (uint y = y0; y < y1; y += 2) {
            for (uint x = x0; x < x1; x += 2) {
                float L = luma601(src.read(sourceCoord(uint2(x, y), u)).rgb / cast);
                sum += L; sumSq += L * L; n += 1.0;
            }
        }
        float mean = n > 0.0 ? sum / n : 0.5;
        float var = n > 0.0 ? max(0.0, sumSq / n - mean * mean) : 0.0;
        dst.write(float4(applyTone(src.read(sourceCoord(gid, u)).rgb, mean, sqrt(var), u), 1.0), gid);
    }
    kernel void adaptiveToneScaleBiPlanar(texture2d<float, access::read> luma [[texture(0)]],
                                          texture2d<float, access::read> chroma [[texture(1)]],
                                          texture2d<float, access::write> dst [[texture(2)]],
                                          constant ToneUniforms &u [[buffer(0)]],
                                          uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= u.width || gid.y >= u.height) { return; }
        uint tile = max(u.tileSize, 8u);
        uint x0 = (gid.x / tile) * tile; uint y0 = (gid.y / tile) * tile;
        uint x1 = min(u.width, x0 + tile); uint y1 = min(u.height, y0 + tile);
        float sum = 0.0, sumSq = 0.0, n = 0.0;
        for (uint y = y0; y < y1; y += 2) {
            for (uint x = x0; x < x1; x += 2) {
                uint2 src = sourceCoord(uint2(x, y), u);
                float Y = luma.read(src).r;
                float2 CbCr = chroma.read(uint2(src.x / 2, src.y / 2)).rg;
                float L = luma601(rgbFromYCbCr(Y, CbCr, u.videoRange));
                sum += L; sumSq += L * L; n += 1.0;
            }
        }
        float mean = n > 0.0 ? sum / n : 0.5;
        float var = n > 0.0 ? max(0.0, sumSq / n - mean * mean) : 0.0;
        uint2 src = sourceCoord(gid, u);
        float Y = luma.read(src).r;
        float2 CbCr = chroma.read(uint2(src.x / 2, src.y / 2)).rg;
        dst.write(float4(applyTone(rgbFromYCbCr(Y, CbCr, u.videoRange), mean, sqrt(var), u), 1.0), gid);
    }
    kernel void extractLuma(texture2d<float, access::read> src [[texture(0)]],
                            texture2d<float, access::write> dst [[texture(1)]],
                            uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= dst.get_width() || gid.y >= dst.get_height()) { return; }
        float L = luma601(src.read(gid).rgb);
        dst.write(float4(L, L, L, 1.0), gid);
    }
    kernel void alignDepthToRGB(texture2d<float, access::read> depth [[texture(0)]],
                                texture2d<float, access::write> aligned [[texture(1)]],
                                constant uint2 &rgbSize [[buffer(0)]],
                                uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= rgbSize.x || gid.y >= rgbSize.y) { return; }
        float u = (float(gid.x) + 0.5) / float(rgbSize.x);
        float v = (float(gid.y) + 0.5) / float(rgbSize.y);
        uint dx = min(depth.get_width() - 1, uint(u * float(depth.get_width())));
        uint dy = min(depth.get_height() - 1, uint(v * float(depth.get_height())));
        float z = depth.read(uint2(dx, dy)).r;
        aligned.write(float4(z, z, z, 1.0), gid);
    }
    """
}
