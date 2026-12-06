import SwiftUI

/// A list row the way tvOS draws one: a white platter with dark text that lifts when focused, a
/// faint one when `selected`, nothing otherwise.
struct RowButtonStyle: ButtonStyle {
    var selected = false

    func makeBody(configuration: Configuration) -> some View {
        Row(configuration: configuration, selected: selected)
    }

    private struct Row: View {
        let configuration: Configuration
        let selected: Bool
        @Environment(\.isFocused) private var focused

        var body: some View {
            configuration.label
                .padding(.horizontal, 24)
                .padding(.vertical, 13)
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

/// The one size of type for rows, wherever a list is: songs, Up Next, Settings, searches. The
/// owner wanted every list the size of an album's track listing; change it here, not per list.
extension Font {
    /// A row's words.
    static let row = Font.callout.weight(.medium)
    /// What goes with them: an artist under a title, a value at the end, a note under a group.
    static let rowDetail = Font.caption
}

extension View {
    /// A page's main action (Play): solid glass in the page's color. Its neighbors use `.glass`.
    func mainButton(_ tint: Color?) -> some View { buttonStyle(.glassProminent).tint(tint) }
}
