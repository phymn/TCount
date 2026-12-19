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
        uint width; uint height; uint tileSize;
    };
    static inline float luma601(float3 c) { return dot(c, float3(0.2126, 0.7152, 0.0722)); }
    kernel void adaptiveTone(texture2d<float, access::read> src [[texture(0)]],
                             texture2d<float, access::write> dst [[texture(1)]],
                             constant ToneUniforms &u [[buffer(0)]],
                             uint2 gid [[thread_position_in_grid]]) {
        if (gid.x >= u.width || gid.y >= u.height) { return; }
        float3 rgb = src.read(gid).rgb;
        float3 cast = float3(max(u.colorCastR, 0.25), max(u.colorCastG, 0.25), max(u.colorCastB, 0.25));
        rgb = clamp(rgb / cast, 0.0, 1.4);
        uint tile = max(u.tileSize, 8u);
        uint x0 = (gid.x / tile) * tile; uint y0 = (gid.y / tile) * tile;
        uint x1 = min(u.width, x0 + tile); uint y1 = min(u.height, y0 + tile);
        float sum = 0.0, sumSq = 0.0, n = 0.0, localMin = 1.0, localMax = 0.0;
        for (uint y = y0; y < y1; y += 2) {
            for (uint x = x0; x < x1; x += 2) {
                float L = luma601(src.read(uint2(x, y)).rgb / cast);
                sum += L; sumSq += L * L; localMin = min(localMin, L); localMax = max(localMax, L); n += 1.0;
            }
        }
        float mean = n > 0.0 ? sum / n : luma601(rgb);
        float var = n > 0.0 ? max(0.0, sumSq / n - mean * mean) : 0.0;
        float L = luma601(rgb);
        float range = max(localMax - localMin, 1e-3);
        float contrastGain = min(max(u.clipLimit, 1.0), 1.0 / max(range, 0.12));
        float stretched = clamp((L - mean) * mix(1.0, contrastGain, u.localContrast) + mean, 0.0, 1.0);
        float retinex = clamp(L / max(mean, 0.04) * 0.46, 0.0, 1.0);
        float mixed = mix(stretched, retinex, u.localContrast * 0.55);
        mixed *= u.gain;
        mixed = mixed + u.shadowLift * (1.0 - mixed) * (1.0 - mixed);
        if (mixed > 0.75) {
            float t = (mixed - 0.75) / 0.25;
            mixed = 0.75 + (1.0 - u.highlightCompress) * t * 0.25;
        }
        mixed = mix(mixed, 0.5 * mixed + 0.5 * mean, u.flickerCompensation * 0.35);
        float scale = (L > 1e-4) ? (mixed / L) : 1.0;
        float3 outc = clamp(rgb * scale, 0.0, 1.0);
        dst.write(float4(outc, 1.0), gid);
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
