import SwiftUI

/// Now Playing's progress bar. It takes focus like the buttons: while focused it thickens, and
/// left and right on the remote jump 10 seconds back or ahead.
struct Timeline: View {
    @Environment(Playback.self) private var playback
    @FocusState private var focused: Bool

    var body: some View {
        let fraction = playback.duration > 0 ? min(1, playback.elapsed / playback.duration) : 0
        VStack(spacing: 14) {
            GeometryReader { bar in
                Capsule().fill(.white.opacity(focused ? 0.35 : 0.2))
                    .overlay(alignment: .leading) {
                        Capsule().fill(.white).frame(width: bar.size.width * fraction)
                    }
            }
            .frame(height: focused ? 16 : 6)
            .frame(height: 16)
            .shadow(color: .black.opacity(focused ? 0.4 : 0), radius: 10, y: 6)
            HStack {
                Text(clock(Int(playback.elapsed)))
                Spacer()
                Text("-" + clock(max(0, Int(playback.duration - playback.elapsed))))
            }
            .font(.caption).monospacedDigit()
            .foregroundStyle(focused ? .primary : .secondary)
        }
        .padding(.vertical, 8)
        .focusable()
        .focused($focused)
        .focusEffectDisabled()
        .onMoveCommand { direction in
            switch direction {
            case .left: playback.skip(by: -10)
            case .right: playback.skip(by: 10)
            default: break
            }
        }
        .animation(.easeOut(duration: 0.15), value: focused)
    }
}
