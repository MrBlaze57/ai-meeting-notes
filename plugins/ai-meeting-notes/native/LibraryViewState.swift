import AppKit
import SwiftUI

// Use SwiftUI's property wrapper explicitly. The macOS 27 Command Line Tools
// ship its State macro declaration without the SwiftUIMacros plugin.
typealias LibraryState<Value> = SwiftUI.State<Value>

enum LibraryAppearance: String, CaseIterable {
    case system = "System"
    case light = "Light"
    case dark = "Dark"

    var windowAppearance: NSAppearance? {
        switch self {
        case .system: nil
        case .light: NSAppearance(named: .aqua)
        case .dark: NSAppearance(named: .darkAqua)
        }
    }
}

enum LibraryAccent: String, CaseIterable {
    case system = "System"
    case blue = "Blue"
    case teal = "Teal"
    case indigo = "Indigo"

    var color: Color {
        switch self {
        case .system: .accentColor
        case .blue: adaptive(light: 0x2359C4, dark: 0x8AB4FF)
        case .teal: adaptive(light: 0x006A70, dark: 0x72D9CE)
        case .indigo: adaptive(light: 0x5143A7, dark: 0xBBAEFF)
        }
    }

    private func adaptive(light: UInt32, dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            let hex = appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light
            return NSColor(srgbRed: CGFloat((hex >> 16) & 255) / 255,
                           green: CGFloat((hex >> 8) & 255) / 255,
                           blue: CGFloat(hex & 255) / 255, alpha: 1)
        })
    }
}

enum LibraryTextSize: String, CaseIterable {
    case small = "Small"
    case standard = "Standard"
    case large = "Large"

    var points: CGFloat {
        switch self {
        case .small: 13
        case .standard: 15
        case .large: 18
        }
    }
}
