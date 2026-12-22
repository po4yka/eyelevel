#include <metal_stdlib>
using namespace metal;

static float segmentDistance(float2 p, float2 a, float2 b) {
    float2 v = b - a;
    return length(p - a - v * saturate(dot(p - a, v) / dot(v, v)));
}

// Only the small central arrow carries direction. The rim is identical for all four answers.
kernel void fixationSymbol(texture2d<float, access::write> output [[texture(0)]],
                           constant float4 &geometry [[buffer(0)]],
                           constant float2 &direction [[buffer(1)]],
                           uint2 pixel [[thread_position_in_grid]]) {
    if (pixel.x >= output.get_width() || pixel.y >= output.get_height()) return;
    float2 p = (float2(pixel) + 0.5f - geometry.xy) / geometry.zw;
    float radius = length(p);
    float3 color = float3(0.5f);
    if (radius < 21.0f) {
        float scale = min(geometry.z, geometry.w);
        float3 ink = float3(0.035f, 0.095f, 0.15f);
        float3 mint = float3(0.32f, 0.96f, 0.88f);
        color = mix(color, ink, saturate((20.0f - radius) * scale + 0.5f));
        color = mix(color, mint, saturate((18.0f - radius) * scale + 0.5f));
        color = mix(color, ink, saturate((15.0f - radius) * scale + 0.5f));
        color = mix(color, float3(1.0f), saturate((13.0f - radius) * scale + 0.5f));
        float distance = radius - 4.0f;
        if (any(direction != 0)) {
            float2 local = float2(dot(p, direction), abs(dot(p, direction.yx * float2(-1, 1))));
            float2 tip = float2(6.5f, 0);
            float shaft = segmentDistance(local, float2(-6.5f, 0), tip);
            float head = segmentDistance(local, float2(0.5f, 6), tip);
            distance = min(shaft, head) - 1.6f;
        }
        color = mix(color, ink, saturate(0.5f - distance * scale));
    }
    output.write(float4(color, 1), pixel);
}
