import AppKit
import SwiftUI

struct AppPalette {
    let windowBackground: Color
    let windowNSColor: NSColor
    let cardBackground: Color
    let insetBackground: Color
    let border: Color
    let heading: Color
    let primaryText: Color
    let secondaryText: Color
    let placeholder: Color
    let accent: Color
    let prominentEnabledFill: Color
    let prominentEnabledText: Color
    let prominentDisabledFill: Color
    let prominentDisabledText: Color
    let selection: Color

    static func make(_ scheme: ColorScheme) -> AppPalette {
        if scheme == .dark {
            return AppPalette(
                windowBackground: Self.srgb(0.110, 0.110, 0.118),
                windowNSColor: Self.ns(0.110, 0.110, 0.118),
                cardBackground: Self.srgb(0.173, 0.173, 0.184),
                insetBackground: Self.srgb(0.086, 0.086, 0.094),
                border: Self.srgb(0.353, 0.353, 0.373),
                heading: Self.srgb(0.925, 0.925, 0.941),
                primaryText: Self.srgb(0.863, 0.863, 0.882),
                secondaryText: Self.srgb(0.690, 0.690, 0.722),
                placeholder: Self.srgb(0.557, 0.557, 0.588),
                accent: Color(nsColor: .controlAccentColor),
                prominentEnabledFill: Color(nsColor: .controlAccentColor),
                prominentEnabledText: Self.srgb(0.98, 0.98, 0.99),
                prominentDisabledFill: Self.srgb(0.227, 0.227, 0.239),
                prominentDisabledText: Self.srgb(0.643, 0.643, 0.675),
                selection: Self.srgb(0.165, 0.255, 0.392)
            )
        }
        return AppPalette(
            windowBackground: Self.srgb(0.918, 0.918, 0.929),
            windowNSColor: Self.ns(0.918, 0.918, 0.929),
            cardBackground: Self.srgb(0.988, 0.988, 0.992),
            insetBackground: Self.srgb(0.949, 0.949, 0.957),
            border: Self.srgb(0.753, 0.753, 0.773),
            heading: Self.srgb(0.110, 0.110, 0.125),
            primaryText: Self.srgb(0.173, 0.173, 0.188),
            secondaryText: Self.srgb(0.318, 0.318, 0.345),
            placeholder: Self.srgb(0.439, 0.439, 0.467),
            accent: Color(nsColor: .controlAccentColor),
            prominentEnabledFill: Color(nsColor: .controlAccentColor),
            prominentEnabledText: Self.srgb(1, 1, 1),
            prominentDisabledFill: Self.srgb(0.863, 0.863, 0.878),
            prominentDisabledText: Self.srgb(0.353, 0.353, 0.380),
            selection: Self.srgb(0.812, 0.875, 0.969)
        )
    }

    private static func srgb(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> Color {
        Color(nsColor: ns(r, g, b))
    }

    private static func ns(_ r: CGFloat, _ g: CGFloat, _ b: CGFloat) -> NSColor {
        NSColor(srgbRed: r, green: g, blue: b, alpha: 1)
    }
}

struct AppGroupBoxStyle: GroupBoxStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = AppPalette.make(colorScheme)
        VStack(alignment: .leading, spacing: 6) {
            configuration.label
                .foregroundStyle(palette.heading)
            configuration.content
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(8)
                .background(palette.cardBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay(
                    RoundedRectangle(cornerRadius: 6, style: .continuous)
                        .strokeBorder(palette.border, lineWidth: 1)
                )
        }
    }
}

struct AppGroupedLabeledContentStyle: LabeledContentStyle {
    @Environment(\.colorScheme) private var colorScheme

    func makeBody(configuration: Configuration) -> some View {
        let palette = AppPalette.make(colorScheme)
        HStack(alignment: .firstTextBaseline, spacing: 12) {
            configuration.label
                .foregroundStyle(palette.secondaryText)
            Spacer(minLength: 8)
            configuration.content
                .foregroundStyle(palette.primaryText)
                .multilineTextAlignment(.trailing)
        }
    }
}

struct AppProminentButtonStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        AppProminentButton(configuration: configuration)
    }
}

private struct AppProminentButton: View {
    let configuration: ButtonStyleConfiguration
    @Environment(\.isEnabled) private var isEnabled
    @Environment(\.colorScheme) private var colorScheme
    @State private var hovering = false

    var body: some View {
        let palette = AppPalette.make(colorScheme)
        let fill: Color = {
            if !isEnabled { return palette.prominentDisabledFill }
            return palette.prominentEnabledFill
        }()
        configuration.label
            .foregroundStyle(isEnabled ? palette.prominentEnabledText : palette.prominentDisabledText)
            .padding(.horizontal, 14)
            .padding(.vertical, 8)
            .background(fill, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
            .overlay(
                RoundedRectangle(cornerRadius: 6, style: .continuous)
                    .strokeBorder(isEnabled ? palette.prominentEnabledFill : palette.border, lineWidth: 1)
            )
            .brightness(isEnabled && configuration.isPressed ? -0.08 : (isEnabled && hovering ? 0.06 : 0))
            .onHover { hovering = $0 }
    }
}

struct AppWindowBackground: NSViewRepresentable {
    var color: NSColor

    func makeNSView(context: Context) -> NSView {
        NSView()
    }

    func updateNSView(_ nsView: NSView, context: Context) {
        DispatchQueue.main.async {
            nsView.window?.backgroundColor = color
        }
    }
}

extension View {
    func appInsetWell(_ palette: AppPalette) -> some View {
        overlay(
            RoundedRectangle(cornerRadius: 6, style: .continuous)
                .strokeBorder(palette.border, lineWidth: 1)
        )
        .background(palette.insetBackground, in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }

    func appThemedChrome(_ palette: AppPalette) -> some View {
        background(palette.windowBackground)
            .background(AppWindowBackground(color: palette.windowNSColor))
            .groupBoxStyle(AppGroupBoxStyle())
            .tint(palette.accent)
    }
}
