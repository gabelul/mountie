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
    /// Semantic usage colors (neutral → warning → critical)
    static let usageNormal = dyn(0xA89B8E, 0x9A8C7E)
    static let usageWarn = dyn(0xE0A34A, 0xD49840)
    static let usageCrit = dyn(0xD96B5F, 0xC85D50)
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

/// Status badge with icon + text (accessible, not color-dependent).
struct StatusBadge: View {
    enum State { case mounted, ejected, offline, busy }
    let state: State
    var compact = false

    private var config: (icon: String, text: String, color: Color, bgOpacity: Double) {
        switch state {
        case .mounted: return ("checkmark.circle.fill", "Mounted", Theme.sage, 0.14)
        case .ejected: return ("externaldrive", "Ejected", Theme.muted, 0.14)
        case .offline: return ("exclamationmark.triangle.fill", "Offline", Theme.muted, 0.12)
        case .busy: return ("hourglass", "Busy", Theme.terracotta, 0.14)
        }
    }

    var body: some View {
        HStack(spacing: compact ? 3 : 4) {
            Image(systemName: config.icon)
                .font(.system(size: compact ? 9 : 10.5, weight: .medium))
            if !compact {
                Text(config.text)
                    .font(.system(size: 10.5, weight: .medium, design: .rounded))
            }
        }
        .padding(.horizontal, compact ? 6 : 7)
        .padding(.vertical, compact ? 1.5 : 2)
        .background(Capsule().fill(config.color.opacity(config.bgOpacity)))
        .foregroundStyle(config.color)
    }
}

/// Dimensional drive badge with gradient body + LED status indicator.
struct DriveBadge: View {
    enum State { case mounted, ejected, offline }
    let state: State
    var size: CGFloat = 42

    private var bodyGradient: LinearGradient {
        switch state {
        case .mounted:
            return LinearGradient(colors: [Color(nsColor: NSColor(hex: 0x7FB583)), Color(nsColor: NSColor(hex: 0x5B8A5E))], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .ejected:
            return LinearGradient(colors: [Color(nsColor: NSColor(hex: 0xFFFAF0)), Color(nsColor: NSColor(hex: 0xE8DCC8))], startPoint: .topLeading, endPoint: .bottomTrailing)
        case .offline:
            return LinearGradient(colors: [Color(nsColor: NSColor(hex: 0xA69584)), Color(nsColor: NSColor(hex: 0x8C7B6B))], startPoint: .topLeading, endPoint: .bottomTrailing)
        }
    }

    private var iconName: String {
        switch state {
        case .mounted: return "externaldrive.fill.badge.checkmark"
        case .ejected: return "externaldrive"
        case .offline: return "externaldrive.badge.exclamationmark"
        }
    }

    private var iconColor: Color {
        switch state {
        case .mounted: return Theme.sage
        case .ejected: return Theme.muted
        case .offline: return Theme.muted
        }
    }

    private var ledColor: Color {
        switch state {
        case .mounted: return Color(nsColor: NSColor(hex: 0x27AE60))
        case .ejected: return Color(nsColor: NSColor(hex: 0xBDC3C7))
        case .offline: return Color(nsColor: NSColor(hex: 0xE74C3C)).opacity(0.6)
        }
    }

    var body: some View {
        ZStack {
            // Drive body with subtle 3D gradient
            RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                .fill(bodyGradient)
                .overlay(
                    RoundedRectangle(cornerRadius: size * 0.28, style: .continuous)
                        .stroke(Theme.line.opacity(0.3), lineWidth: 0.5)
                )
                .shadow(color: Color.black.opacity(0.08), radius: 2, y: 1)

            // Drive icon
            Image(systemName: iconName)
                .font(.system(size: size * 0.42, weight: .medium))
                .foregroundStyle(iconColor)

            // LED indicator (bottom-right)
            Circle()
                .fill(ledColor)
                .frame(width: size * 0.16, height: size * 0.16)
                .overlay(Circle().stroke(Color.white.opacity(0.3), lineWidth: 0.5))
                .shadow(color: ledColor.opacity(0.5), radius: size * 0.08)
                .offset(x: size * 0.28, y: size * 0.28)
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

/// Used-of-ceiling bar. Semantic colors: neutral → amber (≥80%) → coral (≥95%).
struct UsageBar: View {
    let used: Double
    let limit: Double?

    private var fillColor: Color {
        let frac = limit.map { min(1, used / max($0, 0.001)) } ?? 0
        if frac >= 0.95 { return Theme.usageCrit }
        if frac >= 0.80 { return Theme.usageWarn }
        return Theme.usageNormal
    }

    var body: some View {
        let frac = limit.map { min(1, used / max($0, 0.001)) } ?? 0
        GeometryReader { g in
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.track)
                Capsule()
                    .fill(fillColor)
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

/// Filter chip for sidebar sections.
struct FilterChip: View {
    let title: String
    let count: Int
    let icon: String
    let isSelected: Bool
    var isDisabled: Bool = false
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            HStack(spacing: 6) {
                Image(systemName: icon)
                    .font(.system(size: 12, weight: .medium))
                Text(title)
                    .font(.system(size: 12, weight: .medium, design: .rounded))
                Text("\(count)")
                    .font(.system(size: 11, weight: .semibold, design: .rounded))
                    .padding(.horizontal, 6)
                    .padding(.vertical, 1)
                    .background(Capsule().fill(isSelected ? Color.white.opacity(0.2) : Theme.track))
                    .foregroundStyle(isSelected ? Color.white : Theme.muted)
            }
            .padding(.horizontal, 10)
            .padding(.vertical, 6)
            .background(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(
                        isDisabled ? Theme.card.opacity(0.5) :
                        isSelected ? Theme.terracotta : Theme.card
                    )
            )
            .overlay(
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .stroke(isSelected ? Color.clear : Theme.line, lineWidth: 1)
            )
            .foregroundStyle(
                isDisabled ? Theme.muted.opacity(0.5) :
                isSelected ? Color.white : Theme.ink
            )
        }
        .buttonStyle(.plain)
        .disabled(isDisabled)
    }
}

/// Section header in sidebar.
struct SidebarSectionHeader: View {
    let title: String
    var body: some View {
        Text(title.uppercased())
            .font(.system(size: 10, weight: .semibold, design: .rounded))
            .foregroundStyle(Theme.muted)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 12)
            .padding(.vertical, 4)
    }
}
