#include <metal_stdlib>
using namespace metal;

struct MeshVertexOut {
    float4 position [[position]];
    float2 uv;
};

struct MeshUniforms {
    float sinAngle;
    float cosAngle;
    float targetHeight;
};

vertex MeshVertexOut livingArtworkMeshVertex(uint id [[vertex_id]],
                                             const device float4 *vertices [[buffer(0)]],
                                             constant float &aspect [[buffer(1)]]) {
    float4 data = vertices[id];
    float2 pos = data.xy;
    if (aspect > 1.0) {
        pos.y *= aspect;
    } else {
        pos.x /= aspect;
    }
    return { float4(pos, 0.0, 1.0), data.zw };
}

static float gradientNoise(float2 uv) {
    return fract(52.9829189 * fract(dot(uv, float2(0.06711056, 0.00583715))));
}

fragment float4 livingArtworkMeshFragment(MeshVertexOut in [[stage_in]],
                                          constant MeshUniforms &u [[buffer(0)]],
                                          texture2d<float> album [[texture(0)]]) {
    constexpr sampler albumSampler(coord::normalized, address::mirrored_repeat, filter::linear);
    // The dither pattern uses a bottom-left pixel origin.
    float2 fragCoord = float2(in.position.x, u.targetHeight - in.position.y);
    float dither = (1.0 / 255.0) * gradientNoise(fragCoord) - (0.5 / 255.0);
    float2 centeredUV = in.uv - float2(0.2);
    float2 rotatedUV = float2(u.cosAngle * centeredUV.x - u.sinAngle * centeredUV.y,
                              u.sinAngle * centeredUV.x + u.cosAngle * centeredUV.y);
    float4 result = album.sample(albumSampler, rotatedUV + float2(0.5));
    result.rgb += float3(dither);
    float vignette = 1.0 - smoothstep(0.3, 0.8, distance(in.uv, float2(0.5)));
    result.rgb *= 0.6 + vignette * 0.4;
    return result;
}

vertex float4 livingArtworkQuadVertex(uint id [[vertex_id]]) {
    float2 positions[] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
    return float4(positions[id], 0, 1);
}

fragment float4 livingArtworkQuadFragment(float4 position [[position]],
                                          constant float &alpha [[buffer(0)]],
                                          texture2d<float> frame [[texture(0)]]) {
    float4 color = frame.read(uint2(position.xy));
    return float4(color.rgb, color.a * alpha);
}
