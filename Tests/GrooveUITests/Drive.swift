import XCTest

/// Drives Groove in the simulator with the Siri Remote and saves screenshots, for checking focus
/// and layout by eye. scripts/drive.sh passes the steps; plain test runs skip it.
///
/// Steps, space separated: up down left right select hold menu playpause (each may end in *N), hold:BUTTON:SECONDS,
/// wait:SECONDS, shot:NAME, tree:NAME (the accessibility tree as text).
final class Drive: XCTestCase {
    func testDrive() throws {
        let env = ProcessInfo.processInfo.environment
        let steps = try XCTUnwrap(env["GROOVE_DRIVE"].flatMap { $0.isEmpty ? nil : $0 }, "no steps given")
        let shots = URL(fileURLWithPath: env["GROOVE_SHOTS"] ?? NSTemporaryDirectory())
        let app = XCUIApplication()
        for (key, value) in env where key.hasPrefix("GROOVE_TEST_") { app.launchEnvironment[key] = value }
        try app.launchEnvironment.map { "\($0)=\($1)" }.joined(separator: "\n")
            .write(to: shots.appendingPathComponent("launch-env.txt"), atomically: true, encoding: .utf8)
        app.launch()
        sleep(4)
        let remote = XCUIRemote.shared
        let buttons: [String: XCUIRemote.Button] = [
            "up": .up, "down": .down, "left": .left, "right": .right, "select": .select,
            "menu": .menu, "playpause": .playPause,
        ]
        for step in steps.split(separator: " ").map(String.init) {
            let parts = step.split(separator: "*").map(String.init)
            let name = parts[0], count = parts.count > 1 ? Int(parts[1]) ?? 1 : 1
            if let button = buttons[name] {
                for _ in 0..<count { remote.press(button); usleep(350_000) }
            } else if name == "hold" {
                remote.press(.select, forDuration: 1.2)
            } else if name.hasPrefix("hold:") {  // hold:right:3 holds right for 3 seconds
                let bits = name.split(separator: ":")
                remote.press(buttons[String(bits[1])] ?? .select, forDuration: bits.count > 2 ? Double(bits[2]) ?? 1.2 : 1.2)
            } else if name.hasPrefix("wait:") {
                usleep(UInt32((Double(name.dropFirst(5)) ?? 1) * 1_000_000))
            } else if name.hasPrefix("tree:") {  // the accessibility tree, for screens that look wrong
                try app.debugDescription.write(to: shots.appendingPathComponent("\(name.dropFirst(5)).txt"), atomically: true, encoding: .utf8)
            } else if name.hasPrefix("shot:") {
                usleep(600_000)  // let focus animations settle
                try XCUIScreen.main.screenshot().pngRepresentation.write(to: shots.appendingPathComponent("\(name.dropFirst(5)).png"))
            }
        }
    }
}
