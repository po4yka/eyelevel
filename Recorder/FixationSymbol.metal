#include <metal_stdlib>
using namespace metal;

// The first pixel center is (0.5, 0.5). The gap points along the selected axis.
kernel void fixationSymbol(texture2d<float, access::write> output [[texture(0)]],
                           constant float4 &geometry [[buffer(0)]],
                           constant float2 &direction [[buffer(1)]],
                           uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= output.get_width() || pixel.y >= output.get_height()) return;
    float2 point = (float2(pixel) + 0.5f - geometry.xy) / geometry.zw;
    float ring = abs(length(point) - 2.0f) - 0.5f;
    float gap = max(-dot(point, direction), abs(dot(point, direction.yx * float2(-1, 1))) - 0.5f);
    float edge = max(ring, -gap) * min(geometry.z, geometry.w);
    float gray = 0.5f * saturate(edge + 0.5f);
    output.write(float4(gray, gray, gray, 1), pixel);
}
