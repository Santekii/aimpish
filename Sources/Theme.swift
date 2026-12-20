import SwiftUI
import UIKit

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

@available(iOS 26.0, *)
func nativeGlass(tint: Color? = nil, interactive: Bool = false, clear: Bool = false) -> Glass {
    var glass: Glass = clear ? .clear : .regular
    if let tint { glass = glass.tint(tint) }
    if interactive { glass = glass.interactive() }
    return glass
}

extension View {
    /// Native Liquid Glass on iOS 26+, hand-made material fallback on older systems.
    @ViewBuilder
    func glass(_ radius: CGFloat = 14, tint: Color? = nil, interactive: Bool = false) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(
                nativeGlass(tint: tint, interactive: interactive),
                in: RoundedRectangle(cornerRadius: radius, style: .continuous)
            )
        } else {
            self.background(GlassBackground(radius: radius, tint: tint))
        }
    }

    @ViewBuilder
    func glassCircle(interactive: Bool = true) -> some View {
        if #available(iOS 26.0, *) {
            self.glassEffect(
                nativeGlass(interactive: interactive),
                in: Circle()
            )
        } else {
            self.background(GlassBackground(radius: 999))
        }
    }
}

/// Groups nearby Liquid Glass shapes so the system can sample and morph them together.
struct GlassGroup<Content: View>: View {
    var spacing: CGFloat = 12
    @ViewBuilder var content: () -> Content

    var body: some View {
        if #available(iOS 26.0, *) {
            GlassEffectContainer(spacing: spacing) {
                content()
            }
        } else {
            content()
        }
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
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Cover art

private func stableHash(_ value: String) -> UInt32 {
    var hash: UInt32 = 5381
    for byte in value.utf8 {
        hash = (hash &* 33) &+ UInt32(byte)
    }
    return hash
}

struct CoverArt: View {
    var data: Data?
    var seed: String
    var radius: CGFloat = 0

    var body: some View {
        Group {
            if let data, let image = UIImage(data: data) {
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
                Group {
                    if let data, let image = UIImage(data: data) {
                        Image(uiImage: image)
                            .resizable()
                            .scaledToFill()
                    } else {
                        FallbackCover(seed: seed)
                    }
                }
                .frame(width: geo.size.width * 1.35, height: geo.size.height * 1.35)
                .blur(radius: 40)
                .saturation(1.3)
                .opacity(0.95)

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
