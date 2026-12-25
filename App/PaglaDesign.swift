import CoreText
import OSLog
import SwiftUI

// Native mapping of PaglaDESIGN v2.2.1. One rem corresponds to 16 points.
enum PaglaDesign {
    static var appVersion: String {
        Bundle.main.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "0.4.2"
    }
    static let title = Font.custom("PaglaSans-Light", size: 28, relativeTo: .title)
    static let wordmark = Font.custom("PaglaSans-Light", size: 20, relativeTo: .title3)
    static let heading = Font.custom("PaglaSans-SemiBold", size: 15, relativeTo: .headline)
    static let body = Font.custom("PaglaSans-Regular", size: 14, relativeTo: .body)
    static let small = Font.custom("PaglaSans-Regular", size: 12, relativeTo: .callout)
    static let caption = Font.custom("PaglaSans-Regular", size: 11, relativeTo: .caption)
    static let ink = adaptive(0x0A0A0B, 0xF5F5F3)
    static let paper = adaptive(0xFFFFFF, 0x0A0A0B)
    static let surface = adaptive(0xF5F5F3, 0x17171A)
    static let border = adaptive(0xE8E8E6, 0x2A2A2E)
    static let muted = adaptive(0x6B707E, 0x9AA0AE)
    static let accent = Color(nsColor: rgb(0x6B7EFF))
    static let success = Color(nsColor: rgb(0x3E9B6E))
    static let warning = Color(nsColor: rgb(0xE0A23C))
    static let error = Color(nsColor: rgb(0xC94A4A))
    static let info = Color(nsColor: rgb(0x4A90C9))

    private static func adaptive(_ light: UInt32, _ dark: UInt32) -> Color {
        Color(nsColor: NSColor(name: nil) { appearance in
            rgb(appearance.bestMatch(from: [.darkAqua, .aqua]) == .darkAqua ? dark : light)
        })
    }

    private static func rgb(_ hex: UInt32) -> NSColor {
        NSColor(srgbRed: CGFloat(hex >> 16) / 255, green: CGFloat((hex >> 8) & 255) / 255,
                blue: CGFloat(hex & 255) / 255, alpha: 1)
    }

    static func registerFonts(in bundle: Bundle = .main) {
        let logger = Logger(subsystem: "space.paglaai.PaglaDISPLAY", category: "Typography")
        for weight in ["Light", "Regular", "SemiBold"] {
            let name = "PaglaSans-" + weight
            guard let url = bundle.url(forResource: name, withExtension: "ttf") else {
                logger.error("Missing bundled font: \(name, privacy: .public)")
                continue
            }
            var error: Unmanaged<CFError>?
            if !CTFontManagerRegisterFontsForURL(url as CFURL, .process, &error),
               let failure = error?.takeRetainedValue(),
               CFErrorGetCode(failure) != CTFontManagerError.alreadyRegistered.rawValue {
                logger.error("Could not load \(name, privacy: .public): \(failure.localizedDescription)")
            }
        }
    }
}

struct DesignSection<Content: View>: View {
    @Environment(\.colorSchemeContrast) private var contrast
    let title: LocalizedStringKey
    @ViewBuilder var content: Content

    init(_ title: LocalizedStringKey, @ViewBuilder content: () -> Content) {
        self.title = title
        self.content = content()
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(title)
                .font(PaglaDesign.heading)
                .foregroundStyle(.primary)
                .accessibilityAddTraits(.isHeader)
            VStack(alignment: .leading, spacing: 14) { content }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(16)
                .background {
                    if contrast == .increased {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(PaglaDesign.surface)
                    } else {
                        RoundedRectangle(cornerRadius: 10, style: .continuous)
                            .fill(.regularMaterial)
                    }
                }
                .overlay {
                    RoundedRectangle(cornerRadius: 10, style: .continuous)
                        .strokeBorder(contrast == .increased ? PaglaDesign.muted : PaglaDesign.border, lineWidth: contrast == .increased ? 1 : 0.75)
                }
                .labeledContentStyle(SettingsRowStyle())
        }
    }
}

private struct SettingsRowStyle: LabeledContentStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            VStack(alignment: .leading, spacing: 4) { configuration.label }
            Spacer(minLength: 8)
            configuration.content
        }
    }
}

struct DesignWarning: View {
    let text: String
    var body: some View {
        Label {
            Text(text).font(PaglaDesign.small)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(PaglaDesign.warning)
        }
    }
}

struct DesignStatusBadge: View {
    let text: String
    let color: Color
    var body: some View {
        HStack(spacing: 5) {
            Circle().fill(color).frame(width: 6, height: 6).accessibilityHidden(true)
            Text(text).font(PaglaDesign.caption).foregroundStyle(.primary)
        }
        .padding(.horizontal, 8)
        .padding(.vertical, 3)
        .background(.quaternary.opacity(0.6), in: Capsule())
        .overlay { Capsule().strokeBorder(PaglaDesign.border, lineWidth: 0.75) }
    }
}
