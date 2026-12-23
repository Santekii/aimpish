import SwiftUI
import UIKit
import ImageIO
import CoreImage

enum Theme {
    static let bg = Color(hex: 0x0B0B0B)
    static let text = Color(hex: 0xECECEC)
    static let dim = Color(hex: 0x8D8D8D)
    static let pink = Color(hex: 0xE9A9C4)
    static let pinkDeep = Color(hex: 0x8E4F6E)
}

extension Color {
    init(hex: UInt32) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: 1
        )
    }
}

// MARK: - Liquid glass

struct GlassBackground: View {
    var radius: CGFloat = 14
    var tint: Color? = nil

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(.ultraThinMaterial)
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: [
                            Color.white.opacity(0.20),
                            Color.white.opacity(0.07),
                            Color.white.opacity(0.10)
                        ],
                        startPoint: .top,
                        endPoint: .bottom
                    )
                )
            )
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.22), .clear],
                        startPoint: .topLeading,
                        endPoint: .center
                    )
                )
            )
            .overlay {
                if let tint {
                    shape.fill(tint.opacity(0.34))
                }
            }
            .overlay(shape.strokeBorder(Color.white.opacity(0.24), lineWidth: 1))
            .shadow(color: .black.opacity(0.30), radius: 16, y: 8)
    }
}

#if compiler(>=6.2)
@available(iOS 26.0, *)
func nativeGlass(tint: Color? = nil, interactive: Bool = false, clear: Bool = false) -> Glass {
    var glass: Glass = clear ? .clear : .regular
    if let tint { glass = glass.tint(tint) }
    if interactive { glass = glass.interactive() }
    return glass
}
#endif

/// Visible sheen/tint layer that sits on top of the system Liquid Glass sample,
/// reproducing the textured glass of the mockup on dark backgrounds.
struct GlassSheen: View {
    var radius: CGFloat = 14
    var tint: Color? = nil
    var strength: CGFloat = 1

    var body: some View {
        let shape = RoundedRectangle(cornerRadius: radius, style: .continuous)
        shape
            .fill(
                LinearGradient(
                    colors: [
                        Color.white.opacity(0.15 * strength),
                        Color.white.opacity(0.045 * strength),
                        Color.white.opacity(0.085 * strength)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )
            .overlay(
                shape.fill(
                    LinearGradient(
                        colors: [Color.white.opacity(0.16 * strength), .clear],
                        startPoint: .topLeading,
                        endPoint: .center
                    )
                )
            )
            .overlay {
                if let tint {
                    shape.fill(tint.opacity(0.16 * strength))
                }
            }
            .overlay(
                shape.strokeBorder(
                    LinearGradient(
                        colors: [Color.white.opacity(0.46), Color.white.opacity(0.14)],
                        startPoint: .top,
                        endPoint: .bottom
                    ),
                    lineWidth: 1
                )
            )
            .allowsHitTesting(false)
    }
}

extension View {
    /// Native Liquid Glass on iOS 26+, hand-made material fallback on older systems.
    @ViewBuilder
    func glass(_ radius: CGFloat = 14, tint: Color? = nil, interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self
                .background { GlassSheen(radius: radius, tint: tint) }
                .glassEffect(
                    nativeGlass(tint: tint, interactive: interactive),
                    in: RoundedRectangle(cornerRadius: radius, style: .continuous)
                )
        } else {
            self.background(GlassBackground(radius: radius, tint: tint))
        }
        #else
        self.background(GlassBackground(radius: radius, tint: tint))
        #endif
    }

    @ViewBuilder
    func glassCircle(interactive: Bool = false) -> some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            self
                .background {
                    Circle()
                        .fill(
                            LinearGradient(
                                colors: [
                                    Color.white.opacity(0.18),
                                    Color.white.opacity(0.055)
                                ],
                                startPoint: .top,
                                endPoint: .bottom
                            )
                        )
                        .overlay(
                            Circle().strokeBorder(
                                LinearGradient(
                                    colors: [Color.white.opacity(0.50), Color.white.opacity(0.14)],
                                    startPoint: .top,
                                    endPoint: .bottom
                                ),
                                lineWidth: 1
                            )
                        )
                        .allowsHitTesting(false)
                }
                .glassEffect(
                    nativeGlass(interactive: interactive),
                    in: Circle()
                )
        } else {
            self.background(GlassBackground(radius: 999))
        }
        #else
        self.background(GlassBackground(radius: 999))
        #endif
    }
}

/// Groups nearby Liquid Glass shapes so the system can sample and morph them together.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        #if compiler(>=6.2)
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
        #else
        content()
        #endif
    }
}

/// Instant feedback button style: reacts on touch-down and never waits for a
/// long press, unlike the interactive glass press effect.
struct ObeliskButtonStyle: ButtonStyle {
    var scale: CGFloat = 0.92
    var opacity: Double = 0.78

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .scaleEffect(configuration.isPressed ? scale : 1)
            .opacity(configuration.isPressed ? opacity : 1)
            .animation(.easeOut(duration: 0.07), value: configuration.isPressed)
    }
}

struct GlassIconButton: View {
    let symbol: String
    var size: CGFloat = 38
    var iconSize: CGFloat = 17
    var action: () -> Void

    var body: some View {
        Button(action: action) {
            Image(systemName: symbol)
                .font(.system(size: iconSize, weight: .medium))
                .foregroundStyle(.white)
                .frame(width: size, height: size)
                .glassCircle()
                .contentShape(Circle())
        }
        .buttonStyle(ObeliskButtonStyle())
    }
}

// MARK: - Artwork cache

/// Decodes artwork once per unique payload and keeps tiny pre-blurred backdrops
/// so the UI never re-decodes or re-blurs full-size covers while rendering.
final class ArtworkCache {
    static let shared = ArtworkCache()

    private let images = NSCache<NSString, UIImage>()
    private let backdrops = NSCache<NSString, UIImage>()
    private let colors = NSCache<NSString, UIColor>()
    private let ciContext = CIContext(options: [.useSoftwareRenderer: false])

    private init() {
        images.countLimit = 140
        images.totalCostLimit = 72 * 1024 * 1024
        backdrops.countLimit = 8
        colors.countLimit = 160
    }

    private func key(for data: Data) -> NSString {
        var hash: UInt64 = 14_695_981_039_346_656_037
        let count = data.count
        let step = max(1, count / 384)
        data.withUnsafeBytes { (raw: UnsafeRawBufferPointer) in
            guard let base = raw.bindMemory(to: UInt8.self).baseAddress, count > 0 else { return }
            var index = 0
            while index < count {
                hash = (hash ^ UInt64(base[index])) &* 1_099_511_628_211
                index += step
            }
            hash = (hash ^ UInt64(base[count - 1])) &* 1_099_511_628_211
        }
        hash = (hash ^ UInt64(count)) &* 1_099_511_628_211
        return "\(count)-\(String(hash, radix: 16))" as NSString
    }

    func image(for data: Data) -> UIImage? {
        let cacheKey = key(for: data)
        if let cached = images.object(forKey: cacheKey) { return cached }
        // Decode straight to a thumbnail: a 3000px cover otherwise gets fully
        // decoded on the main thread the first time it scrolls on screen.
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: 720
        ]
        guard let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else { return nil }
        let image = UIImage(cgImage: cg)
        let cost = Int(max(1, cg.width * cg.height * 4))
        images.setObject(image, forKey: cacheKey, cost: cost)
        return image
    }

    /// High-resolution, genuinely Gaussian-blurred artwork square. It is
    /// rendered once per cover and cached, so the UI gets a smooth backdrop
    /// instead of a 64px mosaic without running a live full-screen blur.
    func backdrop(for data: Data) -> UIImage? {
        let cacheKey = key(for: data)
        if let cached = backdrops.object(forKey: cacheKey) { return cached }
        guard let source = image(for: data), let cg = source.cgImage else { return nil }
        let side = 448
        guard let context = CGContext(
            data: nil,
            width: side,
            height: side,
            bitsPerComponent: 8,
            bytesPerRow: 0,
            space: CGColorSpaceCreateDeviceRGB(),
            bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
        ) else { return nil }
        context.interpolationQuality = .high
        let sw = CGFloat(cg.width)
        let sh = CGFloat(cg.height)
        guard sw > 0, sh > 0 else { return nil }
        let scale = max(CGFloat(side) / sw, CGFloat(side) / sh)
        let dw = sw * scale
        let dh = sh * scale
        context.draw(
            cg,
            in: CGRect(x: (CGFloat(side) - dw) / 2, y: (CGFloat(side) - dh) / 2, width: dw, height: dh)
        )
        guard let filled = context.makeImage() else { return nil }

        var output = filled
        let input = CIImage(cgImage: filled).clampedToExtent()
        let blurred = input.applyingGaussianBlur(sigma: 36)
        if let blurredCG = ciContext.createCGImage(
            blurred,
            from: CGRect(x: 0, y: 0, width: side, height: side)
        ) {
            output = blurredCG
        }
        let result = UIImage(cgImage: output)
        backdrops.setObject(result, forKey: cacheKey)
        return result
    }

    func averageColor(for data: Data) -> UIColor {
        let fallback = UIColor(red: 0.88, green: 0.56, blue: 0.70, alpha: 1)
        let cacheKey = key(for: data)
        if let cached = colors.object(forKey: cacheKey) { return cached }
        guard let image = image(for: data), let cg = image.cgImage else { return fallback }
        var pixel = [UInt8](repeating: 0, count: 4)
        let drawn = pixel.withUnsafeMutableBytes { raw -> Bool in
            guard let context = CGContext(
                data: raw.baseAddress,
                width: 1,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 4,
                space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue
            ) else { return false }
            context.draw(cg, in: CGRect(x: 0, y: 0, width: 1, height: 1))
            return true
        }
        guard drawn else { return fallback }
        let color = UIColor(
            red: CGFloat(pixel[0]) / 255,
            green: CGFloat(pixel[1]) / 255,
            blue: CGFloat(pixel[2]) / 255,
            alpha: 1
        )
        colors.setObject(color, forKey: cacheKey)
        return color
    }
}

/// Light sheen laid over square artwork (mockup `.art::before`, `.cv::after`).
struct CoverSheen: View {
    var radius: CGFloat = 14

    var body: some View {
        RoundedRectangle(cornerRadius: radius, style: .continuous)
            .fill(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.24), location: 0),
                        .init(color: Color.white.opacity(0.04), location: 0.42),
                        .init(color: .clear, location: 1)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            .allowsHitTesting(false)
    }
}

// MARK: - Cover art

/// Aspect-fit artwork inside a fixed box: never crops and never stretches,
/// and never changes the size of the surrounding layout.
struct FittedCover: View {
    var data: Data?
    var seed: String
    var radius: CGFloat = 26

    static func fit(_ image: CGSize, in box: CGSize) -> CGSize {
        guard image.width > 0, image.height > 0, box.width > 0, box.height > 0 else {
            return .zero
        }
        let scale = min(box.width / image.width, box.height / image.height)
        return CGSize(width: image.width * scale, height: image.height * scale)
    }

    var body: some View {
        GeometryReader { geo in
            let box = geo.size
            ZStack {
                if let data, let image = ArtworkCache.shared.image(for: data) {
                    let size = Self.fit(image.size, in: box)
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .frame(width: max(1, size.width), height: max(1, size.height))
                        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                        .overlay(CoverSheen(radius: radius))
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(.white.opacity(0.28), lineWidth: 1)
                        )
                        .shadow(color: .black.opacity(0.45), radius: 22, y: 14)
                } else {
                    FallbackCover(seed: seed)
                        .frame(width: min(box.width, box.height), height: min(box.width, box.height))
                        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
                        .overlay(CoverSheen(radius: radius))
                        .overlay(
                            RoundedRectangle(cornerRadius: radius, style: .continuous)
                                .strokeBorder(.white.opacity(0.28), lineWidth: 1)
                        )
                }
            }
            .frame(width: box.width, height: box.height)
        }
    }
}

struct CoverArt: View {
    var data: Data?
    var seed: String
    var radius: CGFloat = 0

    var body: some View {
        Group {
            if let data, let image = ArtworkCache.shared.image(for: data) {
                Image(uiImage: image)
                    .resizable()
                    .scaledToFill()
            } else {
                FallbackCover(seed: seed)
            }
        }
        .clipShape(RoundedRectangle(cornerRadius: radius, style: .continuous))
    }
}

private func stableHash(_ value: String) -> UInt32 {
    var hash: UInt32 = 5381
    for byte in value.utf8 {
        hash = (hash &* 33) &+ UInt32(byte)
    }
    return hash
}

struct FallbackCover: View {
    let seed: String

    var body: some View {
        let hue = Double(stableHash(seed) % 360) / 360
        GeometryReader { geo in
            let side = max(geo.size.width, geo.size.height)
            ZStack {
                LinearGradient(
                    colors: [
                        Color(hue: hue, saturation: 0.28, brightness: 0.98),
                        Color(hue: hue, saturation: 0.46, brightness: 0.88),
                        Color(hue: hue, saturation: 0.56, brightness: 0.52)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [.white.opacity(0.95), .white.opacity(0)],
                            center: .center,
                            startRadius: 0,
                            endRadius: side * 0.34
                        )
                    )
                    .frame(width: side * 0.62, height: side * 0.62)
                    .offset(x: -side * 0.22, y: -side * 0.26)

                Circle()
                    .fill(
                        RadialGradient(
                            colors: [Theme.pink.opacity(0.9), Theme.pink.opacity(0)],
                            center: .center,
                            startRadius: 0,
                            endRadius: side * 0.38
                        )
                    )
                    .frame(width: side * 0.66, height: side * 0.66)
                    .offset(x: side * 0.26, y: side * 0.28)
            }
        }
    }
}

struct CoverBackdrop: View {
    var data: Data?
    var seed: String

    var body: some View {
        GeometryReader { geo in
            ZStack {
                if let data, let image = ArtworkCache.shared.backdrop(for: data) {
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .opacity(0.95)
                } else {
                    FallbackCover(seed: seed)
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                }

                LinearGradient(
                    colors: [
                        .black.opacity(0.20),
                        .black.opacity(0.04),
                        .black.opacity(0.26)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            }
            .frame(width: geo.size.width, height: geo.size.height)
            .clipped()
        }
        .ignoresSafeArea()
    }
}

/// Dark cover-derived texture for secondary screens. Gives native Liquid
/// Glass something to refract instead of sitting on flat black.
struct AmbientBackdrop: View {
    var data: Data?
    var seed: String
    var intensity: Double = 0.46

    var body: some View {
        ZStack {
            Theme.bg

            CoverBackdrop(data: data, seed: seed)
                .opacity(intensity)

            LinearGradient(
                colors: [
                    Color.black.opacity(0.18),
                    Color.black.opacity(0.24),
                    Color.black.opacity(0.46)
                ],
                startPoint: .top,
                endPoint: .bottom
            )
        }
        .ignoresSafeArea()
    }
}

/// Colour palette for the bottom glass panels, derived from the current cover
/// so the glass picks up several related hues instead of one flat tint.
struct PanelPalette {
    let accent: Color
    let light: Color
    let warm: Color
    let deep: Color
    let glow: Color

    init(data: Data?, seed: String) {
        var hue: Double = Double(stableHash(seed) % 360) / 360
        var sat: Double = 0.42
        var bri: Double = 0.70
        if let data {
            var h: CGFloat = 0
            var s: CGFloat = 0
            var b: CGFloat = 0
            var a: CGFloat = 0
            if ArtworkCache.shared.averageColor(for: data).getHue(&h, saturation: &s, brightness: &b, alpha: &a) {
                hue = Double(h)
                sat = Double(s)
                bri = Double(b)
            }
        }
        func wrap(_ value: Double) -> Double {
            value - floor(value)
        }
        accent = Color(
            hue: wrap(hue),
            saturation: min(0.82, max(0.30, sat + 0.08)),
            brightness: min(0.92, max(0.52, bri + 0.06))
        )
        light = Color(
            hue: wrap(hue + 0.07),
            saturation: min(0.70, max(0.22, sat * 0.75 + 0.12)),
            brightness: min(0.98, max(0.70, bri + 0.16))
        )
        warm = Color(
            hue: wrap(hue - 0.11),
            saturation: min(0.80, max(0.32, sat * 0.9 + 0.15)),
            brightness: min(0.88, max(0.50, bri - 0.04))
        )
        deep = Color(
            hue: wrap(hue + 0.02),
            saturation: min(0.42, max(0.18, sat * 0.55 + 0.10)),
            brightness: 0.15
        )
        glow = Color(hue: wrap(hue + 0.04), saturation: 0.22, brightness: 1.0)
    }
}

/// Multi-layer glass used by the two bottom slabs (player transport panel and
/// the music-page mini-player panel). Instead of one flat tint it stacks: a
/// tinted deep base, the blurred cover, a diagonal wash across three
/// cover-derived hues, corner light blooms, native Liquid Glass (or a
/// material fallback), specular streaks and a lit rim.
private struct PanelGlassSurface: View {
    var data: Data?
    var seed: String
    var radius: CGFloat
    var textureOpacity: Double
    var dimOpacity: Double

    var body: some View {
        let shape = TopRoundedRectangle(radius: radius)
        let p = PanelPalette(data: data, seed: seed)
        ZStack {
            // 1. Deep cover-tinted base with a multi-stop vertical gradient.
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: p.deep.opacity(dimOpacity), location: 0.0),
                        .init(color: Color.black.opacity(min(0.92, dimOpacity + 0.06)), location: 0.52),
                        .init(color: Color.black.opacity(min(0.96, dimOpacity + 0.16)), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                )
            )

            // 2. Cached, pre-blurred cover texture gives the glass real
            //    colour variation instead of one uniform layer.
            if let data, let image = ArtworkCache.shared.backdrop(for: data) {
                GeometryReader { geo in
                    Image(uiImage: image)
                        .resizable()
                        .interpolation(.high)
                        .scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height)
                        .clipped()
                        .saturation(1.55)
                        .contrast(1.05)
                }
                .opacity(textureOpacity)
            } else {
                FallbackCover(seed: seed)
                    .saturation(1.3)
                    .opacity(textureOpacity * 0.85)
            }

            // 3. Diagonal colour wash: cover hue -> analogous light hue ->
            //    shifted warm hue, so the panel never leans into one colour.
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: p.accent.opacity(0.56), location: 0.0),
                        .init(color: p.light.opacity(0.26), location: 0.30),
                        .init(color: p.accent.opacity(0.10), location: 0.54),
                        .init(color: p.warm.opacity(0.34), location: 0.80),
                        .init(color: p.deep.opacity(0.46), location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )

            // 4. Radial light blooms from three different spots.
            shape.fill(
                RadialGradient(
                    colors: [p.glow.opacity(0.46), p.light.opacity(0.16), .clear],
                    center: UnitPoint(x: 0.14, y: 0.02),
                    startRadius: 0,
                    endRadius: 230
                )
            )
            shape.fill(
                RadialGradient(
                    colors: [p.warm.opacity(0.40), p.accent.opacity(0.14), .clear],
                    center: UnitPoint(x: 0.90, y: 0.96),
                    startRadius: 0,
                    endRadius: 250
                )
            )
            shape.fill(
                RadialGradient(
                    colors: [p.light.opacity(0.22), .clear],
                    center: UnitPoint(x: 0.62, y: 0.30),
                    startRadius: 0,
                    endRadius: 170
                )
            )

            // 5. Native Liquid Glass layer: blurs/refracts everything below.
            #if compiler(>=6.2)
            if #available(iOS 26.0, *) {
                Color.clear
                    .glassEffect(nativeGlass(clear: true), in: shape)
            } else {
                shape.fill(.ultraThinMaterial)
            }
            #else
            shape.fill(.ultraThinMaterial)
            #endif

            // 6. Specular streaks laid over the glass.
            shape.fill(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.20), location: 0.0),
                        .init(color: Color.white.opacity(0.05), location: 0.26),
                        .init(color: .clear, location: 0.48),
                        .init(color: Color.white.opacity(0.07), location: 0.72),
                        .init(color: .clear, location: 1.0)
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            )
            shape.fill(
                LinearGradient(
                    colors: [.white.opacity(0.13), .white.opacity(0.02), .clear],
                    startPoint: .top,
                    endPoint: .center
                )
            )

            GlassSheen(radius: radius, strength: 1.0)

            // 7. Lit rim: gradient border plus a crisp top inner edge.
            shape.stroke(
                LinearGradient(
                    stops: [
                        .init(color: Color.white.opacity(0.52), location: 0.0),
                        .init(color: p.glow.opacity(0.24), location: 0.35),
                        .init(color: Color.white.opacity(0.10), location: 0.70),
                        .init(color: Color.white.opacity(0.30), location: 1.0)
                    ],
                    startPoint: .top,
                    endPoint: .bottom
                ),
                lineWidth: 1
            )
            shape.stroke(
                LinearGradient(
                    colors: [Color.white.opacity(0.42), .clear],
                    startPoint: .top,
                    endPoint: UnitPoint(x: 0.5, y: 0.16)
                ),
                lineWidth: 1.2
            )
            .blur(radius: 0.4)
        }
        .clipShape(shape)
    }
}

/// Bottom panel of the music page: cover-filled Liquid Glass above the list.
struct CoverPanelBackground: View {
    var data: Data?
    var seed: String
    var radius: CGFloat = 24
    var dim: Double = 0.24

    var body: some View {
        PanelGlassSurface(
            data: data,
            seed: seed,
            radius: radius,
            textureOpacity: 0.52,
            dimOpacity: dim
        )
    }
}

/// Bottom panel of the player: the same multi-layer glass, with a lighter
/// cover texture so it reads as glass over the full-bleed cover backdrop.
struct GlassPanelBackground: View {
    var data: Data? = nil
    var seed: String = "Obelisk"
    var radius: CGFloat = 26

    var body: some View {
        PanelGlassSurface(
            data: data,
            seed: seed,
            radius: radius,
            textureOpacity: 0.40,
            dimOpacity: 0.30
        )
    }
}

// MARK: - Shapes

struct TopRoundedRectangle: Shape {
    var radius: CGFloat = 26

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.addLine(to: CGPoint(x: rect.minX, y: rect.minY + radius))
        path.addQuadCurve(
            to: CGPoint(x: rect.minX + radius, y: rect.minY),
            control: CGPoint(x: rect.minX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + radius),
            control: CGPoint(x: rect.maxX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

struct RightRoundedRectangle: Shape {
    var radius: CGFloat = 26

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.move(to: CGPoint(x: rect.minX, y: rect.minY))
        path.addLine(to: CGPoint(x: rect.maxX - radius, y: rect.minY))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX, y: rect.minY + radius),
            control: CGPoint(x: rect.maxX, y: rect.minY)
        )
        path.addLine(to: CGPoint(x: rect.maxX, y: rect.maxY - radius))
        path.addQuadCurve(
            to: CGPoint(x: rect.maxX - radius, y: rect.maxY),
            control: CGPoint(x: rect.maxX, y: rect.maxY)
        )
        path.addLine(to: CGPoint(x: rect.minX, y: rect.maxY))
        path.closeSubpath()
        return path
    }
}

struct NotchedPanel: Shape {
    var notchX: CGFloat = 49
    var notchRadius: CGFloat = 37

    func path(in rect: CGRect) -> Path {
        var path = Path(roundedRect: rect, cornerRadius: 24, style: .continuous)
        path.addEllipse(
            in: CGRect(
                x: notchX - notchRadius,
                y: -notchRadius,
                width: notchRadius * 2,
                height: notchRadius * 2
            )
        )
        return path
    }
}

// MARK: - Small helpers

extension TimeInterval {
    var clock: String {
        guard isFinite, self >= 0 else { return "--:--" }
        let total = Int(self.rounded(.down))
        return String(format: "%d:%02d", total / 60, total % 60)
    }

    var preciseClock: String {
        guard isFinite, self >= 0 else { return "--:--" }
        let minutes = Int(self) / 60
        let seconds = self - Double(minutes * 60)
        return String(format: "%d:%06.3f", minutes, seconds)
    }

    var longClock: String {
        guard isFinite, self >= 0 else { return "0:00:00" }
        let total = Int(self.rounded())
        return String(format: "%d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}

func byteString(_ bytes: Int64) -> String {
    let formatter = ByteCountFormatter()
    formatter.allowedUnits = [.useKB, .useMB, .useGB]
    formatter.countStyle = .file
    return formatter.string(fromByteCount: bytes)
}
