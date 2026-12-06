import SwiftUI

/// A list row the way tvOS draws one: a white platter with dark text that lifts when focused, a
/// faint one when `selected`, nothing otherwise.
struct RowButtonStyle: ButtonStyle {
    var selected = false
    /// A lower row, for lists of one-line rows in smaller type (an album's songs).
    var compact = false

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, selected: selected, compact: compact)
    }

    private struct Row: View {
        let configuration: Configuration
        let selected: Bool
        let compact: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .padding(.horizontal, 24)
                .padding(.vertical, compact ? 13 : 20)
                .frame(maxWidth: .infinity, alignment: .leading)
                .foregroundStyle(focused ? Color.black : Color.primary)
                .background {
                    RoundedRectangle(cornerRadius: 16, style: .continuous)
                        .fill(focused ? Color.white : Color.white.opacity(selected ? 0.12 : 0))
                        .shadow(color: .black.opacity(focused ? 0.35 : 0), radius: 18, y: 10)
                }
                .scaleEffect(focused && !configuration.isPressed ? 1.015 : 1)
                .animation(.easeOut(duration: 0.16), value: focused)
                .animation(.easeOut(duration: 0.1), value: configuration.isPressed)
        }
    }
}

extension View {
    /// A page's main action (Play): solid glass in the page's color. Its neighbors use `.glass`.
    func mainButton(_ tint: Color?) -> some View { buttonStyle(.glassProminent).tint(tint) }
}
