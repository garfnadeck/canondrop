import SwiftUI

enum AppTheme: String, CaseIterable, Identifiable {
    case lSeriesOled = "l_series_oled"
    case graphiteEditorial = "graphite_editorial"
    case liquidGlassPro = "liquid_glass_pro"
    case daylightField = "daylight_field"

    var id: String { rawValue }

    var title: String {
        switch self {
        case .lSeriesOled: return "Canon L-Series OLED"
        case .graphiteEditorial: return "Graphite Editorial"
        case .liquidGlassPro: return "Liquid Glass Pro"
        case .daylightField: return "Daylight Field (Sol)"
        }
    }

    var shortName: String {
        switch self {
        case .lSeriesOled: return "L-Series OLED"
        case .graphiteEditorial: return "Grafite"
        case .liquidGlassPro: return "Liquid Glass"
        case .daylightField: return "Daylight Sol"
        }
    }

    var badge: String {
        switch self {
        case .lSeriesOled: return "Cinema Pro"
        case .graphiteEditorial: return "Minimalista"
        case .liquidGlassPro: return "Translúcido"
        case .daylightField: return "Claro / Sol"
        }
    }

    var subtitle: String {
        switch self {
        case .lSeriesOled: return "Preto OLED puro com anel vermelho Canon L."
        case .graphiteEditorial: return "Grafite acetinado estilo Lightroom com acento âmbar."
        case .liquidGlassPro: return "Azul-noite translúcido com acento safira moderno."
        case .daylightField: return "Tema claro de alto contraste para usar sob sol forte."
        }
    }

    var colorScheme: ColorScheme {
        self == .daylightField ? .light : .dark
    }

    var background: Color {
        switch self {
        case .lSeriesOled: return Color(red: 0.03, green: 0.03, blue: 0.04)
        case .graphiteEditorial: return Color(red: 0.07, green: 0.075, blue: 0.09)
        case .liquidGlassPro: return Color(red: 0.04, green: 0.06, blue: 0.12)
        case .daylightField: return Color(red: 0.95, green: 0.955, blue: 0.97)
        }
    }

    var surface: Color {
        switch self {
        case .lSeriesOled: return Color(red: 0.08, green: 0.08, blue: 0.10)
        case .graphiteEditorial: return Color(red: 0.11, green: 0.12, blue: 0.145)
        case .liquidGlassPro: return Color(red: 0.09, green: 0.12, blue: 0.21)
        case .daylightField: return Color.white
        }
    }

    var surfaceAlt: Color {
        switch self {
        case .lSeriesOled: return Color(red: 0.12, green: 0.12, blue: 0.15)
        case .graphiteEditorial: return Color(red: 0.15, green: 0.165, blue: 0.20)
        case .liquidGlassPro: return Color(red: 0.13, green: 0.18, blue: 0.29)
        case .daylightField: return Color(red: 0.91, green: 0.925, blue: 0.95)
        }
    }

    var border: Color {
        switch self {
        case .lSeriesOled: return Color.white.opacity(0.11)
        case .graphiteEditorial: return Color.white.opacity(0.13)
        case .liquidGlassPro: return Color(red: 0.22, green: 0.74, blue: 0.97).opacity(0.28)
        case .daylightField: return Color.black.opacity(0.09)
        }
    }

    var accent: Color {
        switch self {
        case .lSeriesOled: return Color(red: 0.90, green: 0.10, blue: 0.18)
        case .graphiteEditorial: return Color(red: 0.96, green: 0.62, blue: 0.04)
        case .liquidGlassPro: return Color(red: 0.22, green: 0.74, blue: 0.97)
        case .daylightField: return Color(red: 0.85, green: 0.10, blue: 0.17)
        }
    }

    var primaryText: Color {
        self == .daylightField ? Color(red: 0.06, green: 0.09, blue: 0.16) : .white
    }

    var secondaryText: Color {
        self == .daylightField ? Color(red: 0.39, green: 0.45, blue: 0.55) : Color(red: 0.62, green: 0.63, blue: 0.69)
    }

    var swatches: [Color] {
        [background, surface, accent, Color(red: 0.13, green: 0.77, blue: 0.37)]
    }
}
