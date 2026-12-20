#if os(iOS)
import DeviaToCore
import SwiftUI
import UIKit

/// DeviaTo native Apple HIG theme:
/// - Brand Yellow/Amber for primary CTAs and identity.
/// - Green exclusively for positive/live/regular states.
/// - Amber exclusively for tight transfers/delays.
/// - Red exclusively for deviations, skipped stops, and errors.
enum DeviaToTheme {
    static let brandAccent = Color(UIColor { traits in
        traits.userInterfaceStyle == .dark
            ? UIColor(red: 1.0, green: 214.0 / 255.0, blue: 10.0 / 255.0, alpha: 1.0) // #FFD60A
            : UIColor(red: 245.0 / 255.0, green: 180.0 / 255.0, blue: 0.0, alpha: 1.0) // #F5B400
    })

    static let brandInk = Color(red: 1.0 / 255.0, green: 1.0 / 255.0, blue: 1.0 / 255.0) // #010101
    static let statusLiveGreen = Color(red: 52.0 / 255.0, green: 199.0 / 255.0, blue: 89.0 / 255.0) // #34C759
    static let statusTightAmber = Color(red: 1.0, green: 149.0 / 255.0, blue: 0.0, alpha: 1.0) // #FF9500
    static let statusAlertRed = Color(red: 1.0, green: 59.0 / 255.0, blue: 48.0 / 255.0, alpha: 1.0) // #FF3B30
    static let routeOutboundBlue = Color(red: 10.0 / 255.0, green: 132.0 / 255.0, blue: 1.0, alpha: 1.0) // #0A84FF
    static let routeInboundGreen = Color(red: 48.0 / 255.0, green: 209.0 / 255.0, blue: 88.0 / 255.0) // #30D158
    static let metroRed = Color(red: 211.0 / 255.0, green: 47.0 / 255.0, blue: 47.0 / 255.0)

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

private extension DeviaToTheme {
    static func brandYellowFallback(_ fg: Color) -> Color {
        fg == .white ? Color(red: 1.0, green: 214.0 / 255.0, blue: 10.0 / 255.0) : Color(red: 1.0, green: 59.0 / 255.0, blue: 48.0 / 255.0)
    }
}

/// Compact semantic pill indicating service state (Regolare / Deviata / Live).
struct StatusPillView: View {
    let label: String
    let color: Color
    var icon: String? = nil

    var body: some View {
        HStack(spacing: 4) {
            if let icon {
                Image(systemName: icon)
                    .font(.system(size: 10, weight: .bold))
            } else {
                Circle()
                    .fill(color)
                    .frame(width: 6, height: 6)
            }
            Text(label)
                .font(.caption2.weight(.semibold))
        }
        .foregroundStyle(color)
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(color.opacity(0.14), in: Capsule())
    }
}
#endif
