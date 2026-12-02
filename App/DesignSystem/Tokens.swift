import SwiftUI
import UIKit

extension Color {
    init(hex: UInt32, alpha: Double = 1) {
        self.init(
            .sRGB,
            red: Double((hex >> 16) & 0xFF) / 255,
            green: Double((hex >> 8) & 0xFF) / 255,
            blue: Double(hex & 0xFF) / 255,
            opacity: alpha
        )
    }
}

private extension UIColor {
    convenience init(hex: UInt32, alpha: CGFloat = 1) {
        self.init(
            red: CGFloat((hex >> 16) & 0xFF) / 255,
            green: CGFloat((hex >> 8) & 0xFF) / 255,
            blue: CGFloat(hex & 0xFF) / 255,
            alpha: alpha
        )
    }
}

private func adaptiveColor(light: UInt32, dark: UInt32) -> Color {
    Color(uiColor: UIColor { traits in
        UIColor(hex: traits.userInterfaceStyle == .dark ? dark : light)
    })
}

/// 与 design/视觉设计-v1.html 的色板一一对应，改这里就等于改全站。
/// 颜色跟随系统深浅色；阅读器仍由自己的纸色主题覆盖。
enum Palette {
    static let bg = adaptiveColor(light: 0xF4F6F8, dark: 0x0E1116)
    static let surface = adaptiveColor(light: 0xFFFFFF, dark: 0x161B22)
    static let surfaceAlt = adaptiveColor(light: 0xFAFBFC, dark: 0x1B212A)
    static let line = adaptiveColor(light: 0xE7EAEF, dark: 0x2A313B)
    static let lineStrong = adaptiveColor(light: 0xDDE3EA, dark: 0x343D49)

    static let ink = adaptiveColor(light: 0x141A22, dark: 0xE6EDF3)
    static let ink2 = adaptiveColor(light: 0x5A6575, dark: 0xA9B4C2)
    static let ink3 = adaptiveColor(light: 0x8B96A6, dark: 0x7D8896)

    static let accent = adaptiveColor(light: 0x4F7291, dark: 0x7FA8C9)
    static let accentDeep = adaptiveColor(light: 0x3C5C79, dark: 0x9CC0DE)
    static let accentSoft = adaptiveColor(light: 0xEAF1F7, dark: 0x1E2C3A)

    static let readingDay = Color(hex: 0xF8F9FA)
    static let readingInk = Color(hex: 0x2C323A)
    static let readingNight = Color(hex: 0x0E1116)
    static let readingNightInk = Color(hex: 0xC9D2DC)
    static let comicCanvas = adaptiveColor(light: 0xF1F3F6, dark: 0x0B0D11)
    static let coverStart = adaptiveColor(light: 0xD9E3EC, dark: 0x2A3440)
    static let coverEnd = adaptiveColor(light: 0xC3D2E0, dark: 0x1A222C)
    static let chartCache = adaptiveColor(light: 0x7FA3B8, dark: 0x4C6B7E)
    static let chartCovers = adaptiveColor(light: 0xB9CBD9, dark: 0x35495A)
    static let chartBackups = adaptiveColor(light: 0xD8E2EB, dark: 0x253440)

    static let danger = adaptiveColor(light: 0xB4544A, dark: 0xD9776C)
}

enum Radius {
    static let control: CGFloat = 10
    static let button: CGFloat = 14
    static let card: CGFloat = 20
    static let sheet: CGFloat = 26
}

enum Spacing {
    static let xs: CGFloat = 4
    static let s: CGFloat = 8
    static let m: CGFloat = 12
    static let l: CGFloat = 16
    static let xl: CGFloat = 22
    static let xxl: CGFloat = 32
}

enum Typo {
    static let display = Font.system(.largeTitle, design: .default).weight(.bold)
    static let title = Font.system(.title, design: .default).weight(.bold)
    static let pageTitle = Font.system(.title3, design: .default).weight(.semibold)
    static let headline = Font.system(.subheadline, design: .default).weight(.semibold)
    static let body = Font.system(.subheadline, design: .default)
    static let caption = Font.system(.caption, design: .default)
    static let micro = Font.system(.caption2, design: .default)
    static let reading = Font.system(.body, design: .default)
}

/// 把旧的固定字号统一接到 Dynamic Type：字号仍按设计稿起步，
/// 但会跟随系统“文字大小”缩放。新代码优先用 Typo 的语义字号。
private struct ScaledAppFont: ViewModifier {
    @ScaledMetric private var size: CGFloat
    private let weight: Font.Weight
    private let design: Font.Design

    init(size: CGFloat, weight: Font.Weight, design: Font.Design) {
        _size = ScaledMetric(wrappedValue: size)
        self.weight = weight
        self.design = design
    }

    func body(content: Content) -> some View {
        content.font(.system(size: size, weight: weight, design: design))
    }
}

extension View {
    func appFont(size: CGFloat,
                 weight: Font.Weight = .regular,
                 design: Font.Design = .default) -> some View {
        modifier(ScaledAppFont(size: size, weight: weight, design: design))
    }
}

enum Shadow {
    /// 静止卡片：只压 1px，看不出方向。
    static let card = Color(hex: 0x101828, alpha: 0.04)
    static let cardRadius: CGFloat = 2
    static let cardY: CGFloat = 1
}
