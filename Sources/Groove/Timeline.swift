import SwiftUI

/// Now Playing's progress bar. It takes focus like the buttons: while focused it thickens; a click
/// left or right goes to the previous or next song, holding left or right jumps 10 seconds at a
/// time until let go, and sliding a thumb across the clickpad moves the marker, which the song
/// jumps to when the thumb lifts. Steps count from where the marker is, not from the playing
/// position, which lags a moment behind each jump. A click in the middle calls `select`. (It is a
/// button for that: tvOS gives the center click only to buttons.)
struct Timeline: View {
    @Environment(Playback.self) private var playback
    /// Owned by Now Playing, which focuses the bar when a new queue starts.
    var focus: FocusState<Bool>.Binding
    private var focused: Bool { focus.wrappedValue }
    /// Now Playing's controls are hidden: left and right still skip and scrub, wherever focus is.
    /// (Focus can't be relied on then: asked to move to the faded bar, tvOS puts it on the
    /// nearest thing still showing, the artist's name.)
    var hidden = false
    @State private var scrubbing: Task<Void, Never>?
    /// Where the marker is while scrubbing, ahead of the playing position.
    @State private var target: Double?
    @State private var settling: Task<Void, Never>?
    private var shown: Double { target ?? playback.elapsed }
    /// Any skip or scrub, so Now Playing shows its controls.
    let activity: () -> Void
    /// A click to the next or previous song: keeps the controls up but doesn't bring them back.
    let nudge: () -> Void
    let select: () -> Void

    var body: some View {
        let fraction = playback.duration > 0 ? min(1, shown / playback.duration) : 0
        Button(action: select) {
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
                    Text(clock(Int(shown)))
                    Spacer()
                    Text("-" + clock(max(0, Int(playback.duration - shown))))
                }
                .font(.caption).monospacedDigit()
                .foregroundStyle(focused ? .primary : .secondary)
            }
            .padding(.vertical, 8)
        }
        .buttonStyle(Plain())
        .accessibilityLabel("Playback position")
        .accessibilityValue("\(clock(Int(shown))) of \(clock(Int(playback.duration)))")
        .focused(focus)
        .focusEffectDisabled()
        .background { RemoteArrows(active: focused || hidden, click: click, hold: hold,
                                                 slide: { move(by: $0 * 10) }, slid: commit) }
        .animation(.easeOut(duration: 0.15), value: focused)
    }

    /// No platter or lift: the bar shows focus by thickening.
    private struct Plain: ButtonStyle {
        func makeBody(configuration: Configuration) -> some View { configuration.label }
    }

    /// Moves the marker; the song follows on `commit`.
    private func move(by seconds: Double) {
        activity()
        settling?.cancel()
        let to = min(max(0, shown + seconds), max(playback.duration - 1, 0))
        target = to
    }

    private func commit() {
        if let target { playback.seek(to: target) }
        settle()
    }

    /// Hand the bar back to the playing position once the jump has landed.
    private func settle() {
        settling?.cancel()
        settling = Task {
            try? await Task.sleep(for: .seconds(1))
            if !Task.isCancelled { target = nil }
        }
    }

    private func click(_ forward: Bool) {
        nudge()
        forward ? playback.next() : playback.previous()
    }

    /// Held: the marker moves 10 seconds now, then 10 more every third of a second; the song jumps
    /// once, on letting go. (Seeking at every step restarted the engine each time, and on a long
    /// song the restarts piled up into seconds of catching up after the hold.)
    private func hold(_ forward: Bool?) {
        scrubbing?.cancel()
        guard let forward else { scrubbing = nil; commit(); return }
        scrubbing = Task {
            while !Task.isCancelled {
                move(by: forward ? 10 : -10)
                try? await Task.sleep(for: .seconds(0.33))
            }
        }
    }
}

/// Left and right clicks, holds and slides on the remote, which SwiftUI can't tell apart (its move
/// command comes once, on release, for clicks and swipes alike). Recognizers on the window see the
/// real presses and touches; they only take them while `active`, so focus moves normally elsewhere.
private struct RemoteArrows: UIViewRepresentable {
    let active: Bool
    let click: (_ forward: Bool) -> Void
    /// true or false when a hold starts (forward or back), nil when it ends.
    let hold: (_ forward: Bool?) -> Void
    /// Steps slid across the clickpad: positive forward.
    let slide: (_ steps: Double) -> Void
    /// The thumb lifted after sliding.
    let slid: () -> Void

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> Host { Host(coordinator: context.coordinator) }
    func updateUIView(_ view: Host, context: Context) {
        context.coordinator.active = active
        context.coordinator.click = click
        context.coordinator.hold = hold
        context.coordinator.slide = slide
        context.coordinator.slid = slid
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
        var slide: (Double) -> Void = { _ in }
        var slid: () -> Void = {}
        private var recognizers: [UIGestureRecognizer] = []
        private var travelled: CGFloat = 0
        // ponytail: calibration knob; how far a thumb travels per 10-second step, in window points.
        private let stepDistance: CGFloat = 150

        func attach(to window: UIWindow?) {
            detach()
            guard let window else { return }
            let pan = UIPanGestureRecognizer(target: self, action: #selector(panned))
            pan.allowedTouchTypes = [NSNumber(value: UITouch.TouchType.indirect.rawValue)]
            pan.delegate = self
            window.addGestureRecognizer(pan)
            recognizers.append(pan)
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

        func gestureRecognizerShouldBegin(_ recognizer: UIGestureRecognizer) -> Bool {
            guard active else { return false }
            guard let pan = recognizer as? UIPanGestureRecognizer else { return true }
            let velocity = pan.velocity(in: pan.view)
            return abs(velocity.x) > abs(velocity.y)  // up and down still move focus off the bar
        }

        /// One step each time the thumb has travelled `stepDistance` since the last.
        @objc private func panned(_ pan: UIPanGestureRecognizer) {
            switch pan.state {
            case .began: travelled = 0
            case .changed:
                let x = pan.translation(in: pan.view).x
                let steps = ((x - travelled) / stepDistance).rounded(.towardZero)
                if steps != 0 { slide(steps); travelled += steps * stepDistance }
            case .ended, .cancelled: slid()
            default: break
            }
        }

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
