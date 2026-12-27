import SwiftUI
import MetalKit
import QuartzCore
import UIKit
import Foundation

// MARK: - Palette

/// A small, GPU-friendly colour palette extracted from the active artwork.
/// Values are linear-friendly RGB triples in the 0...1 range.
struct CinemaPalette: Equatable {
    var primary: SIMD3<Float>
    var secondary: SIMD3<Float>
    var accent: SIMD3<Float>

    static let brand = CinemaPalette(
        primary: SIMD3<Float>(0.16, 0.74, 0.95),
        secondary: SIMD3<Float>(0.36, 0.30, 0.96),
        accent: SIMD3<Float>(1.00, 0.72, 0.36)
    )

    var primaryColor: Color {
        Color(red: Double(primary.x), green: Double(primary.y), blue: Double(primary.z))
    }

    var secondaryColor: Color {
        Color(red: Double(secondary.x), green: Double(secondary.y), blue: Double(secondary.z))
    }

    var accentColor: Color {
        Color(red: Double(accent.x), green: Double(accent.y), blue: Double(accent.z))
    }

    static func blend(_ value: SIMD3<Float>, toward target: SIMD3<Float>, amount: Float) -> SIMD3<Float> {
        value + (target - value) * amount
    }
}

/// Samples a tiny bitmap of the artwork and chooses vivid, distinct colours.
/// The actual shader works from the palette, so this stays cheap even for
/// thousands of posters and backdrops.
enum CinemaColorExtractor {
    private struct ColorSample {
        let rgb: SIMD3<Float>
        let saturation: Float
        let brightness: Float
        let score: Float
    }

    static func palette(from image: UIImage) -> CinemaPalette {
        guard let cgImage = image.cgImage else { return .brand }
        let side = 14
        var pixels = [UInt8](repeating: 0, count: side * side * 4)
        guard let context = CGContext(
            data: &pixels,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: side * 4,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue
        ) else { return .brand }

        context.interpolationQuality = .low
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: side, height: side))

        var samples: [ColorSample] = []
        samples.reserveCapacity(side * side)
        for index in stride(from: 0, to: pixels.count, by: 4) {
            let r = Float(pixels[index]) / 255
            let g = Float(pixels[index + 1]) / 255
            let b = Float(pixels[index + 2]) / 255
            let maxChannel = max(r, max(g, b))
            guard maxChannel > 0.08 else { continue }
            let minChannel = min(r, min(g, b))
            let delta = maxChannel - minChannel
            let saturation = maxChannel > 0 ? delta / maxChannel : 0
            let score = (0.25 + saturation * 0.95) * (0.35 + maxChannel)
            samples.append(ColorSample(
                rgb: SIMD3<Float>(r, g, b),
                saturation: saturation,
                brightness: maxChannel,
                score: score
            ))
        }
        guard !samples.isEmpty else { return .brand }

        let ranked = samples.sorted { $0.score > $1.score }
        let primarySamples = Array(ranked.prefix(min(18, ranked.count)))
        let primaryBase = average(primarySamples) ?? CinemaPalette.brand.primary
        let primaryHue = hsb(from: primaryBase).h

        let secondarySamples = ranked.dropFirst(primarySamples.count).filter { sample in
            let distance = hueDistance(hsb(from: sample.rgb).h, primaryHue)
            return distance > 0.07 && sample.saturation > 0.14
        }
        let secondaryBase = average(Array(secondarySamples.prefix(14))) ?? rotateHue(primaryBase, by: 0.12)

        let primaryHSB = hsb(from: primaryBase)
        let secondaryHSB = hsb(from: secondaryBase)
        let primary = rgb(
            hue: primaryHSB.h,
            saturation: max(0.58, primaryHSB.s),
            brightness: max(0.84, primaryHSB.b)
        )
        let secondary = rgb(
            hue: secondaryHSB.h,
            saturation: max(0.56, secondaryHSB.s),
            brightness: max(0.78, secondaryHSB.b)
        )
        let accent = rgb(
            hue: (primaryHSB.h + 0.08).truncatingRemainder(dividingBy: 1),
            saturation: 0.74,
            brightness: 1.0
        )
        return CinemaPalette(primary: primary, secondary: secondary, accent: accent)
    }

    private static func average(_ samples: [ColorSample]) -> SIMD3<Float>? {
        guard !samples.isEmpty else { return nil }
        var total = SIMD3<Float>(repeating: 0)
        for sample in samples { total += sample.rgb }
        return total / Float(samples.count)
    }

    private static func hsb(from value: SIMD3<Float>) -> (h: Float, s: Float, b: Float) {
        let r = value.x
        let g = value.y
        let b = value.z
        let maxChannel = max(r, max(g, b))
        let minChannel = min(r, min(g, b))
        let delta = maxChannel - minChannel
        var hue: Float = 0
        if delta > 0.0001 {
            if maxChannel == r {
                hue = ((g - b) / delta).truncatingRemainder(dividingBy: 6) / 6
            } else if maxChannel == g {
                hue = ((b - r) / delta + 2) / 6
            } else {
                hue = ((r - g) / delta + 4) / 6
            }
            if hue < 0 { hue += 1 }
        }
        let saturation = maxChannel > 0 ? delta / maxChannel : 0
        return (hue, saturation, maxChannel)
    }

    private static func rgb(hue: Float, saturation: Float, brightness: Float) -> SIMD3<Float> {
        let wrapped = hue - floor(hue)
        let h6 = wrapped * 6
        let sector = Int(floor(h6)) % 6
        let fraction = h6 - floor(h6)
        let p = brightness * (1 - saturation)
        let q = brightness * (1 - saturation * fraction)
        let t = brightness * (1 - saturation * (1 - fraction))
        switch sector {
        case 0: return SIMD3<Float>(brightness, t, p)
        case 1: return SIMD3<Float>(q, brightness, p)
        case 2: return SIMD3<Float>(p, brightness, t)
        case 3: return SIMD3<Float>(p, q, brightness)
        case 4: return SIMD3<Float>(t, p, brightness)
        default: return SIMD3<Float>(brightness, p, q)
        }
    }

    private static func hueDistance(_ a: Float, _ b: Float) -> Float {
        let delta = abs(a - b).truncatingRemainder(dividingBy: 1)
        return min(delta, 1 - delta)
    }

    private static func rotateHue(_ value: SIMD3<Float>, by amount: Float) -> SIMD3<Float> {
        let color = hsb(from: value)
        return rgb(
            hue: (color.h + amount).truncatingRemainder(dividingBy: 1),
            saturation: color.s,
            brightness: color.b
        )
    }
}

// MARK: - Metal atmosphere

enum CinemaAtmosphereStyle: Int {
    case ambient = 0
    case screening = 1
    case library = 2
    case collection = 3
    case series = 4
}

private struct CinemaGPUUniforms {
    // All fields are float4 so the Swift and Metal layouts stay identical.
    var viewport: SIMD4<Float>   // x: width, y: height, z: time, w: energy
    var primary: SIMD4<Float>    // rgb, a
    var secondary: SIMD4<Float>  // rgb, a
    var accent: SIMD4<Float>     // rgb, a
    var controls: SIMD4<Float>   // x: grain, y: motion, z: style, w: reserved
}

private enum CinemaShaderSource {
    // Compiling once per device keeps the Xcode project free of extra build
    // phases. The shader is shared by every atmosphere view and runs at 50-72%
    // of display resolution.
    static let metal = """
    #include <metal_stdlib>
    using namespace metal;

    struct CinemaUniforms {
        float4 viewport;
        float4 primary;
        float4 secondary;
        float4 accent;
        float4 controls;
    };

    struct CinemaVertexOut {
        float4 position [[position]];
        float2 uv;
    };

    vertex CinemaVertexOut cinemaVertex(uint vertexID [[vertex_id]]) {
        float2 corner = float2(float((vertexID << 1) & 2), float(vertexID & 2));
        CinemaVertexOut out;
        out.position = float4(corner * 2.0 - 1.0, 0.0, 1.0);
        out.uv = float2(corner.x, 1.0 - corner.y);
        return out;
    }

    float cinemaHash(float2 p) {
        float3 p3 = fract(p.xyx * 0.1031);
        p3 += dot(p3, p3.yzx + 33.33);
        return fract((p3.x + p3.y) * p3.z);
    }

    float cinemaNoise(float2 p) {
        float2 i = floor(p);
        float2 f = fract(p);
        float2 u = f * f * (3.0 - 2.0 * f);
        float a = cinemaHash(i);
        float b = cinemaHash(i + float2(1.0, 0.0));
        float c = cinemaHash(i + float2(0.0, 1.0));
        float d = cinemaHash(i + float2(1.0, 1.0));
        return mix(mix(a, b, u.x), mix(c, d, u.x), u.y);
    }

    float cinemaFBM(float2 p) {
        float value = 0.0;
        float amplitude = 0.5;
        for (int i = 0; i < 4; ++i) {
            value += amplitude * cinemaNoise(p);
            p = p * 2.03 + float2(17.1, 9.2);
            amplitude *= 0.5;
        }
        return value;
    }

    fragment float4 cinemaFragment(
        CinemaVertexOut in [[stage_in]],
        constant CinemaUniforms &uniforms [[buffer(0)]]
    ) {
        float2 resolution = max(uniforms.viewport.xy, float2(1.0, 1.0));
        float time = uniforms.viewport.z;
        float energy = uniforms.viewport.w;
        float grain = uniforms.controls.x;
        float motion = uniforms.controls.y;
        float style = uniforms.controls.z;

        float2 uv = in.uv;
        float aspect = resolution.x / resolution.y;
        float2 p = (uv - 0.5) * float2(aspect, 1.0);
        float t = time * (0.25 + 0.75 * motion);

        // Slow domain warp keeps the ribbons organic without hard edges.
        float2 warp = float2(
            cinemaFBM(p * 1.35 + float2(t * 0.07, -t * 0.05)),
            cinemaFBM(p * 1.35 + float2(-t * 0.06, t * 0.08) + 11.3)
        );
        float2 q = p + (warp - 0.5) * 0.55 + float2(style * 0.11, 0.0);

        // Two broad aurora folds and a soft curtain behind the interface.
        float yA = q.y + 0.30 + 0.10 * sin(q.x * 2.4 + t * 0.40 + style * 1.7);
        float bandA = exp(-yA * yA * 16.0);
        float foldA = 0.55 + 0.45 * sin(q.x * 4.2 - t * 0.30 + warp.x * 4.0);
        float ribbonA = bandA * smoothstep(0.30, 0.95, foldA);

        float yB = q.y - 0.20 + 0.12 * sin(q.x * 1.9 - t * 0.33 + 1.7 + style);
        float bandB = exp(-yB * yB * 11.0);
        float foldB = 0.5 + 0.5 * sin(q.x * 3.4 + t * 0.24 + warp.y * 4.2 + 2.0);
        float ribbonB = bandB * smoothstep(0.35, 1.0, foldB);

        float curtain = cinemaFBM(float2(q.x * 1.2 + t * 0.11, q.y * 2.6 - t * 0.08));
        curtain = smoothstep(0.42, 0.82, curtain);

        // Two drifting light pools and a horizontal anamorphic flare.
        float2 poolA = float2(-0.45 + 0.25 * sin(style * 2.1), 0.36);
        float2 poolDifferenceA = p - poolA;
        float glowA = exp(-dot(poolDifferenceA, poolDifferenceA) * 2.4);
        float2 poolB = float2(0.52, -0.22 + 0.08 * cos(t * 0.20));
        float2 poolDifferenceB = p - poolB;
        float glowB = exp(-dot(poolDifferenceB, poolDifferenceB) * 3.1);

        float streakY = 0.06 + 0.10 * sin(style * 1.3 + 0.4);
        float streak = exp(-pow(abs(p.y - streakY) * 16.0, 1.4)) * exp(-pow(abs(p.x) * 0.9, 2.0));
        float streakFlare = exp(-abs(p.y - streakY) * 90.0) * (1.0 - smoothstep(0.0, 0.9, abs(p.x))) * 0.5;

        // Sparse bokeh dust in a coarse moving grid; one mote per cell.
        float dust = 0.0;
        float2 grid = float2(aspect, 1.0) * 10.0;
        float2 cell = floor(uv * grid);
        float2 local = fract(uv * grid) - 0.5;
        float seed = cinemaHash(cell + float2(3.1, 7.7));
        float2 drift = float2(sin(t * 0.17 + seed * 31.0), cos(t * 0.13 + seed * 47.0)) * 0.28;
        float radius = mix(0.035, 0.085, seed);
        float2 mote = local - drift;
        float spark = exp(-dot(mote, mote) / (radius * radius * 0.22));
        float twinkle = 0.5 + 0.5 * sin(t * 0.9 + seed * 50.0);
        dust = spark * smoothstep(0.55, 1.0, seed) * twinkle;

        float3 color = float3(0.0);
        color += uniforms.primary.rgb * ribbonA * 0.42;
        color += uniforms.secondary.rgb * ribbonB * 0.34;
        color += mix(uniforms.primary.rgb, uniforms.accent.rgb, 0.55) * curtain * 0.22;
        color += uniforms.primary.rgb * glowA * 0.30;
        color += uniforms.secondary.rgb * glowB * 0.26;
        color += uniforms.accent.rgb * streak * 0.20;
        color += mix(uniforms.accent.rgb, float3(1.0), 0.4) * streakFlare * 0.35;
        color += uniforms.accent.rgb * dust * 0.55;
        color += uniforms.primary.rgb * dust * 0.22;

        // Subtle interference and fine film grain carried in premultiplied alpha.
        float interference = 0.5 + 0.5 * sin((p.x * 3.0 - p.y * 1.4) * 30.0 + t * 0.6);
        color *= 0.92 + 0.08 * interference;
        color *= max(energy, 0.0);
        color = clamp(color, float3(0.0), float3(1.0));

        float alpha = clamp(
            dot(color, float3(0.2126, 0.7152, 0.0722)) * 1.10
                + max(ribbonA, ribbonB) * 0.10
                + dust * 0.14,
            0.0,
            0.68
        ) * clamp(energy, 0.0, 1.25);
        alpha = clamp(alpha, 0.0, 0.78);

        float grainValue = cinemaHash(floor(uv * resolution) + floor(time * 24.0) * 0.37);
        color += float3((grainValue - 0.5) * grain * 0.055);
        color = clamp(color, float3(0.0), float3(1.0));

        return float4(color * alpha, alpha);
    }
    """
}

/// Compiles the cinema shader once per device and pixel format. Every screen
/// reuses the same pipeline state instead of recompiling MSL on the main thread.
private final class CinemaPipelineCache {
    static let shared = CinemaPipelineCache()
    private let lock = NSLock()
    private var entries: [(device: MTLDevice, format: UInt, state: MTLRenderPipelineState)] = []

    func pipeline(device: MTLDevice, pixelFormat: MTLPixelFormat) -> MTLRenderPipelineState? {
        lock.lock()
        defer { lock.unlock() }
        if let cached = entries.first(where: {
            ($0.device as AnyObject) === (device as AnyObject) && $0.format == pixelFormat.rawValue
        }) {
            return cached.state
        }

        let library: MTLLibrary
        do {
            library = try device.makeLibrary(source: CinemaShaderSource.metal, options: nil)
        } catch {
            print("OGTV cinema shader compile failed: \(error)")
            return nil
        }
        guard let vertex = library.makeFunction(name: "cinemaVertex"),
              let fragment = library.makeFunction(name: "cinemaFragment") else { return nil }

        let descriptor = MTLRenderPipelineDescriptor()
        descriptor.vertexFunction = vertex
        descriptor.fragmentFunction = fragment
        descriptor.colorAttachments[0].pixelFormat = pixelFormat
        descriptor.colorAttachments[0].isBlendingEnabled = true
        descriptor.colorAttachments[0].rgbBlendOperation = .add
        descriptor.colorAttachments[0].alphaBlendOperation = .add
        descriptor.colorAttachments[0].sourceRGBBlendFactor = .one
        descriptor.colorAttachments[0].destinationRGBBlendFactor = .oneMinusSourceAlpha
        descriptor.colorAttachments[0].sourceAlphaBlendFactor = .one
        descriptor.colorAttachments[0].destinationAlphaBlendFactor = .oneMinusSourceAlpha

        do {
            let state = try device.makeRenderPipelineState(descriptor: descriptor)
            entries.append((device: device, format: pixelFormat.rawValue, state: state))
            return state
        } catch {
            print("OGTV cinema pipeline failed: \(error)")
            return nil
        }
    }
}

private final class CinemaMetalRenderer: NSObject, MTKViewDelegate {
    private let commandQueue: MTLCommandQueue
    private let pipeline: MTLRenderPipelineState
    private let startTime = CACurrentMediaTime()
    private var targetPalette = CinemaPalette.brand
    private var currentPalette = CinemaPalette.brand
    private var style: CinemaAtmosphereStyle = .ambient
    private var energy: Float = 1
    private var grain: Float = 1

    init?(device: MTLDevice, pixelFormat: MTLPixelFormat) {
        guard let queue = device.makeCommandQueue(),
              let state = CinemaPipelineCache.shared.pipeline(device: device, pixelFormat: pixelFormat) else { return nil }
        commandQueue = queue
        pipeline = state
        super.init()
    }

    func update(palette: CinemaPalette, style: CinemaAtmosphereStyle, energy: Float, grain: Float) {
        targetPalette = palette
        self.style = style
        self.energy = energy
        self.grain = grain
    }

    func mtkView(_ view: MTKView, drawableSizeWillChange size: CGSize) { }

    func draw(in view: MTKView) {
        guard let drawable = view.currentDrawable,
              let renderPass = view.currentRenderPassDescriptor,
              let commandBuffer = commandQueue.makeCommandBuffer(),
              let encoder = commandBuffer.makeRenderCommandEncoder(descriptor: renderPass) else { return }

        // Ease colour changes so artwork transitions do not snap.
        let amount: Float = view.isPaused ? 1.0 : 0.055
        currentPalette.primary = CinemaPalette.blend(currentPalette.primary, toward: targetPalette.primary, amount: amount)
        currentPalette.secondary = CinemaPalette.blend(currentPalette.secondary, toward: targetPalette.secondary, amount: amount)
        currentPalette.accent = CinemaPalette.blend(currentPalette.accent, toward: targetPalette.accent, amount: amount)

        let width = Float(max(view.drawableSize.width, 1))
        let height = Float(max(view.drawableSize.height, 1))
        let elapsed = Float(max(0, CACurrentMediaTime() - startTime))
        var uniforms = CinemaGPUUniforms(
            viewport: SIMD4<Float>(width, height, elapsed, energy),
            primary: SIMD4<Float>(currentPalette.primary.x, currentPalette.primary.y, currentPalette.primary.z, 1),
            secondary: SIMD4<Float>(currentPalette.secondary.x, currentPalette.secondary.y, currentPalette.secondary.z, 1),
            accent: SIMD4<Float>(currentPalette.accent.x, currentPalette.accent.y, currentPalette.accent.z, 1),
            controls: SIMD4<Float>(grain, 1, Float(style.rawValue), 0)
        )

        encoder.setRenderPipelineState(pipeline)
        encoder.setFragmentBytes(&uniforms, length: MemoryLayout<CinemaGPUUniforms>.stride, index: 0)
        encoder.drawPrimitives(type: .triangleStrip, vertexStart: 0, vertexCount: 4)
        encoder.endEncoding()
        commandBuffer.present(drawable)
        commandBuffer.commit()
    }
}

/// Reduced-resolution Metal view. The shader is all soft gradients, so rendering
/// at 50-72% of the display size looks smooth and leaves GPU headroom for the
/// SwiftUI layers and video playback.
private final class CinemaMTKView: MTKView {
    var renderScale: CGFloat = 0.72 {
        didSet {
            if oldValue != renderScale { updateDrawableSize() }
        }
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        updateDrawableSize()
        if isPaused && enableSetNeedsDisplay { setNeedsDisplay() }
    }

    private func updateDrawableSize() {
        let size = bounds.size
        guard size.width > 1, size.height > 1 else { return }
        let scale = max(0.35, min(1.0, renderScale)) * max(contentScaleFactor, 1.0)
        let target = CGSize(
            width: max(2, (size.width * scale).rounded()),
            height: max(2, (size.height * scale).rounded())
        )
        if drawableSize != target { drawableSize = target }
    }
}

private struct CinemaMetalSurface: UIViewRepresentable {
    let palette: CinemaPalette
    let style: CinemaAtmosphereStyle
    let energy: Double
    let grain: Double
    let animating: Bool
    let renderScale: CGFloat
    let frameRate: Int

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeUIView(context: Context) -> CinemaMTKView {
        let view = CinemaMTKView()
        view.autoResizeDrawable = false
        view.isOpaque = false
        view.backgroundColor = .clear
        view.clearColor = MTLClearColorMake(0, 0, 0, 0)
        view.colorPixelFormat = .bgra8Unorm
        view.framebufferOnly = true
        view.layer.isOpaque = false
        view.renderScale = renderScale
        view.preferredFramesPerSecond = frameRate

        let device = MTLCreateSystemDefaultDevice()
        view.device = device
        if let device,
           let renderer = CinemaMetalRenderer(device: device, pixelFormat: view.colorPixelFormat) {
            renderer.update(palette: palette, style: style, energy: Float(energy), grain: Float(grain))
            context.coordinator.renderer = renderer
            view.delegate = renderer
        }
        context.coordinator.configure(view, animating: animating)
        return view
    }

    func updateUIView(_ view: CinemaMTKView, context: Context) {
        view.renderScale = renderScale
        view.preferredFramesPerSecond = frameRate
        context.coordinator.renderer?.update(
            palette: palette,
            style: style,
            energy: Float(energy),
            grain: Float(grain)
        )
        context.coordinator.configure(view, animating: animating)
    }

    static func dismantleUIView(_ view: CinemaMTKView, coordinator: Coordinator) {
        view.isPaused = true
        view.delegate = nil
        coordinator.renderer = nil
    }

    @MainActor
    final class Coordinator {
        var renderer: CinemaMetalRenderer?

        func configure(_ view: CinemaMTKView, animating: Bool) {
            if animating {
                if view.isPaused || view.enableSetNeedsDisplay {
                    view.enableSetNeedsDisplay = false
                    view.isPaused = false
                }
            } else {
                view.isPaused = true
                view.enableSetNeedsDisplay = true
                // Redraw on every update so palette and effect changes appear
                // even when the atmosphere is a single static frame.
                view.setNeedsDisplay()
            }
        }
    }
}

/// GPU aurora, lens flare, floating dust and film grain tuned to the active
/// artwork. Respects Reduce Motion, the app's effects setting and scene phase.
struct CinemaAtmosphereView: View {
    var palette: CinemaPalette = .brand
    var style: CinemaAtmosphereStyle = .ambient
    var intensity: Double = 1.0
    var active: Bool = true
    var suspended: Bool = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @AppStorage("ogtv.effects.level") private var effectLevel = "cinematic"

    private var enabled: Bool {
        effectLevel != "off" && active && scenePhase == .active
    }

    private var animating: Bool {
        enabled && !reduceMotion && !suspended
    }

    private var profile: (energy: Double, grain: Double, scale: CGFloat, fps: Int) {
        switch effectLevel {
        case "balanced":
            return (intensity * 0.80, 0.55, 0.50, 24)
        case "off":
            return (0, 0, 0.50, 1)
        default:
            return (intensity, 1.0, 0.72, 30)
        }
    }

    var body: some View {
        let profile = self.profile
        CinemaMetalSurface(
            palette: palette,
            style: style,
            energy: profile.energy,
            grain: profile.grain,
            animating: animating,
            renderScale: profile.scale,
            frameRate: profile.fps
        )
        .opacity(enabled ? 1 : 0)
        .allowsHitTesting(false)
        .accessibilityHidden(true)
    }
}

// MARK: - Orb

/// A luminous projector-like orb used on boot, loading and empty states.
struct CinemaOrb: View {
    var palette: CinemaPalette = .brand
    var size: CGFloat = 132
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var spin = false

    var body: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(
                    colors: [palette.primaryColor.opacity(0.9), palette.secondaryColor.opacity(0.5), .clear],
                    center: .center,
                    startRadius: 2,
                    endRadius: size * 0.72
                ))
                .frame(width: size * 1.75, height: size * 1.75)
                .blur(radius: size * 0.22)
                .opacity(0.78)

            Circle()
                .fill(AngularGradient(
                    colors: [palette.primaryColor, palette.secondaryColor, palette.accentColor, palette.primaryColor],
                    center: .center
                ))
                .frame(width: size, height: size)
                .blur(radius: size * 0.16)
                .opacity(0.88)
                .rotationEffect(.degrees(spin ? 360 : 0))

            Circle()
                .fill(RadialGradient(
                    colors: [.white.opacity(0.95), palette.primaryColor.opacity(0.72), palette.secondaryColor.opacity(0.22)],
                    center: UnitPoint(x: 0.32, y: 0.28),
                    startRadius: 2,
                    endRadius: size * 0.62
                ))
                .frame(width: size * 0.62, height: size * 0.62)
                .blur(radius: 0.4)

            Circle()
                .strokeBorder(
                    LinearGradient(
                        colors: [.white.opacity(0.65), .white.opacity(0.04)],
                        startPoint: .topLeading,
                        endPoint: .bottomTrailing
                    ),
                    lineWidth: 1.5
                )
                .frame(width: size, height: size)

            Circle()
                .trim(from: 0.06, to: 0.32)
                .stroke(
                    AngularGradient(
                        colors: [palette.accentColor.opacity(0.1), palette.accentColor, .white],
                        center: .center
                    ),
                    style: StrokeStyle(lineWidth: 3, lineCap: .round)
                )
                .frame(width: size * 1.22, height: size * 1.22)
                .rotationEffect(.degrees(spin ? 360 : -360))
        }
        .frame(width: size * 1.5, height: size * 1.5)
        .onAppear {
            guard !reduceMotion else { return }
            withAnimation(.linear(duration: 9).repeatForever(autoreverses: false)) {
                spin = true
            }
        }
    }
}

/// Branded full-screen loading state. With a poster URL it shows the poster
/// on a plain dark screen instead of the orb and ambience.
struct CinemaBootView: View {
    let title: String
    var subtitle: String = ""
    var poster: String = ""
    var episodeLabel: String = ""
    var featureTitle: String = ""
    @State private var breathe = false
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    private var hasPoster: Bool { !poster.isEmpty }

    var body: some View {
        ZStack {
            OGTVTheme.background.ignoresSafeArea()
            if !hasPoster {
                CinemaAtmosphereView(palette: .brand, style: .screening, intensity: 0.9)
                    .ignoresSafeArea()
            }
            VStack(spacing: 18) {
                if hasPoster {
                    OGTVArtwork(url: poster, title: title)
                        .frame(width: 320, height: 480)
                        .clipShape(RoundedRectangle(cornerRadius: 24, style: .continuous))
                        .overlay {
                            RoundedRectangle(cornerRadius: 24, style: .continuous)
                                .stroke(Color.white.opacity(0.14), lineWidth: 1)
                        }
                        .shadow(color: .black.opacity(0.55), radius: 28, y: 14)
                        .scaleEffect(breathe ? 1.025 : 0.985)
                        .animation(
                            reduceMotion ? nil : .easeInOut(duration: 2.6).repeatForever(autoreverses: true),
                            value: breathe
                        )
                } else {
                    CinemaOrb(size: 112)
                        .scaleEffect(breathe ? 1.04 : 0.97)
                        .animation(
                            reduceMotion ? nil : .easeInOut(duration: 2.6).repeatForever(autoreverses: true),
                            value: breathe
                        )
                }
                Text("OGTV")
                    .font(.system(size: 17, weight: .black))
                    .tracking(5)
                    .foregroundStyle(OGTVTheme.accent)
                Text(title)
                    .font(.system(size: featureTitle.isEmpty ? 38 : 24, weight: .semibold, design: .serif))
                    .multilineTextAlignment(.center)
                if !featureTitle.isEmpty {
                    Text(featureTitle)
                        .font(.system(size: 44, weight: .semibold, design: .serif))
                        .multilineTextAlignment(.center)
                        .lineLimit(2)
                }
                if !episodeLabel.isEmpty {
                    Text(episodeLabel)
                        .font(.system(size: 46, weight: .bold, design: .monospaced))
                        .foregroundStyle(OGTVTheme.accent)
                        .multilineTextAlignment(.center)
                }
                if !subtitle.isEmpty {
                    Text(subtitle)
                        .font(.system(size: 18, weight: .medium))
                        .foregroundStyle(OGTVTheme.textSecondary)
                        .multilineTextAlignment(.center)
                }
            }
            .padding(44)
        }
        .onAppear { breathe = true }
    }
}
