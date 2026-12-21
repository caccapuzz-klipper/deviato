#if os(iOS)
import DeviaToCore
import SwiftUI
import UIKit

/// DeviaTo native Apple HIG + iOS 26/27 Liquid Glass theme.
enum DeviaToTheme {
    static let brandAccent = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 214.0 / 255.0, blue: 10.0 / 255.0, alpha: 1.0) // #FFD60A
            : UIColor(red: 245.0 / 255.0, green: 180.0 / 255.0, blue: 0.0, alpha: 1.0) // #F5B400
    })

    static let brandInk = Color(red: 1.0 / 255.0, green: 1.0 / 255.0, blue: 1.0 / 255.0) // #010101
    static let statusLiveGreen = Color(red: 52.0 / 255.0, green: 199.0 / 255.0, blue: 89.0 / 255.0) // #34C759
    static let statusTightAmber = Color(red: 1.0, green: 149.0 / 255.0, blue: 0.0) // #FF9500
    static let statusAlertRed = Color(red: 1.0, green: 59.0 / 255.0, blue: 48.0 / 255.0) // #FF3B30
    static let routeOutboundBlue = Color(red: 10.0 / 255.0, green: 132.0 / 255.0, blue: 1.0) // #0A84FF
    static let routeInboundGreen = Color(red: 48.0 / 255.0, green: 209.0 / 255.0, blue: 88.0 / 255.0) // #30D158
    static let metroRed = Color(red: 211.0 / 255.0, green: 47.0 / 255.0, blue: 47.0 / 255.0)
    static let legEmerald = Color(red: 16.0 / 255.0, green: 185.0 / 255.0, blue: 129.0 / 255.0) // #10B981
    static let legIndigo = Color(red: 99.0 / 255.0, green: 102.0 / 255.0, blue: 241.0 / 255.0) // #6366F1
    static let legOrange = Color(red: 249.0 / 255.0, green: 115.0 / 255.0, blue: 22.0 / 255.0) // #F97316
    static let walkSlate = Color(red: 100.0 / 255.0, green: 116.0 / 255.0, blue: 139.0 / 255.0) // #64748B

    /// Guarantees distinct, high-contrast colors for consecutive legs in an itinerary
    /// (so leg 1, leg 2, and leg 3 are immediately distinguishable on the map and in Live Activity).
    static func tripLegColor(transitIndex: Int, line: TransitLine?, hasDeviation: Bool) -> (color: Color, hex: String) {
        if hasDeviation { return (statusAlertRed, "FF3B30") }
        if line?.isMetro == true { return (metroRed, "D32F2F") }
        switch transitIndex % 3 {
        case 0:
            if line?.isTram == true { return (legEmerald, "10B981") }
            return (routeOutboundBlue, "0A84FF")
        case 1:
            if line?.isTram == true { return (legEmerald, "10B981") }
            return (legIndigo, "6366F1")
        default:
            return (legOrange, "F97316")
        }
    }

    /// Returns a clean GTFS background color + WCAG-contrasting foreground color.
    static func lineColors(hex: String?, isMetro: Bool = false, isTram: Bool = false) -> (background: Color, foreground: Color, needsBorder: Bool) {
        if isMetro {
            return (metroRed, .white, false)
        }
        guard let raw = hex?.trimmingCharacters(in: CharacterSet(charactersIn: "# ")),
              raw.count == 6,
              let value = UInt64(raw, radix: 16) else {
            if isTram {
                return (Color(red: 0.0, green: 0.48, blue: 0.40), .white, false)
            }
            return (Color(red: 0.14, green: 0.35, blue: 0.68), .white, false)
        }

        let r = Double((value >> 16) & 0xFF) / 255.0
        let g = Double((value >> 8) & 0xFF) / 255.0
        let b = Double(value & 0xFF) / 255.0

        let lum = relativeLuminance(r: r, g: g, b: b)
        let contrastWithWhite = (1.0 + 0.05) / (lum + 0.05)
        let useWhiteText = contrastWithWhite >= 4.0
        let needsBorder = lum > 0.72 || lum < 0.04
        return (Color(red: r, green: g, blue: b), useWhiteText ? .white : brandInk, needsBorder)
    }

    private static func relativeLuminance(r: Double, g: Double, b: Double) -> Double {
        func linearize(_ c: Double) -> Double {
            c <= 0.03928 ? (c / 12.92) : pow((c + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linearize(r) + 0.7152 * linearize(g) + 0.0722 * linearize(b)
    }

    static func brandYellowFallback(_ fg: Color) -> Color {
        fg == .white ? Color(red: 1.0, green: 214.0 / 255.0, blue: 10.0 / 255.0) : Color(red: 1.0, green: 59.0 / 255.0, blue: 48.0 / 255.0)
    }
}

// MARK: - iOS 26+ Liquid Glass Modifiers with iOS 17–25 Material Fallback

extension View {
    @ViewBuilder
    func deviatoGlassCapsule(interactive: Bool = false, tint: Color? = nil) -> some View {
        if #available(iOS 26, *) {
            if let tint {
                if interactive {
                    self.glassEffect(.regular.tint(tint).interactive(), in: .capsule)
                } else {
                    self.glassEffect(.regular.tint(tint), in: .capsule)
                }
            } else if interactive {
                self.glassEffect(.regular.interactive(), in: .capsule)
            } else {
                self.glassEffect(.regular, in: .capsule)
            }
        } else {
            self
                .background(.regularMaterial, in: Capsule())
                .shadow(color: .black.opacity(0.14), radius: 8, y: 3)
        }
    }

    @ViewBuilder
    func deviatoGlassCircle(interactive: Bool = true) -> some View {
        if #available(iOS 26, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: .circle)
            } else {
                self.glassEffect(.regular, in: .circle)
            }
        } else {
            self
                .background(.regularMaterial, in: Circle())
                .shadow(color: .black.opacity(0.14), radius: 6, y: 2)
        }
    }

    @ViewBuilder
    func deviatoGlassCard(cornerRadius: CGFloat = 22, interactive: Bool = false) -> some View {
        if #available(iOS 26, *) {
            if interactive {
                self.glassEffect(.regular.interactive(), in: .rect(cornerRadius: cornerRadius))
            } else {
                self.glassEffect(.regular, in: .rect(cornerRadius: cornerRadius))
            }
        } else {
            self
                .background(.regularMaterial, in: RoundedRectangle(cornerRadius: cornerRadius, style: .continuous))
                .shadow(color: .black.opacity(0.18), radius: 14, y: 5)
        }
    }

    @ViewBuilder
    func deviatoSoftScrollEdge() -> some View {
        if #available(iOS 26, *) {
            self.scrollEdgeEffectStyle(.soft, for: .top)
        } else {
            self
        }
    }

    @ViewBuilder
    func deviatoRotateEffect<V: Equatable>(value: V) -> some View {
        if #available(iOS 18, *) {
            self.symbolEffect(.rotate, value: value)
        } else {
            self.symbolEffect(.bounce, value: value)
        }
    }
}

/// In-app DeviaTo dachshund GTT logo loaded from bundled resources.
struct DeviaToLogoView: View {
    var size: CGFloat = 30

    var body: some View {
        Group {
            if let url = Bundle.module.url(forResource: "DeviaToLogo", withExtension: "png"),
               let uiImage = UIImage(contentsOfFile: url.path) {
                Image(uiImage: uiImage)
                    .resizable()
                    .scaledToFill()
            } else {
                ZStack {
                    Color(red: 1.0 / 255.0, green: 45.0 / 255.0, blue: 94.0 / 255.0)
                    Image(systemName: "arrow.triangle.branch")
                        .font(.system(size: size * 0.48, weight: .heavy))
                        .foregroundStyle(DeviaToTheme.brandAccent)
                }
            }
        }
        .frame(width: size, height: size)
        .clipShape(RoundedRectangle(cornerRadius: size * 0.24, style: .continuous))
    }
}

/// Pulsing radar dot using `PhaseAnimator` (respects Reduce Motion).
struct LivePulseDot: View {
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    var color: Color = DeviaToTheme.statusLiveGreen
    var size: CGFloat = 8

    private enum Phase: CaseIterable {
        case rest, pulse
    }

    var body: some View {
        ZStack {
            if !reduceMotion {
                PhaseAnimator(Phase.allCases) { phase in
                    Circle()
                        .fill(color.opacity(phase == .pulse ? 0.0 : 0.45))
                        .frame(width: size * 2.2, height: size * 2.2)
                        .scaleEffect(phase == .pulse ? 1.45 : 0.65)
                } animation: { phase in
                    phase == .pulse ? .easeOut(duration: 1.2) : .easeIn(duration: 0.25)
                }
            }
            Circle()
                .fill(color)
                .frame(width: size, height: size)
        }
        .frame(width: size * 2, height: size * 2)
    }
}

/// High-contrast pill badge for GTT Bus / Tram / Metro lines.
struct LineBadgeView: View {
    let text: String
    var colorHex: String? = nil
    var isMetro: Bool = false
    var isTram: Bool = false
    var hasDeviation: Bool = false
    var compact: Bool = false

    var body: some View {
        let palette = DeviaToTheme.lineColors(hex: colorHex, isMetro: isMetro, isTram: isTram)
        HStack(spacing: compact ? 3 : 4) {
            if isMetro {
                Image(systemName: "tram.fill.tunnel")
                    .font(.system(size: compact ? 9 : 11, weight: .bold))
            } else if isTram {
                Image(systemName: "lightrail.fill")
                    .font(.system(size: compact ? 9 : 10, weight: .bold))
            }
            Text(text)
                .font(.system(size: compact ? 11 : 13, weight: .heavy, design: .rounded))
                .monospacedDigit()
                .lineLimit(1)
            if hasDeviation {
                Image(systemName: "exclamationmark.triangle.fill")
                    .font(.system(size: compact ? 9 : 10, weight: .bold))
                    .foregroundStyle(DeviaToTheme.brandYellowFallback(palette.foreground))
            }
        }
        .foregroundStyle(palette.foreground)
        .padding(.horizontal, compact ? 6 : 8)
        .padding(.vertical, compact ? 3 : 4)
        .background(palette.background, in: RoundedRectangle(cornerRadius: compact ? 6 : 8, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: compact ? 6 : 8, style: .continuous)
                .strokeBorder(palette.needsBorder ? Color.primary.opacity(0.28) : Color.clear, lineWidth: 1)
        )
    }
}

/// Compact semantic pill indicating service state (Regolare / Deviata / Live).
struct StatusPillView: View {
    let label: String
    let color: Color
    var icon: String? = nil
    var pulse: Bool = false

    var body: some View {
        HStack(spacing: 4) {
            if pulse {
                LivePulseDot(color: color, size: 6)
            } else if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            Text(label)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .fixedSize(horizontal: true, vertical: false)
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
    }
}

/// Shimmer skeleton card shown while trips are being calculated.
struct SkeletonRouteCardView: View {
    @State private var shimmer = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                RoundedRectangle(cornerRadius: 6)
                    .fill(Color.secondary.opacity(0.22))
                    .frame(width: 72, height: 22)
                RoundedRectangle(cornerRadius: 10)
                    .fill(Color.secondary.opacity(0.16))
                    .frame(width: 84, height: 18)
                Spacer()
            }
            HStack(spacing: 8) {
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.secondary.opacity(0.22))
                    .frame(width: 44, height: 24)
                RoundedRectangle(cornerRadius: 7)
                    .fill(Color.secondary.opacity(0.18))
                    .frame(width: 44, height: 24)
                Spacer()
            }
            RoundedRectangle(cornerRadius: 5)
                .fill(Color.secondary.opacity(0.16))
                .frame(height: 14)
        }
        .padding(14)
        .background(Color(.secondarySystemGroupedBackground), in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .opacity(shimmer ? 0.55 : 1.0)
        .animation(.easeInOut(duration: 0.75).repeatForever(autoreverses: true), value: shimmer)
        .onAppear { shimmer = true }
    }
}
#endif
