import Foundation

/// The four colour steps for a whole percent left: 50 and up, 25–49, 10–24, under 10.
public enum UsageLevel: Equatable, Sendable, CaseIterable {
    case green, yellow, orange, red

    public init(left: Int) {
        switch left {
        case 50...: self = .green
        case 25..<50: self = .yellow
        case 10..<25: self = .orange
        default: self = .red
        }
    }
}

public enum Appearance: Sendable {
    case dark, light
}

public struct RGB: Equatable, Sendable, CustomStringConvertible {
    public var red: UInt8
    public var green: UInt8
    public var blue: UInt8

    public init(hex: String) {
        let value = UInt32(hex, radix: 16) ?? 0
        red = UInt8((value >> 16) & 0xFF)
        green = UInt8((value >> 8) & 0xFF)
        blue = UInt8(value & 0xFF)
    }

    public var description: String { String(format: "%02X%02X%02X", red, green, blue) }

    /// WCAG 2 relative luminance.
    public var luminance: Double {
        func linear(_ channel: UInt8) -> Double {
            let value = Double(channel) / 255
            return value <= 0.03928 ? value / 12.92 : pow((value + 0.055) / 1.055, 2.4)
        }
        return 0.2126 * linear(red) + 0.7152 * linear(green) + 0.0722 * linear(blue)
    }

    /// WCAG 2 contrast ratio, 1 to 21.
    public func contrast(with other: RGB) -> Double {
        let (lighter, darker) = luminance >= other.luminance ? (luminance, other.luminance) : (other.luminance, luminance)
        return (lighter + 0.05) / (darker + 0.05)
    }
}

/// Every colour the menu bar and panel draw with (spec 4.7, 4.8). Light text is
/// darkened so it reads at 4.5:1 on the light menu bar (E8E8E8) and panel (F4F4F4).
public enum Palette {
    public static func text(_ level: UsageLevel, _ appearance: Appearance) -> RGB {
        switch (appearance, level) {
        case (.dark, .green): RGB(hex: "7BD99A")
        case (.dark, .yellow): RGB(hex: "F0D66B")
        case (.dark, .orange): RGB(hex: "F5A97A")
        case (.dark, .red): RGB(hex: "F08585")
        case (.light, .green): RGB(hex: "217644")
        case (.light, .yellow): RGB(hex: "866100")
        case (.light, .orange): RGB(hex: "A74D19")
        case (.light, .red): RGB(hex: "BA3942")
        }
    }

    /// Light bars stay brighter than light text (1.7–2.9:1 on the panel): the
    /// percent beside each bar carries the value.
    public static func bar(_ level: UsageLevel, _ appearance: Appearance) -> RGB {
        switch (appearance, level) {
        case (.dark, _): text(level, .dark)
        case (.light, .green): RGB(hex: "5CC47F")
        case (.light, .yellow): RGB(hex: "E0BE3A")
        case (.light, .orange): RGB(hex: "EE9157")
        case (.light, .red): RGB(hex: "E86A6A")
        }
    }

    /// The grey of a Stale Reading or an expired login. It comes with "~" or a
    /// warning line that gives the value's age, except an expired login's
    /// menu-bar text, which is grey alone because its panel names the expiry.
    public static func staleText(_ appearance: Appearance) -> RGB {
        appearance == .dark ? RGB(hex: "9A9A9A") : RGB(hex: "666666")
    }

    public static func chart(_ appearance: Appearance) -> RGB {
        appearance == .dark ? RGB(hex: "9DB8F0") : RGB(hex: "5B7FD1")
    }

    /// The number inside a Reset Credit row's circle, which is filled with
    /// `text(level, appearance)`: black reads on every dark step, white on
    /// every light one (4.5:1 and up, reset-highlight spec 7).
    public static func circleNumber(_ appearance: Appearance) -> RGB {
        appearance == .dark ? RGB(hex: "000000") : RGB(hex: "FFFFFF")
    }

    /// The primary opacity of a Reset Credit chip's capsule when its text
    /// has a step colour, open or not. The default-coloured chip keeps 10%
    /// (20% open): at those, red text falls under 4.5:1 (reset-highlight spec 7).
    public static let stagedChipFill = 0.05
    /// Points of the step-coloured border an open coloured chip wears in
    /// place of a darker capsule.
    public static let stagedChipOpenBorder = 1.0

    /// The warning triangle beside a login or connection problem.
    public static func warning(_ appearance: Appearance) -> RGB {
        text(.orange, appearance)
    }
}
