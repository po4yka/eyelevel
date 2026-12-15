#include <metal_stdlib>
using namespace metal;

// The layouts must agree with `SplatProxy.Splat` and `SplatProxy.Uniforms` in Swift.
struct Splat {
    float4 center; // Position of the model, and the opacity in w.
    float4 covA;   // 3D covariance: xx, xy, xz.
    float4 covB;   // 3D covariance: yy, yz, zz.
    float4 color;
};

struct SplatUniforms {
    float4x4 view;   // Model to camera. The camera looks along +z.
    float2 focal;    // Pixels.
    float2 viewport; // Pixels.
};

struct SplatVertex {
    float4 position [[position]];
    float2 local; // Position in the quad, in standard deviations.
    float4 color;
};

// One quad for each Gaussian, in the sorted order. The quad covers 3 standard deviations of the projected Gaussian.
vertex SplatVertex splatVertex(uint vertexID [[vertex_id]], uint instanceID [[instance_id]],
                               const device Splat *splats [[buffer(0)]], const device uint *order [[buffer(1)]],
                               constant SplatUniforms &u [[buffer(2)]]) {
    Splat splat = splats[order[instanceID]];
    float3 p = (u.view * float4(splat.center.xyz, 1.0)).xyz;
    float3x3 w = float3x3(u.view[0].xyz, u.view[1].xyz, u.view[2].xyz);
    float3x3 sigma = float3x3(float3(splat.covA.x, splat.covA.y, splat.covA.z),
                              float3(splat.covA.y, splat.covB.x, splat.covB.y),
                              float3(splat.covA.z, splat.covB.y, splat.covB.z));
    // The Jacobian of the perspective projection at the center, as columns.
    float3x3 j = float3x3(float3(u.focal.x / p.z, 0.0, 0.0), float3(0.0, u.focal.y / p.z, 0.0),
                          float3(-u.focal.x * p.x / (p.z * p.z), -u.focal.y * p.y / (p.z * p.z), 0.0));
    float3x3 t = j * w;
    float3x3 cov = t * sigma * transpose(t);
    // 0.3 is the low-pass term of 3D Gaussian splatting: a Gaussian is not smaller than a pixel.
    float a = cov[0][0] + 0.3;
    float b = cov[0][1];
    float c = cov[1][1] + 0.3;
    float mid = 0.5 * (a + c);
    float radius = length(float2(0.5 * (a - c), b));
    float major = mid + radius;
    float minor = max(mid - radius, 0.1);
    // Select the longer eigenvector formula. For a diagonal matrix the larger variance selects the axis.
    float2 axis = radius == 0.0 ? float2(1.0, 0.0)
        : normalize(a >= c ? float2(radius + 0.5 * (a - c), b) : float2(b, radius + 0.5 * (c - a)));
    float2 corner = float2((vertexID & 1) ? 1.0 : -1.0, (vertexID & 2) ? 1.0 : -1.0);
    float2 offset = 3.0 * (corner.x * sqrt(major) * axis + corner.y * sqrt(minor) * float2(-axis.y, axis.x));
    float2 center = u.focal * p.xy / p.z;

    SplatVertex out;
    out.position = float4((center + offset) / (0.5 * u.viewport), 0.0, 1.0);
    out.local = corner * 3.0;
    out.color = float4(splat.color.rgb, splat.center.w);
    return out;
}

// Premultiplied color for the blend from far to near.
fragment float4 splatFragment(SplatVertex in [[stage_in]]) {
    float alpha = in.color.a * exp(-0.5 * dot(in.local, in.local));
    return float4(in.color.rgb * alpha, alpha);
}

// One for each fragment. With an additive blend, the target gets the number of quads that cover each pixel.
fragment float4 splatCount() {
    return float4(1.0);
}
