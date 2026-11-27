package me.misa198.airmedy.ui.navigation

// GLSL ES 3.00 ports of the macOS `LivingArtwork.metal` and `BlurredArtwork.metal` shaders.
// Every final pass writes readback row 0 as the top of the image, so frames copy straight into a
// top-down Android bitmap.

internal const val FullscreenTriangleVertexShader = """#version 300 es
void main() {
    vec2 positions[3] = vec2[3](vec2(-1.0, -1.0), vec2(3.0, -1.0), vec2(-1.0, 3.0));
    gl_Position = vec4(positions[gl_VertexID], 0.0, 1.0);
}
"""

internal const val MeshVertexShader = """#version 300 es
layout(location = 0) in vec2 aPosition;
layout(location = 1) in vec2 aUv;
uniform float uAspect;
out vec2 vUv;
void main() {
    vec2 pos = aPosition;
    if (uAspect > 1.0) {
        pos.y *= uAspect;
    } else {
        pos.x /= uAspect;
    }
    vUv = aUv;
    // Flipped so the GL readback (bottom row first) lands top-down in the bitmap.
    gl_Position = vec4(pos.x, -pos.y, 0.0, 1.0);
}
"""

internal const val MeshFragmentShader = """#version 300 es
precision highp float;
in vec2 vUv;
uniform float uSin;
uniform float uCos;
uniform sampler2D uAlbum;
out vec4 fragColor;

float gradientNoise(vec2 uv) {
    return fract(52.9829189 * fract(dot(uv, vec2(0.06711056, 0.00583715))));
}

void main() {
    float dither = (1.0 / 255.0) * gradientNoise(gl_FragCoord.xy) - (0.5 / 255.0);
    vec2 centeredUV = vUv - vec2(0.2);
    vec2 rotatedUV = vec2(uCos * centeredUV.x - uSin * centeredUV.y,
                          uSin * centeredUV.x + uCos * centeredUV.y);
    vec4 result = texture(uAlbum, rotatedUV + vec2(0.5));
    result.rgb += vec3(dither);
    float vignette = 1.0 - smoothstep(0.3, 0.8, distance(vUv, vec2(0.5)));
    result.rgb *= 0.6 + vignette * 0.4;
    fragColor = result;
}
"""

internal const val MeshCompositeFragmentShader = """#version 300 es
precision highp float;
uniform float uAlpha;
uniform sampler2D uFrame;
out vec4 fragColor;
void main() {
    vec4 color = texelFetch(uFrame, ivec2(gl_FragCoord.xy), 0);
    fragColor = vec4(color.rgb, color.a * uAlpha);
}
"""

// Blurred: sprites, blur and color passes run on a downsampled texture with premultiplied alpha.
// Sprite coordinates use a top-left origin in canvas points; texture t = 1 is the canvas top.

internal const val BlurredSpriteVertexShader = """#version 300 es
uniform vec2 uCenter;
uniform float uSize;
uniform vec2 uScreen;
uniform float uRotation;
out vec2 vUv;
void main() {
    vec2 corners[4] = vec2[4](vec2(0.0, 0.0), vec2(1.0, 0.0), vec2(0.0, 1.0), vec2(1.0, 1.0));
    vec2 uv = corners[gl_VertexID];
    vec2 local = (uv - 0.5) * uSize;
    float c = cos(uRotation);
    float s = sin(uRotation);
    vec2 point = uCenter + vec2(local.x * c - local.y * s, local.x * s + local.y * c);
    vUv = uv;
    gl_Position = vec4(point.x / uScreen.x * 2.0 - 1.0, 1.0 - point.y / uScreen.y * 2.0, 0.0, 1.0);
}
"""

internal const val BlurredSpriteFragmentShader = """#version 300 es
precision highp float;
in vec2 vUv;
uniform float uAlpha;
uniform sampler2D uAlbum;
out vec4 fragColor;
void main() {
    // Mipmaps keep the downscaled cover from shimmering as sprites rotate.
    fragColor = texture(uAlbum, vUv) * uAlpha;
}
"""

/** One axis of a dense Gaussian; `uDirection` is one texel in uv units. */
internal const val BlurredGaussianFragmentShader = """#version 300 es
precision highp float;
uniform vec2 uDirection;
uniform float uSigma;
uniform int uRadius;
uniform sampler2D uSource;
out vec4 fragColor;
void main() {
    vec2 uv = gl_FragCoord.xy / vec2(textureSize(uSource, 0));
    if (uRadius == 0) {
        fragColor = texture(uSource, uv);
        return;
    }
    vec4 sum = vec4(0.0);
    float total = 0.0;
    float scale = -0.5 / (uSigma * uSigma);
    for (int i = -uRadius; i <= uRadius; i++) {
        float weight = exp(float(i * i) * scale);
        sum += texture(uSource, uv + float(i) * uDirection) * weight;
        total += weight;
    }
    fragColor = sum / total;
}
"""

/** Saturation 1.2, brightness 0.6, then contrast 1.3 with an offset of -0.15 / 255; each step clamps. */
internal const val BlurredColorFragmentShader = """#version 300 es
precision highp float;
uniform sampler2D uSource;
out vec4 fragColor;
void main() {
    vec4 c = texture(uSource, gl_FragCoord.xy / vec2(textureSize(uSource, 0)));
    if (c.a > 0.0) {
        c.rgb /= c.a;
    }
    c = clamp(vec4(dot(vec4(1.8, -0.4, -0.4, 0.0), c), dot(vec4(-0.4, 1.8, -0.4, 0.0), c),
                   dot(vec4(-0.4, -0.4, 1.8, 0.0), c), c.a), 0.0, 1.0);
    c = clamp(vec4(c.rgb * 0.6, c.a), 0.0, 1.0);
    c = clamp(vec4(c.rgb * 1.3 - 0.15 / 255.0, c.a), 0.0, 1.0);
    fragColor = vec4(c.rgb * c.a, c.a);
}
"""

/** Applies both bulge warps at output resolution, filters bicubically and dithers the 8-bit output. */
internal const val BlurredOutputFragmentShader = """#version 300 es
precision highp float;
uniform vec2 uFirstCenter;
uniform vec2 uSecondCenter;
uniform vec2 uScreen;
uniform vec2 uOutput;
uniform float uRadius;
uniform float uStrength;
uniform sampler2D uSource;
out vec4 fragColor;

vec2 bulge(vec2 pixel, vec2 center, float radius, float strength, vec2 dimensions) {
    vec2 coord = pixel - center * dimensions;
    float distance = length(coord);
    if (distance < radius) {
        float percent = distance / radius;
        if (strength > 0.0) {
            float t = clamp(percent / (radius / distance), 0.0, 1.0);
            coord *= mix(1.0, t * t * (3.0 - 2.0 * t), strength * 0.75);
        } else {
            coord *= mix(1.0, pow(percent, 1.0 + strength * 0.75) * radius / distance, 1.0 - percent);
        }
    }
    return (coord + center * dimensions) / dimensions;
}

vec2 clampCoord(vec2 coord, vec2 dimensions, inout float attenuation) {
    vec2 clamped = clamp(coord, 0.5 / dimensions, 1.0 - 0.5 / dimensions);
    if (any(notEqual(coord, clamped))) {
        attenuation *= max(0.0, 1.0 - length(coord - clamped));
    }
    return clamped;
}

// Top-left normalized coordinates; the stage texture keeps the canvas top at t = 1.
vec4 stage(vec2 uv) {
    return texture(uSource, vec2(uv.x, 1.0 - uv.y));
}

vec4 sampleBicubic(vec2 uv) {
    vec2 size = vec2(textureSize(uSource, 0));
    vec2 point = uv * size - 0.5;
    vec2 base = floor(point);
    vec2 f = point - base;
    vec2 f2 = f * f;
    vec2 f3 = f2 * f;
    vec2 w0 = (1.0 - 3.0 * f + 3.0 * f2 - f3) / 6.0;
    vec2 w1 = (4.0 - 6.0 * f2 + 3.0 * f3) / 6.0;
    vec2 w2 = (1.0 + 3.0 * f + 3.0 * f2 - 3.0 * f3) / 6.0;
    vec2 w3 = f3 / 6.0;
    vec2 g0 = w0 + w1;
    vec2 g1 = w2 + w3;
    vec2 h0 = (base - 0.5 + w1 / g0) / size;
    vec2 h1 = (base + 1.5 + w3 / g1) / size;
    return g0.y * (g0.x * stage(h0) + g1.x * stage(vec2(h1.x, h0.y)))
        + g1.y * (g0.x * stage(vec2(h0.x, h1.y)) + g1.x * stage(h1));
}

void main() {
    // Readback row 0 is the bitmap's top row, so gl_FragCoord already has a top-left origin here.
    vec2 position = gl_FragCoord.xy / uOutput * uScreen;
    float attenuation = 1.0;
    vec2 second = clampCoord(bulge(position, uSecondCenter, uRadius, uStrength, uScreen), uScreen, attenuation);
    vec2 first = clampCoord(bulge(second * uScreen, uFirstCenter, uRadius, uStrength, uScreen), uScreen, attenuation);
    vec4 color = sampleBicubic(first) * attenuation;
    float noise = fract(52.9829189 * fract(dot(gl_FragCoord.xy, vec2(0.06711056, 0.00583715))));
    color.rgb += (noise - 0.5) / 255.0 * color.a;
    fragColor = color;
}
"""
