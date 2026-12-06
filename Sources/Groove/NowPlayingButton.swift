import SwiftUI
import UIKit

/// The way into Now Playing, apart from the tabs: a glass circle left of the tab bar with the
/// cover and moving bars. Focused, it widens to say Now Playing. It rides along with the tab bar,
/// so it slides away when a page scrolls the bar away.
struct NowPlayingButton: View {
    @Environment(Playback.self) private var playback
    let open: () -> Void
    @State private var bar = TabBarSpot()

    var body: some View {
        Button(action: open) { Text("Now Playing") }
            .buttonStyle(Pill(coverId: playback.current?.coverArt, playing: playback.isPlaying))
            .padding(.leading, 80)
            .frame(height: max(bar.height, 1))
            .offset(y: bar.minY)
            .opacity(bar.visible ? 1 : 0)
            .disabled(!bar.visible)
            .background { TabBarTracker(spot: $bar) }
            .animation(.easeOut(duration: 0.2), value: bar)
    }

    private struct Pill: ButtonStyle {
        let coverId: String?
        let playing: Bool
        func makeBody(configuration: Configuration) -> some View { Content(configuration: configuration, coverId: coverId, playing: playing) }

        struct Content: View {
            let configuration: Configuration
            let coverId: String?
            let playing: Bool
            @Environment(\.isFocused) private var focused

            var body: some View {
                HStack(spacing: 14) {
                    CoverImage(coverId: coverId, size: 52, round: true)
                        .overlay { if playing { Bars().padding(14).background(Circle().fill(.black.opacity(0.35))) } }
                    if focused {
                        configuration.label.font(.callout.weight(.semibold)).fixedSize()
                            .transition(.opacity.combined(with: .move(edge: .leading)))
                    }
                }
                .padding(7)
                .padding(.trailing, focused ? 18 : 0)
                .foregroundStyle(focused ? Color.black : Color.white)
                .glassEffect(.regular.tint(.white.opacity(focused ? 0.85 : 0)), in: .capsule)
                .scaleEffect(focused && !configuration.isPressed ? 1.06 : 1, anchor: .leading)
                .shadow(color: .black.opacity(focused ? 0.3 : 0), radius: 10, y: 6)
                .animation(.smooth(duration: 0.25), value: focused)
            }
        }
    }

    /// Three bars bouncing, the "this is playing" sign.
    private struct Bars: View {
        var body: some View {
            TimelineView(.animation(minimumInterval: 1 / 20)) { timeline in
                let t = timeline.date.timeIntervalSinceReferenceDate
                HStack(alignment: .bottom, spacing: 3) {
                    ForEach(0..<3, id: \.self) { i in
                        Capsule().fill(.white).frame(width: 4, height: 6 + 14 * abs(sin(t * (2.6 + Double(i) * 0.7) + Double(i))))
                    }
                }
                .frame(height: 20, alignment: .bottom)
            }
        }
    }
}

/// Where tvOS's tab bar is on screen right now.
struct TabBarSpot: Equatable {
    var minY: CGFloat = 0
    var height: CGFloat = 0
    var visible = false
}

/// Reads the system tab bar's place each frame (tvOS slides it away as pages scroll; there is no
/// SwiftUI signal for that).
private struct TabBarTracker: UIViewRepresentable {
    @Binding var spot: TabBarSpot

    func makeCoordinator() -> Coordinator { Coordinator() }
    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        context.coordinator.view = view
        context.coordinator.report = { spot = $0 }
        context.coordinator.start()
        return view
    }
    func updateUIView(_ view: UIView, context: Context) { context.coordinator.report = { spot = $0 } }
    static func dismantleUIView(_ view: UIView, coordinator: Coordinator) { coordinator.stop() }

    @MainActor final class Coordinator: NSObject {
        weak var view: UIView?
        var report: (TabBarSpot) -> Void = { _ in }
        private weak var bar: UITabBar?
        private var link: CADisplayLink?
        private var last = TabBarSpot()

        // ponytail: polls every frame (cheap: one frame lookup); a KVO on the bar's layer would be quieter.
        func start() {
            link = CADisplayLink(target: self, selector: #selector(tick))
            link?.preferredFrameRateRange = CAFrameRateRange(minimum: 15, maximum: 30)
            link?.add(to: .main, forMode: .common)
        }
        func stop() { link?.invalidate(); link = nil }

        @objc private func tick() {
            guard let window = view?.window else { return }
            if bar?.window == nil { bar = Self.find(in: window) }
            var spot = TabBarSpot()
            if let bar, !bar.isHidden, bar.alpha > 0.01 {
                // The presentation layer, so the circle follows the bar while it animates.
                let frame = (bar.layer.presentation() ?? bar.layer).frame
                let inWindow = bar.superview?.convert(frame, to: window) ?? frame
                spot = TabBarSpot(minY: inWindow.minY, height: inWindow.height, visible: inWindow.maxY > 4)
            }
            if spot != last { last = spot; report(spot) }
        }

        private static func find(in view: UIView) -> UITabBar? {
            if let bar = view as? UITabBar { return bar }
            for sub in view.subviews { if let bar = find(in: sub) { return bar } }
            return nil
        }
    }
}
