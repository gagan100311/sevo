import AppKit

/// Colours for the Quick Panel. Taken from LTM.com's public site (black-led
/// surfaces with a coral accent); colours only, no LTM logo or wordmark.
enum QuickPanelTheme {
    /// Pill and list surfaces, laid over the glass.
    static let ink = NSColor(srgbRed: 0, green: 0, blue: 0, alpha: 1)               // #000000
    static let graphite = NSColor(srgbRed: 0x1A / 255, green: 0x1A / 255, blue: 0x1A / 255, alpha: 1) // #1A1A1A
    /// Accent: icons, caret, selected row.
    static let coral = NSColor(srgbRed: 0xEC / 255, green: 0x69 / 255, blue: 0x57 / 255, alpha: 1)    // #EC6957
    /// Glow and gradient partners for the accent.
    static let hotCoral = NSColor(srgbRed: 0xFF / 255, green: 0x5E / 255, blue: 0x4F / 255, alpha: 1) // #FF5E4F
    static let red = NSColor(srgbRed: 0xDC / 255, green: 0x35 / 255, blue: 0x35 / 255, alpha: 1)      // #DC3535
    /// Secondary text: shortcuts and hints.
    static let grey = NSColor(srgbRed: 0xA3 / 255, green: 0xA3 / 255, blue: 0xA3 / 255, alpha: 1)     // #A3A3A3

    static let text = NSColor.white
    static let placeholder = NSColor.white.withAlphaComponent(0.5)

    static let pillTint = ink.withAlphaComponent(0.72)
    static let listTint = graphite.withAlphaComponent(0.66)

    static let pillHeight: CGFloat = 64
    static let rowHeight: CGFloat = 48
    static let listCornerRadius: CGFloat = 24
}
