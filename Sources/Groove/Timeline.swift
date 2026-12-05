import SwiftUI

/// Now Playing's progress bar. It takes focus like the buttons: while focused it thickens; a click
/// left or right goes to the previous or next song, and holding left or right jumps 10 seconds at
/// a time until let go.
struct Timeline: View {
    @Environment(Playback.self) private var playback
    /// Owned by Now Playing, which focuses the bar when a new queue starts.
    var focus: FocusState<Bool>.Binding
    private var focused: Bool { focus.wrappedValue }
    @State private var scrubbing: Task<Void, Never>?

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
        .focused(focus)
        .focusEffectDisabled()
        .background { RemoteArrows(active: focused, click: click, hold: hold) }
        .animation(.easeOut(duration: 0.15), value: focused)
    }

    private func click(_ forward: Bool) { forward ? playback.next() : playback.previous() }

    /// Held: 10 seconds now, then 10 more every third of a second until let go.
    private func hold(_ forward: Bool?) {
        scrubbing?.cancel()
        guard let forward else { scrubbing = nil; return }
        scrubbing = Task {
            while !Task.isCancelled {
                playback.skip(by: forward ? 10 : -10)
                try? await Task.sleep(for: .seconds(0.33))
            }
        }
    }
}

/// Left and right clicks and holds on the remote, which SwiftUI can't tell apart (its move command
/// comes once, on release, and swipes send it too). Recognizers on the window see the real presses;
/// they only take them while `active`, so focus moves normally everywhere else.
private struct RemoteArrows: UIViewRepresentable {
    let active: Bool
    let click: (_ forward: Bool) -> Void
    /// true or false when a hold starts (forward or back), nil when it ends.
    let hold: (_ forward: Bool?) -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> Host { Host(coordinator: context.coordinator) }
    func updateUIView(_ view: Host, context: Context) {
        context.coordinator.active = active
        context.coordinator.click = click
        context.coordinator.hold = hold
    }
    static func dismantleUIView(_ view: Host, coordinator: Coordinator) { coordinator.detach() }

    final class Host: UIView {
        let coordinator: Coordinator
        init(coordinator: Coordinator) { self.coordinator = coordinator; super.init(frame: .zero) }
        required init?(coder: NSCoder) { nil }
        override func didMoveToWindow() { coordinator.attach(to: window) }
    }

    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        var active = false
        var click: (Bool) -> Void = { _ in }
        var hold: (Bool?) -> Void = { _ in }
        private var recognizers: [UIGestureRecognizer] = []

        func attach(to window: UIWindow?) {
            detach()
            guard let window else { return }
            for forward in [false, true] {
                let press = NSNumber(value: (forward ? UIPress.PressType.rightArrow : .leftArrow).rawValue)
                let long = UILongPressGestureRecognizer(target: self, action: forward ? #selector(holdRight) : #selector(holdLeft))
                long.minimumPressDuration = 0.4
                let tap = UITapGestureRecognizer(target: self, action: forward ? #selector(clickRight) : #selector(clickLeft))
                tap.require(toFail: long)
                for recognizer in [long, tap] as [UIGestureRecognizer] {
                    recognizer.allowedPressTypes = [press]
                    recognizer.allowedTouchTypes = []
                    recognizer.delegate = self
                    window.addGestureRecognizer(recognizer)
                    recognizers.append(recognizer)
                }
            }
        }

        func detach() {
            for recognizer in recognizers { recognizer.view?.removeGestureRecognizer(recognizer) }
            recognizers = []
        }

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool { active }

        @objc private func clickLeft() { click(false) }
        @objc private func clickRight() { click(true) }
        @objc private func holdLeft(_ r: UILongPressGestureRecognizer) { held(r, forward: false) }
        @objc private func holdRight(_ r: UILongPressGestureRecognizer) { held(r, forward: true) }
        private func held(_ r: UILongPressGestureRecognizer, forward: Bool) {
            switch r.state {
            case .began: hold(forward)
            case .ended, .cancelled, .failed: hold(nil)
            default: break
            }
        }
    }
}
