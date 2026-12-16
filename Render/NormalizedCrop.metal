#include <metal_stdlib>
using namespace metal;

// Each destination texel reads once from the original frame. The alpha channel is the coverage mask.
kernel void normalizeRegion(texture2d<float, access::sample> frame [[texture(0)]],
                            texture2d<float, access::write> crop [[texture(1)]],
                            constant float4 *params [[buffer(0)]],
                            uint2 gid [[thread_position_in_grid]]) {
    const float3x3 inverseRotation(params[0].xyz, params[1].xyz, params[2].xyz);
    const float2 uv = (float2(gid) + 0.5f - params[3].xy) / params[3].z;
    const float3 ray = inverseRotation * float3(uv, 1);
    const float2 p = ray.xy / ray.z;
    const float r2 = dot(p, p);
    const float3 k = params[5].xyz;
    const float2 tangent = params[6].xy;
    const float radial = 1 + r2 * (k.x + r2 * (k.y + r2 * k.z));
    const float2 warped = p * (radial + 2 * dot(p, tangent)) + tangent * r2;
    const float2 pixel = params[4].xy + params[4].zw * warped;
    const float2 size = float2(frame.get_width(), frame.get_height());
    constexpr sampler linearPixel(coord::pixel, address::clamp_to_edge, filter::linear);
    const bool valid = ray.z > 0 && all(pixel >= 0.5f) && all(pixel <= size - 0.5f);
    crop.write(valid ? float4(frame.sample(linearPixel, pixel).rgb, 1) : float4(0), gid);
}
