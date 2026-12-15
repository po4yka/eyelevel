#include <metal_stdlib>
using namespace metal;

// The layout must agree with `FrameRenderer.Uniforms` in Swift.
struct Uniforms {
    float2 boxOrigin; // Top-left pixel of the composite bounding box in the frame. Even.
    float2 boxSize;   // Pixels. Even.
    float kr;         // Luma coefficients of the YCbCr matrix of the frame.
    float kb;
    int transfer;     // Transfer function of the frame. 0: Rec. 709. 1: sRGB.
    float feather;    // Width of the soft border of the proxy mask, in pixels.
};

struct VertexOut {
    float4 position [[position]];
};

// One triangle that covers the viewport.
vertex VertexOut fullscreenVertex(uint vertexID [[vertex_id]]) {
    VertexOut out;
    float2 corner = float2((vertexID << 1) & 2, vertexID & 2);
    out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
    return out;
}

// 8-bit video range YCbCr, as normalized texture values, to non-linear RGB.
static float3 rgbFromYCbCr(float y8, float2 c8, Uniforms u) {
    float y = (y8 * 255.0 - 16.0) / 219.0;
    float2 c = (c8 * 255.0 - 128.0) / 224.0;
    float r = y + 2.0 * (1.0 - u.kr) * c.y;
    float b = y + 2.0 * (1.0 - u.kb) * c.x;
    float g = (y - u.kr * r - u.kb * b) / (1.0 - u.kr - u.kb);
    return float3(r, g, b);
}

static float lumaOf(float3 rgb, Uniforms u) {
    return u.kr * rgb.r + (1.0 - u.kr - u.kb) * rgb.g + u.kb * rgb.b;
}

static float2 chromaOf(float3 rgb, Uniforms u) {
    float y = lumaOf(rgb, u);
    return float2((rgb.b - y) / (2.0 * (1.0 - u.kb)), (rgb.r - y) / (2.0 * (1.0 - u.kr)));
}

// The transfer functions keep the sign, so that a value outside [0, 1] survives the conversion to linear light and back.
static float3 linearFromSRGB(float3 v) {
    float3 a = abs(v);
    return sign(v) * select(pow((a + 0.055) / 1.055, 2.4), a / 12.92, a <= 0.04045);
}

static float3 srgbFromLinear(float3 l) {
    float3 a = abs(l);
    return sign(l) * select(1.055 * pow(a, 1.0 / 2.4) - 0.055, a * 12.92, a <= 0.0031308);
}

static float3 linearFromRec709(float3 v) {
    float3 a = abs(v);
    return sign(v) * select(pow((a + 0.099) / 1.099, 1.0 / 0.45), a / 4.5, a < 0.081);
}

static float3 rec709FromLinear(float3 l) {
    float3 a = abs(l);
    return sign(l) * select(1.099 * pow(a, 0.45) - 0.099, a * 4.5, a < 0.018);
}

static float3 linearFromFrame(float3 v, Uniforms u) {
    return u.transfer == 1 ? linearFromSRGB(v) : linearFromRec709(v);
}

static float3 frameFromLinear(float3 l, Uniforms u) {
    return u.transfer == 1 ? srgbFromLinear(l) : rec709FromLinear(l);
}

// Non-linear RGB of the source frame at a luma pixel center. Each pixel takes the chroma of its 2 x 2 block.
// Thus the mean chroma of the crop of a block is the chroma of the block, and the crop put back gives the source again.
// shortcut: no chroma interpolation, decide the chroma filter and read the chroma location attachment when the normalized crop exists.
static float3 sourceRGB(float2 position, texture2d<float> lumaTexture, texture2d<float> chromaTexture, Uniforms u) {
    uint2 pixel = uint2(position);
    return rgbFromYCbCr(lumaTexture.read(pixel).r, chromaTexture.read(pixel / 2).rg, u);
}

// Proxy for the composite mask: 1 inside the box, with a soft border, and 0 in each 2 x 2 chroma block on the border of the box.
static float maskAlpha(float2 position, Uniforms u) {
    float2 distance = min(position - u.boxOrigin, u.boxOrigin + u.boxSize - position);
    return saturate((min(distance.x, distance.y) - 2.0) / u.feather);
}

// The source blended with the generated image in linear light, as non-linear RGB of the frame.
static float3 blendedRGB(float2 position, float3 source, texture2d<float> generatedTexture, Uniforms u) {
    float alpha = maskAlpha(position, u);
    // Outside the mask the generated image has no effect, also when it holds a value that is not a number.
    if (alpha == 0.0) { return source; }
    float3 generated = generatedTexture.read(uint2(position - u.boxOrigin)).rgb;
    float3 linear = mix(linearFromFrame(source, u), linearFromSRGB(generated), alpha);
    return frameFromLinear(linear, u);
}

// Crop and color conversion in one operation: the box of the frame as sRGB.
fragment float4 cropFragment(VertexOut in [[stage_in]],
                             texture2d<float> lumaTexture [[texture(0)]],
                             texture2d<float> chromaTexture [[texture(1)]],
                             constant Uniforms &u [[buffer(0)]]) {
    float3 source = sourceRGB(in.position.xy + u.boxOrigin, lumaTexture, chromaTexture, u);
    return float4(srgbFromLinear(linearFromFrame(source, u)), 1.0);
}

// The composite writes the source value plus the change. Where the mask is 0 the change is 0, so the pixel keeps its exact source value.
fragment float4 lumaFragment(VertexOut in [[stage_in]],
                             texture2d<float> lumaTexture [[texture(0)]],
                             texture2d<float> chromaTexture [[texture(1)]],
                             texture2d<float> generatedTexture [[texture(2)]],
                             constant Uniforms &u [[buffer(0)]]) {
    float2 position = in.position.xy;
    float3 source = sourceRGB(position, lumaTexture, chromaTexture, u);
    float change = lumaOf(blendedRGB(position, source, generatedTexture, u), u) - lumaOf(source, u);
    return float4(lumaTexture.read(uint2(position)).r + change * 219.0 / 255.0, 0.0, 0.0, 1.0);
}

// One chroma sample is the mean chroma change of its 2 x 2 luma block.
// Thus a mask of 1 gives the mean chroma of the generated image, and a mask of 0 gives the exact source chroma.
fragment float4 chromaFragment(VertexOut in [[stage_in]],
                               texture2d<float> lumaTexture [[texture(0)]],
                               texture2d<float> chromaTexture [[texture(1)]],
                               texture2d<float> generatedTexture [[texture(2)]],
                               constant Uniforms &u [[buffer(0)]]) {
    uint2 chromaPixel = uint2(in.position.xy);
    float2 sourceChroma = chromaTexture.read(chromaPixel).rg;
    float2 change = float2(0.0);
    for (uint i = 0; i < 4; i++) {
        float2 position = float2(chromaPixel * 2 + uint2(i & 1, i >> 1)) + 0.5;
        float3 source = rgbFromYCbCr(lumaTexture.read(uint2(position)).r, sourceChroma, u);
        change += chromaOf(blendedRGB(position, source, generatedTexture, u), u) - chromaOf(source, u);
    }
    return float4(sourceChroma + change * 0.25 * 224.0 / 255.0, 0.0, 1.0);
}

// Scale each plane in its own pixel coordinates. The pixel centers map to the same image area.
fragment float4 scalePlane(VertexOut in [[stage_in]],
                           texture2d<float> plane [[texture(0)]],
                           constant float2 &destinationSize [[buffer(0)]]) {
    constexpr sampler linearSampler(coord::normalized, address::clamp_to_edge, filter::linear);
    return plane.sample(linearSampler, in.position.xy / destinationSize);
}
