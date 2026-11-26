#include <metal_stdlib>
using namespace metal;

// Return continuously to undistorted sampling at the rim to avoid stretched or doubled symbols.
[[ stitchable ]] float2 appTabLens(float2 position, float2 center, float2 size, float strength) {
    if (strength <= 0) return position;
    float radius = max(size.y * 0.5, 1.0);
    float2 local = position - center;
    float halfLine = max(size.x * 0.5 - radius, 0.0);
    float2 axis = float2(clamp(local.x, -halfLine, halfLine), 0.0);
    float2 radial = local - axis;
    float distance = length(radial);
    if (distance >= radius) return position;
    float normalized = distance / radius;
    float falloff = 1.0 - normalized * normalized;
    float magnification = 0.22 * falloff * falloff;
    return position - local * magnification * strength;
}

// A rounded, thick rim with directional reflection; the center stays transparent.
[[ stitchable ]] half4 appTabGlassRim(float2 position, half4 color, float2 size) {
    float radius = max(size.y * 0.5, 1.0);
    float2 local = position - size * 0.5;
    float2 radial = local - float2(clamp(local.x, -max(size.x * 0.5 - radius, 0.0),
                                                        max(size.x * 0.5 - radius, 0.0)), 0.0);
    float distance = length(radial);
    float inset = radius - distance;
    if (inset < 0) return half4(0);
    float2 normal = radial / max(distance, 0.001);
    float lighting = dot(normal, normalize(float2(-0.8, -0.6)));
    float rim = exp(-inset * 0.8);
    float inner = exp(-pow((inset - 2.2) / 1.1, 2.0));
    float alpha = clamp(rim * (0.3 + 0.6 * abs(lighting)) + inner * 0.15, 0.0, 0.9);
    half3 reflection = lighting > 0 ? half3(1.0) : half3(0.035, 0.04, 0.06);
    return half4(reflection * half(alpha), half(alpha));
}
