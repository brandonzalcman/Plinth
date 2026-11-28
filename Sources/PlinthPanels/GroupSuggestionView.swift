import SwiftUI
import AppKit
import PlinthModel

/// An unobtrusive pill shown above the bar when some sites have been open together for a while:
/// their icons, "Group Docs, Mail & Calendar?", a quiet "Not now" and an accent "Group", and with
/// `onNeverSuggest` a small × menu (also on right-click) to stop suggestions altogether.
/// The view itself does nothing when ignored; it never takes focus or keys. Width fits its content, up to
/// `GroupSuggestionView.maxWidth`.
public struct GroupSuggestionView: View {
    private let keys: [SiteKey]
    private let siteNames: [String]
    private let accent: Color
    private let icon: (SiteKey) -> NSImage?
    private let onGroup: () -> Void
    private let onNotNow: () -> Void
    private let onNeverSuggest: (() -> Void)?
    @Environment(\.colorScheme) private var scheme

    public static let height: CGFloat = 40
    /// Just short of half the height: a full-radius continuous corner leaves flat ticks at the sides.
    static let cornerRadius: CGFloat = 16
    public static let maxWidth: CGFloat = 480

    /// - Parameters:
    ///   - keys: the sites to group, in display order.
    ///   - siteNames: their display names, in `keys` order.
    ///   - onNeverSuggest: "Don't suggest groups"; nil leaves the menu out.
    public init(keys: [SiteKey],
                siteNames: [String],
                accent: Color,
                icon: @escaping (SiteKey) -> NSImage?,
                onGroup: @escaping () -> Void,
                onNotNow: @escaping () -> Void,
                onNeverSuggest: (() -> Void)? = nil) {
        self.keys = keys; self.siteNames = siteNames; self.accent = accent; self.icon = icon
        self.onGroup = onGroup; self.onNotNow = onNotNow; self.onNeverSuggest = onNeverSuggest
    }

    /// Convenience for a `GroupSuggestion` straight from the model.
    public init(suggestion: GroupSuggestion,
                accent: Color,
                icon: @escaping (SiteKey) -> NSImage?,
                onGroup: @escaping () -> Void,
                onNotNow: @escaping () -> Void,
                onNeverSuggest: (() -> Void)? = nil) {
        self.init(keys: suggestion.keys, siteNames: suggestion.siteNames, accent: accent, icon: icon,
                  onGroup: onGroup, onNotNow: onNotNow, onNeverSuggest: onNeverSuggest)
    }

    private var question: String { "Group \(PanelText.joinedNames(siteNames))?" }

    public var body: some View {
        let palette = PanelPalette(scheme)
        HStack(spacing: 10) {
            SiteIconStack(keys: keys, names: siteNames, icon: icon, size: 16, palette: palette)
            Text(question)
                .font(.system(size: 13, weight: .medium))
                .foregroundStyle(palette.primary)
                .lineLimit(1)
                .truncationMode(.tail)
            HStack(spacing: 2) {
                PanelPillButton(title: "Not now", style: .quiet, palette: palette, action: onNotNow)
                PanelPillButton(title: "Group", style: .accent(accent), palette: palette, action: onGroup)
                if let onNeverSuggest {
                    GroupSuggestionMenu(color: palette.secondary, onNotNow: onNotNow, onNeverSuggest: onNeverSuggest)
                }
            }
        }
        .padding(.leading, 12)
        .padding(.trailing, 7)
        .frame(height: Self.height)
        .frame(maxWidth: Self.maxWidth)
        .fixedSize(horizontal: true, vertical: false)
        .panelChrome(cornerRadius: Self.cornerRadius)
        .groupSuggestionContextMenu(onNotNow: onNotNow, onNeverSuggest: onNeverSuggest)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(question)
    }
}

/// The small × beside a group suggestion: this one, or all of them.
public struct GroupSuggestionMenu: View {
    private let color: Color
    private let onNotNow: () -> Void
    private let onNeverSuggest: () -> Void
    @State private var hovered = false

    public init(color: Color, onNotNow: @escaping () -> Void, onNeverSuggest: @escaping () -> Void) {
        self.color = color; self.onNotNow = onNotNow; self.onNeverSuggest = onNeverSuggest
    }

    public var body: some View {
        Menu {
            GroupSuggestionMenuItems(onNotNow: onNotNow, onNeverSuggest: onNeverSuggest)
        } label: {
            Image(systemName: "xmark")
                .font(.system(size: 9, weight: .bold))
                .foregroundStyle(color)
                .frame(width: 22, height: 22)
                .background(Circle().fill(color.opacity(hovered ? 0.16 : 0)))
                .contentShape(Circle())
        }
        .menuStyle(.button)
        .buttonStyle(.plain)
        .menuIndicator(.hidden)
        .fixedSize()
        .onHover { hovered = $0 }
        .help("Dismiss")
        .accessibilityLabel("Dismiss options")
    }
}

struct GroupSuggestionMenuItems: View {
    let onNotNow: () -> Void
    let onNeverSuggest: () -> Void

    var body: some View {
        Button("Not now", action: onNotNow)
        Button("Don't suggest groups", action: onNeverSuggest)
    }
}

public extension View {
    /// The same two choices on right-click; nothing when `onNeverSuggest` is nil.
    @ViewBuilder
    func groupSuggestionContextMenu(onNotNow: @escaping () -> Void, onNeverSuggest: (() -> Void)?) -> some View {
        if let onNeverSuggest {
            contextMenu { GroupSuggestionMenuItems(onNotNow: onNotNow, onNeverSuggest: onNeverSuggest) }
        } else {
            self
        }
    }
}
