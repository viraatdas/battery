import AppKit
import SwiftUI

/// Shared layout constants. One place to change the rhythm of the whole panel.
enum Metrics {
    static let popoverWidth: CGFloat = 420
    static let popoverMaxHeight: CGFloat = 720
    /// Horizontal inset used by every section, so all content shares one margin.
    static let inset: CGFloat = 16
    /// Space between sections.
    static let sectionSpacing: CGFloat = 18
    /// Space between rows inside a section.
    static let rowSpacing: CGFloat = 8
}

/// A titled block of content: small uppercase heading, optional trailing accessory,
/// optional footnote underneath. Every section of the popover uses it, which is
/// what makes the panel read as one document instead of six widgets.
struct PanelSection<Content: View, Accessory: View>: View {
    var title: String
    var footnote: String?
    @ViewBuilder var content: Content
    @ViewBuilder var accessory: Accessory

    var body: some View {
        VStack(alignment: .leading, spacing: Metrics.rowSpacing) {
            HStack(alignment: .firstTextBaseline) {
                Text(title)
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(.secondary)
                    .textCase(.uppercase)
                    .kerning(0.4)
                Spacer(minLength: 8)
                accessory
            }
            content
            if let footnote {
                Text(footnote)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(.horizontal, Metrics.inset)
    }
}

extension PanelSection where Accessory == EmptyView {
    init(title: String, footnote: String? = nil, @ViewBuilder content: () -> Content) {
        self.init(title: title, footnote: footnote, content: content, accessory: { EmptyView() })
    }
}

/// A horizontal rule that matches the popover's insets.
struct SectionDivider: View {
    var body: some View {
        Divider().padding(.horizontal, Metrics.inset)
    }
}

/// A thin proportional bar. Used for offender shares and the category stack, so
/// both read at the same weight.
struct ShareBar: View {
    var fraction: Double
    var color: Color
    var width: CGFloat
    var height: CGFloat = 6

    var body: some View {
        let clamped = min(max(fraction.isFinite ? fraction : 0, 0), 1)
        ZStack(alignment: .leading) {
            Capsule(style: .continuous)
                .fill(.quaternary)
            Capsule(style: .continuous)
                .fill(color)
                .frame(width: max(clamped > 0 ? 3 : 0, width * clamped))
        }
        .frame(width: width, height: height)
        .accessibilityHidden(true)
    }
}

/// A short line of italic-free small print, for the "these are estimates" notes
/// that this app is obliged to show wherever it apportions rather than measures.
struct Footnote: View {
    var text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.caption2)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}

/// "Nothing to show" copy in the same voice everywhere.
struct EmptyHint: View {
    var text: String

    init(_ text: String) { self.text = text }

    var body: some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.vertical, 6)
    }
}

extension Text {
    /// Numbers must not reflow as they change; every figure in this app is
    /// tabular.
    func numeric() -> Text { self.monospacedDigit() }
}

/// A shell command with a "Copy" button, in the app's own visual language.
///
/// Used everywhere the app explains a command instead of running it itself:
/// onboarding when there is no database yet, and the per-app panels' notice
/// when the daemon has never written a process sample.
struct CommandBox: View {
    var command: String

    @State private var copied = false
    @Environment(\.isOffscreenRender) private var isOffscreenRender

    var body: some View {
        HStack(spacing: 8) {
            Text(command)
                .font(.system(.callout, design: .monospaced))
                .textSelection(.enabled)
                .lineLimit(1)
                .minimumScaleFactor(0.65)
            Spacer(minLength: 8)
            if isOffscreenRender {
                // Like the segmented pickers, a borderless NSButton's bezel
                // needs a live window to draw into and comes out as the same
                // solid block offscreen. A static label stands in for it here.
                Label("Copy", systemImage: "doc.on.doc")
                    .labelStyle(.titleAndIcon)
                    .font(.caption)
                    .foregroundStyle(.tint)
            } else {
                Button {
                    copy()
                } label: {
                    Label(copied ? "Copied" : "Copy", systemImage: copied ? "checkmark" : "doc.on.doc")
                        .labelStyle(.titleAndIcon)
                        .font(.caption)
                }
                .buttonStyle(.borderless)
                .foregroundStyle(.tint)
                .help("Copy the command to the clipboard")
            }
        }
        .padding(.horizontal, 10)
        .padding(.vertical, 8)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 7, style: .continuous))
        .overlay(
            RoundedRectangle(cornerRadius: 7, style: .continuous)
                .strokeBorder(.separator, lineWidth: 1)
        )
    }

    private func copy() {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(command, forType: .string)
        copied = true
        Task {
            try? await Task.sleep(nanoseconds: 1_600_000_000)
            copied = false
        }
    }
}

/// A non-interactive lookalike for `Picker(.segmented)`, used only by the
/// offscreen self-test in place of the real thing — see `isOffscreenRender`.
struct SegmentedStandIn: View {
    var options: [String]
    var selected: String

    var body: some View {
        HStack(spacing: 1) {
            ForEach(options, id: \.self) { option in
                Text(option)
                    .font(.caption2.weight(option == selected ? .semibold : .regular))
                    .foregroundStyle(option == selected ? Color.primary : Color.secondary)
                    .frame(maxWidth: .infinity)
                    .padding(.vertical, 3)
                    .background(
                        option == selected ? Color.primary.opacity(0.12) : Color.clear,
                        in: RoundedRectangle(cornerRadius: 4, style: .continuous)
                    )
            }
        }
        .padding(2)
        .background(Color.primary.opacity(0.06), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
    }
}
