import SwiftUI

enum CompanionStyle {
    static let forest = Color(red: 0.12, green: 0.34, blue: 0.29)
    static let paper = Color(red: 0.973, green: 0.97, blue: 0.949)
    static let ink = Color(red: 0.105, green: 0.18, blue: 0.161)
    static let muted = Color(red: 0.32, green: 0.39, blue: 0.36)
    static let gold = Color(red: 1, green: 0.83, blue: 0.53)
    static let lavender = Color(red: 0.47, green: 0.42, blue: 0.69)
    static let inset: CGFloat = 20
    static let radius: CGFloat = 18
    static let chinese = Locale(identifier: "zh_CN")

    static func date(_ date: Date) -> String {
        date.formatted(.dateTime.month().day().weekday(.wide).locale(chinese))
    }

    static func time(_ date: Date) -> String {
        date.formatted(.dateTime.hour(.twoDigits(amPM: .omitted)).minute(.twoDigits).locale(chinese))
    }
}

extension DayTrace.Lane {
    var tint: Color {
        switch self {
        case .desktop: return CompanionStyle.forest
        case .voice: return Color(red: 0.76, green: 0.32, blue: 0.20)
        case .note: return Color(red: 0.21, green: 0.38, blue: 0.61)
        case .feeling: return Color(red: 0.62, green: 0.38, blue: 0.07)
        }
    }

    var symbol: String {
        switch self {
        case .desktop: return "laptopcomputer"
        case .voice: return "waveform"
        case .note: return "square.and.pencil"
        case .feeling: return "leaf.fill"
        }
    }
}

// Drawn entirely in SwiftUI, scaled to the header's available space.
struct DuskLandscape: View {
    var body: some View {
        Canvas { context, size in
            let w = size.width, h = size.height
            let sun = CGPoint(x: w * 0.815, y: h * 0.32)
            let radius = min(h * 0.144, w * 0.065)
            for (factor, opacity) in [(2.6, 0.045), (1.8, 0.09), (1.0, 1.0)] {
                let r = radius * factor
                context.fill(Path(ellipseIn: CGRect(x: sun.x - r, y: sun.y - r, width: 2*r, height: 2*r)),
                             with: .color(CompanionStyle.gold.opacity(opacity)))
            }
            func ridge(_ y: CGFloat, _ first: CGFloat, _ peak: CGFloat, _ edge: CGFloat, _ color: Color) {
                var shape = Path()
                shape.move(to: CGPoint(x: 0, y: h * y))
                shape.addCurve(to: CGPoint(x: w * 0.68, y: h * first),
                               control1: CGPoint(x: w * 0.30, y: h * (y - 0.04)),
                               control2: CGPoint(x: w * 0.46, y: h * (first + 0.14)))
                shape.addCurve(to: CGPoint(x: w * 0.88, y: h * peak),
                               control1: CGPoint(x: w * 0.76, y: h * (first - 0.05)),
                               control2: CGPoint(x: w * 0.79, y: h * (peak - 0.04)))
                shape.addQuadCurve(to: CGPoint(x: w, y: h * edge), control: CGPoint(x: w * 0.96, y: h * (peak + 0.03)))
                shape.addLine(to: CGPoint(x: w, y: h))
                shape.addLine(to: CGPoint(x: 0, y: h))
                shape.closeSubpath()
                context.fill(shape, with: .color(color))
            }
            ridge(0.87, 0.55, 0.46, 0.38, Color(red: 0.45, green: 0.65, blue: 0.55))
            ridge(0.98, 0.62, 0.66, 0.50, Color(red: 0.24, green: 0.49, blue: 0.42))
            ridge(0.95, 0.94, 0.75, 0.63, Color(red: 0.10, green: 0.35, blue: 0.31))
            ridge(1.10, 1.08, 0.95, 0.81, Color(red: 0.05, green: 0.24, blue: 0.22))
        }
        .background(LinearGradient(colors: [Color(red: 0.09, green: 0.28, blue: 0.25),
                                           Color(red: 0.32, green: 0.54, blue: 0.46)],
                                   startPoint: .leading, endPoint: .trailing))
        .overlay(LinearGradient(stops: [.init(color: CompanionStyle.forest, location: 0),
                                        .init(color: CompanionStyle.forest.opacity(0.90), location: 0.41),
                                        .init(color: .clear, location: 0.81)],
                                startPoint: .leading, endPoint: .trailing))
        .accessibilityHidden(true)
    }
}
