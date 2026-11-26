#include <metal_stdlib>
using namespace metal;

// Rotating cover sprites, a Gaussian blur, color matrices and bulge warps. Sprites, blur and color
// passes run on a downsampled y-down texture with premultiplied alpha; the bulge pass writes the
// full-resolution drawable.

struct BlurredSprite {
    float2 center;
    float2 size;
    float2 screen;
    float rotation;
    float alpha;
};

struct BlurredSpriteOut {
    float4 position [[position]];
    float2 uv;
};

vertex BlurredSpriteOut blurredArtworkSpriteVertex(uint id [[vertex_id]], constant BlurredSprite &sprite [[buffer(0)]]) {
    float2 corners[] = { float2(0, 0), float2(1, 0), float2(0, 1), float2(1, 1) };
    float2 uv = corners[id];
    float2 local = (uv - 0.5) * sprite.size;
    float c = cos(sprite.rotation), s = sin(sprite.rotation);
    float2 point = sprite.center + float2(local.x * c - local.y * s, local.x * s + local.y * c);
    return { float4(point.x / sprite.screen.x * 2 - 1, 1 - point.y / sprite.screen.y * 2, 0, 1), uv };
}

fragment float4 blurredArtworkSpriteFragment(BlurredSpriteOut in [[stage_in]],
                                             constant BlurredSprite &sprite [[buffer(0)]],
                                             texture2d<float> album [[texture(0)]]) {
    // Mipmaps keep the downscaled cover from shimmering as sprites rotate.
    constexpr sampler albumSampler(coord::normalized, address::clamp_to_edge, filter::linear, mip_filter::linear);
    return album.sample(albumSampler, in.uv) * sprite.alpha;
}

vertex float4 blurredArtworkFullscreenVertex(uint id [[vertex_id]]) {
    float2 positions[] = { float2(-1, -1), float2(3, -1), float2(-1, 3) };
    return float4(positions[id], 0, 1);
}

constexpr sampler filterSampler(coord::normalized, address::clamp_to_edge, filter::linear);

struct BlurredGaussian {
    float2 direction;
    float sigma;
    int radius;
};

/// One axis of a dense Gaussian; `direction` is one texel in uv units.
fragment float4 blurredArtworkGaussianFragment(float4 position [[position]],
                                               constant BlurredGaussian &g [[buffer(0)]],
                                               texture2d<float> source [[texture(0)]]) {
    float2 uv = position.xy / float2(source.get_width(), source.get_height());
    if (g.radius == 0) {
        return source.sample(filterSampler, uv);
    }
    float4 sum = 0;
    float total = 0;
    float scale = -0.5 / (g.sigma * g.sigma);
    for (int i = -g.radius; i <= g.radius; i++) {
        float weight = exp(float(i * i) * scale);
        sum += source.sample(filterSampler, uv + float(i) * g.direction) * weight;
        total += weight;
    }
    return sum / total;
}

struct BlurredColorMatrix {
    float4 r, g, b, a;
    float4 offset;
};

struct BlurredColorChain {
    BlurredColorMatrix matrices[3];
};

fragment float4 blurredArtworkColorFragment(float4 position [[position]],
                                            constant BlurredColorChain &chain [[buffer(0)]],
                                            texture2d<float> source [[texture(0)]]) {
    float4 c = source.sample(filterSampler, position.xy / float2(source.get_width(), source.get_height()));
    if (c.a > 0.0) {
        c.rgb /= c.a;
    }
    for (int i = 0; i < 3; i++) {
        constant BlurredColorMatrix &m = chain.matrices[i];
        // Each step clamps, so saturation overshoot does not carry into the next one.
        c = saturate(float4(dot(m.r, c), dot(m.g, c), dot(m.b, c), dot(m.a, c)) + m.offset);
    }
    return float4(c.rgb * c.a, c.a);
}

struct BlurredOutput {
    float2 firstCenter;
    float2 secondCenter;
    float2 screen;
    float radius;
    float strength;
};

/// Maps a pixel through one bulge warp; returns the normalized source coordinate.
static float2 bulge(float2 pixel, float2 center, float radius, float strength, float2 dimensions) {
    float2 coord = pixel - center * dimensions;
    float distance = length(coord);
    if (distance < radius) {
        float percent = distance / radius;
        if (strength > 0.0) {
            // smoothstep(0, radius / distance, percent) without Metal's edge0 < edge1 requirement.
            float t = clamp(percent / (radius / distance), 0.0, 1.0);
            coord *= mix(1.0, t * t * (3.0 - 2.0 * t), strength * 0.75);
        } else {
            coord *= mix(1.0, pow(percent, 1.0 + strength * 0.75) * radius / distance, 1.0 - percent);
        }
    }
    return (coord + center * dimensions) / dimensions;
}

/// Clamps a normalized coordinate into the texture and fades samples that fall outside it.
static float2 clampCoord(float2 coord, float2 dimensions, thread float &attenuation) {
    float2 clamped = clamp(coord, 0.5 / dimensions, 1 - 0.5 / dimensions);
    if (any(coord != clamped)) {
        attenuation *= max(0.0, 1.0 - length(coord - clamped));
    }
    return clamped;
}

/// Cubic B-spline filtering from four bilinear taps; upscaling the downsampled image bilinearly
/// would leave visible creases along the texel grid.
static float4 sampleBicubic(texture2d<float> source, float2 uv) {
    float2 size = float2(source.get_width(), source.get_height());
    float2 point = uv * size - 0.5;
    float2 base = floor(point);
    float2 f = point - base;
    float2 f2 = f * f, f3 = f2 * f;
    float2 w0 = (1 - 3 * f + 3 * f2 - f3) / 6;
    float2 w1 = (4 - 6 * f2 + 3 * f3) / 6;
    float2 w2 = (1 + 3 * f + 3 * f2 - 3 * f3) / 6;
    float2 w3 = f3 / 6;
    float2 g0 = w0 + w1, g1 = w2 + w3;
    float2 h0 = (base - 0.5 + w1 / g0) / size;
    float2 h1 = (base + 1.5 + w3 / g1) / size;
    return g0.y * (g0.x * source.sample(filterSampler, h0) + g1.x * source.sample(filterSampler, float2(h1.x, h0.y)))
        + g1.y * (g0.x * source.sample(filterSampler, float2(h0.x, h1.y)) + g1.x * source.sample(filterSampler, h1));
}

/// Applies both bulge warps in one full-resolution pass and dithers the 8-bit output.
fragment float4 blurredArtworkOutputFragment(float4 position [[position]],
                                             constant BlurredOutput &u [[buffer(0)]],
                                             texture2d<float> source [[texture(0)]]) {
    float attenuation = 1;
    float2 second = clampCoord(bulge(position.xy, u.secondCenter, u.radius, u.strength, u.screen), u.screen, attenuation);
    float2 first = clampCoord(bulge(second * u.screen, u.firstCenter, u.radius, u.strength, u.screen), u.screen,
                              attenuation);
    float4 color = sampleBicubic(source, first) * attenuation;
    float noise = fract(52.9829189 * fract(dot(position.xy, float2(0.06711056, 0.00583715))));
    color.rgb += (noise - 0.5) / 255.0 * color.a;
    return color;
}
