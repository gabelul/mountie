// Mountie — look & feel (warm paper, terracotta, sage — matches the app icon)

import SwiftUI

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255,
                  green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

enum Theme {
    /// Adaptive colour: first hex in light mode, second in dark mode.
    static func dyn(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil, dynamicProvider: { a in
            let isDark = a.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua
            return NSColor(hex: isDark ? dark : light)
        }))
    }
    static let paper = dyn(0xF6EEE0, 0x221C18)
    static let card = dyn(0xFFFAF0, 0x2E2722)
    static let ink = dyn(0x3A2E26, 0xF2E8D9)
    static let muted = dyn(0x8C7B6B, 0xA69584)
    static let line = dyn(0xE8DCC8, 0x403730)
    static let terracotta = dyn(0xC8603A, 0xE27C52)
    static let sage = dyn(0x5B8A5E, 0x7FB583)
    static let track = dyn(0xEADFCC, 0x3A312B)
}

/// Small brand mark for headers: the full icon scene turns to mush at 26 px.
struct BrandMark: View {
    var size: CGFloat = 26

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(LinearGradient(colors: [Color(nsColor: NSColor(hex: 0xE27C52)), Theme.terracotta],
                                     startPoint: .top, endPoint: .bottom))
            Image(systemName: "externaldrive.fill")
                .font(.system(size: size * 0.48, weight: .semibold))
                .foregroundStyle(.white)
        }
        .frame(width: size, height: size)
        .shadow(color: Theme.terracotta.opacity(0.3), radius: 3, y: 1)
    }
}

/// Rounded-square drive badge; sage when mounted, soft paper when ejected.
struct DriveBadge: View {
    let mounted: Bool
    var size: CGFloat = 42

    var body: some View {
        ZStack {
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(mounted ? Theme.sage.opacity(0.18) : Theme.track)
            Image(systemName: mounted ? "externaldrive.fill.badge.checkmark" : "externaldrive")
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(mounted ? Theme.sage : Theme.muted)
        }
        .frame(width: size, height: size)
    }
}

struct StatusPill: View {
    let mounted: Bool

    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(mounted ? Theme.sage : Theme.muted.opacity(0.6)).frame(width: 6, height: 6)
            Text(mounted ? "mounted" : "ejected")
        }
        .font(.system(size: 10.5, weight: .medium, design: .rounded))
        .padding(.horizontal, 7)
        .padding(.vertical, 2)
        .background(Capsule().fill((mounted ? Theme.sage : Theme.muted).opacity(0.14)))
        .foregroundStyle(mounted ? Theme.sage : Theme.muted)
    }
}

/// Used-of-ceiling bar. Turns warm red above 90% so a full volume is obvious.
struct UsageBar: View {
    let used: Double
    let limit: Double?

    var body: some View {
        let frac = limit.map { min(1, used / max($0, 0.001)) } ?? 0
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule()
                    .fill(frac > 0.9 ? Color(nsColor: NSColor(hex: 0xC0392B)) : Theme.terracotta)
                    .frame(width: max(4, g.size.width * frac))
            }
        }
        .frame(height: 6)
    }
}

/// Filled terracotta for the main action, soft outline for the opposite one.
struct PillButtonStyle: ButtonStyle {
    var filled: Bool
    var compact = false
    var width: CGFloat? = nil

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: compact ? 12 : 13, weight: .semibold, design: .rounded))
            .padding(.horizontal, width == nil ? (compact ? 12 : 16) : 0)
            .padding(.vertical, compact ? 5 : 7)
            .frame(width: width)
            .foregroundStyle(filled ? Color.white : Theme.ink)
            .background(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .fill(filled ? Theme.terracotta : Theme.card)
            )
            .overlay(
                RoundedRectangle(cornerRadius: 9, style: .continuous)
                    .stroke(filled ? Color.clear : Theme.line, lineWidth: 1)
            )
            .opacity(configuration.isPressed ? 0.75 : 1)
    }
}

/// Small square icon button for secondary actions.
struct IconButtonStyle: ButtonStyle {
    var active = false

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 13, weight: .medium))
            .foregroundStyle(active ? Theme.terracotta : Theme.muted)
            .frame(width: 30, height: 30)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(active ? Theme.terracotta.opacity(0.14) : Color.clear)
            )
            .opacity(configuration.isPressed ? 0.6 : 1)
            .contentShape(Rectangle())
    }
}
