import Metal

/// Statically linked apps carry this source in the binary, including Command Line Tools builds.
private let gridShader = #"""
#include <metal_stdlib>
using namespace metal;

// The core's quad, local to its row. Moving a row only changes the vertex uniform.
struct Quad {
    packed_float4 rect;
    packed_uint4 paint;  // color token, material (solid, glyph, curl, dots, capsule, image), effects, glyph
};

struct Tile {
    ushort2 origin;
    ushort kind;  // 1 for text, 2 for a glyph that keeps its own colors
};

struct Raster {
    float4 position [[position]];
    float2 uv;
    float4 ink;
    float light [[flat]];
    uint material [[flat]];
    // The glyph's tile, inset half a texel, while the quad draws scaled, or a capsule's half size.
    float4 tile [[flat]];
    bool scaled [[flat]];
};

vertex Raster terminalVertex(uint corner [[vertex_id]], uint instance [[instance_id]],
                             const device Quad *quads [[buffer(0)]],
                             constant float4 &viewport [[buffer(1)]],  // drawable size, row top, blink opacity
                             constant float4 *palette [[buffer(2)]],
                             constant float *smoothing [[buffer(3)]],
                             constant float4 &overlay [[buffer(4)]],  // scale, the point it grows from, opacity
                             const device Tile *tiles [[buffer(5)]],
                             constant float4 &line [[buffer(6)]],  // stroke, curl, advance, the grid's left edge
                             constant uint &image [[buffer(7)]]) {  // the image whose quads draw, or 0 for the others
    float2 unit = float2(corner & 1, corner >> 1);
    float4 rect = quads[instance].rect;
    uint4 paint = quads[instance].paint;
    float2 pixel = rect.xy + rect.zw * unit + float2(0, viewport.z);
    pixel = overlay.yz + (pixel - overlay.yz) * overlay.x;
    Raster out;
    out.position = float4(pixel / viewport.xy * float2(2, -2) + float2(-1, 1), 0, 1);
    if ((paint.y == 6 ? paint.w : 0) != image) out.position = float4(2, 2, 2, 1);
    out.scaled = overlay.x != 1;
    uint c = paint.x;
    // An image's paint is its place in its box, so its ink is white, which keeps only the effects' opacity.
    if (paint.y == 6) out.ink = float4(1);
    else out.ink = (c & 0x80000000) ? float4((c >> 16) & 255, (c >> 8) & 255, c & 255, 255) / 255.0 : palette[c];
    out.ink.a *= overlay.w;
    if (paint.z & 1) out.ink.a *= 0.70;
    if (paint.z & 2) out.ink.a *= viewport.w;
    if (paint.z & 4) out.ink.a *= 0.5;
    if (paint.z & 8) out.ink.a *= 0.16;
    // How far text in this ink thickens toward light ink. Core Text smooths in steps, at the ink's luminance rounded
    // to a quarter, so the ink takes the atlas's smoothing at its step.
    float luminance = dot(pow(out.ink.rgb, 2.2), float3(0.2126, 0.7152, 0.0722));
    out.light = smoothing[int(round(luminance * 4))];
    out.material = paint.y;
    if (paint.y == 1) {
        // A glyph samples its tile one texel for each pixel, and a color tile draws as the atlas holds it.
        Tile tile = tiles[paint.w];
        float2 origin = float2(tile.origin);
        out.uv = origin + rect.zw * unit;
        out.tile = float4(origin + 0.5, origin + rect.zw - 0.5);
        if (tile.kind == 2) out.material = 4;
    } else if (paint.y == 6) {
        // An image reads its box from where the quad sits in it.
        out.uv = float2(c & 65535, c >> 16) + rect.zw * unit;
    } else if (paint.y == 5) {
        // A capsule reads each pixel's offset from its middle.
        out.uv = rect.zw * (unit - 0.5);
        out.tile = float4(rect.zw / 2, 0, 0);
    } else {
        // A curl or dots reads each pixel's offset from the grid's left edge and from its band's center.
        out.uv = float2(rect.x - line.w, -rect.w / 2) + rect.zw * unit;
    }
    return out;
}

// How much of a pixel a curly or dotted underline covers. Its uv is the pixel's offset from the grid's left
// edge and from the line's center, so the pattern runs on unbroken across cells. One wave spans each cell's
// advance.
float decoration(uint material, float2 p, constant float4 &line) {
    float stroke = line.x, curl = line.y, advance = line.z;
    if (material == 2) {
        float k = 2 * M_PI_F / advance;
        float slope = curl * k * cos(k * p.x);
        return saturate(stroke / 2 + 0.5 - abs(p.y - curl * sin(k * p.x)) * rsqrt(1 + slope * slope));
    }
    // Square dots a stroke wide and a stroke apart. The stroke is whole pixels, so every dot stays crisp and
    // every gap matches, where fitting dots to a fractional advance would leave some gaps a pixel wider.
    float center = (floor(p.x / (2 * stroke)) * 2 + 0.5) * stroke;
    return saturate(stroke / 2 + 0.5 - max(abs(p.x - center), abs(p.y)));
}

fragment float4 terminalFragment(Raster in [[stage_in]], texture2d<float> atlas [[texture(0)]],
                                 constant float4 &line [[buffer(0)]],
                                 constant int4 &image [[buffer(1)]]) {  // the image's rectangle in its box
    // A scaled glyph or image blends its nearest texels, and never its neighbor's.
    constexpr sampler between(coord::pixel, filter::linear);
    if (in.material == 0) return float4(in.ink.rgb * in.ink.a, in.ink.a);
    if (in.material == 6) {
        // A pixel reads the texel at its place in the rectangle, which starts at its origin in the box, and nothing
        // outside it. A texture the size of its rectangle reads each texel as is, unless the view draws scaled. A
        // smaller one, from a smaller picture or one that hasn't yet decoded at a new size, blends its four nearest.
        float2 texel = in.uv - float2(image.xy), size = float2(image.zw);
        float2 texels = float2(atlas.get_width(), atlas.get_height());
        if (any(texel < 0) || any(texel >= size)) return 0;
        return (in.scaled || any(texels != size) ? atlas.sample(between, clamp(texel * texels / size, 0.5, texels - 0.5))
                                                 : atlas.read(uint2(texel))) * in.ink.a;
    }
    if (in.material == 2 || in.material == 3) {
        float coverage = decoration(in.material, in.uv, line) * in.ink.a;
        return float4(in.ink.rgb * coverage, coverage);
    }
    if (in.material == 5) {
        // A capsule's ends are round, with a radius of half its narrower side, so its straight sides cover whole
        // pixels.
        float2 size = in.tile.xy;
        float radius = min(size.x, size.y);
        float coverage = saturate(0.5 - (length(max(abs(in.uv) - (size - radius), 0)) - radius)) * in.ink.a;
        return float4(in.ink.rgb * coverage, coverage);
    }
    float4 glyph = in.scaled ? atlas.sample(between, clamp(in.uv, in.tile.xy, in.tile.zw)) : atlas.read(uint2(in.uv));
    if (in.material == 4) return glyph * in.ink.a;
    // A text tile holds what dark ink covers in green and what light ink covers in alpha.
    float coverage = mix(glyph.g, glyph.a, in.light) * in.ink.a;
    return float4(in.ink.rgb * coverage, coverage);
}
"""#

/// What every view draws with: the GPU, one queue, since Metal orders a glyph's upload before the draws that read it only
/// within a queue, and the shader program. The first view to draw makes it.
struct MetalContext {
    /// The system's default GPU, or nil where there's none.
    static let device = MTLCreateSystemDefaultDevice()

    let device: any MTLDevice
    let queue: any MTLCommandQueue
    let pipeline: any MTLRenderPipelineState

    /// The context once it's made, so a view that shows after the first makes its renderer at once.
    @MainActor private(set) static var shared: MetalContext?
    @MainActor private static var making: Task<MetalContext, any Error>?

    /// Makes the context, or waits for it while another view does.
    @MainActor static func make() async throws -> MetalContext {
        if let shared { return shared }
        let task = making ?? Task.detached(priority: .userInitiated) {
            guard let device, let queue = device.makeCommandQueue() else { throw RendererFailure.allocation }
            let library = try await device.makeLibrary(source: gridShader, options: nil)
            let desc = MTLRenderPipelineDescriptor()
            desc.label = "Thrush cell grid"
            desc.vertexFunction = library.makeFunction(name: "terminalVertex")
            desc.fragmentFunction = library.makeFunction(name: "terminalFragment")
            let color = desc.colorAttachments[0]!
            color.pixelFormat = .bgra8Unorm
            color.isBlendingEnabled = true
            color.sourceRGBBlendFactor = .one
            color.destinationRGBBlendFactor = .oneMinusSourceAlpha
            color.sourceAlphaBlendFactor = .one
            color.destinationAlphaBlendFactor = .oneMinusSourceAlpha
            return MetalContext(device: device, queue: queue,
                                pipeline: try await device.makeRenderPipelineState(descriptor: desc))
        }
        making = task
        // A build that fails can start again.
        defer { making = nil }
        let context = try await task.value
        shared = context
        return context
    }
}
