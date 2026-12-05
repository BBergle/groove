import AVFoundation
import XCTest
import os
@testable import Groove

/// The engine's decoding, checked sample by sample on generated files.
final class EngineTests: XCTestCase {
    private let log = Logger(subsystem: "tests", category: "engine")
    private var folder: URL!

    override func setUpWithError() throws {
        folder = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
    }

    override func tearDownWithError() throws {
        try? FileManager.default.removeItem(at: folder)
    }

    /// A file whose samples are `value(frame)` on every channel (or per channel).
    private func write(_ name: String, rate: Double, frames: Int, channels: AVAudioChannelCount = 2,
                       layout: AudioChannelLayoutTag? = nil, value: (Int, Int) -> Float) throws -> URL {
        let url = folder.appendingPathComponent(name)
        var settings: [String: Any] = [AVFormatIDKey: kAudioFormatLinearPCM, AVSampleRateKey: rate,
                                       AVNumberOfChannelsKey: channels, AVLinearPCMBitDepthKey: 32,
                                       AVLinearPCMIsFloatKey: true]
        if let layout {
            var raw = AudioChannelLayout()
            raw.mChannelLayoutTag = layout
            settings[AVChannelLayoutKey] = Data(bytes: &raw, count: MemoryLayout<AudioChannelLayout>.size)
        }
        let file = try AVAudioFile(forWriting: url, settings: settings, commonFormat: .pcmFormatFloat32, interleaved: false)
        let buffer = AVAudioPCMBuffer(pcmFormat: file.processingFormat, frameCapacity: AVAudioFrameCount(frames))!
        buffer.frameLength = AVAudioFrameCount(frames)
        for c in 0..<Int(channels) {
            for i in 0..<frames { buffer.floatChannelData![c][i] = value(i, c) }
        }
        try file.write(from: buffer)
        return url
    }

    /// Reads a run to its end; returns every output sample of channel 0 and the switch frames.
    private func drain(_ run: Run) -> (samples: [Float], switches: [AVAudioFramePosition], channels: Int) {
        var samples: [Float] = []
        var switches: [AVAudioFramePosition] = []
        var channels = 0
        for _ in 0..<10_000 {
            let chunk = run.read(log: log)
            XCTAssertFalse(chunk.failed)
            if chunk.switched { switches.append(chunk.switchFrame) }
            if let buffer = chunk.buffer {
                channels = Int(buffer.format.channelCount)
                samples += UnsafeBufferPointer(start: buffer.floatChannelData![0], count: Int(buffer.frameLength))
            }
            if run.finished && chunk.buffer.map({ $0.frameLength == 0 }) ?? true { break }
        }
        return (samples, switches, channels)
    }

    private func run(_ first: URL, then second: URL?, outputRate: Double? = nil) throws -> Run {
        let file = try AVAudioFile(forReading: first)
        let format = TrackFormat(file.processingFormat)
        let output = try XCTUnwrap(format.playerFormat(at: outputRate ?? format.sampleRate))
        let next: NextTrack = second.map { .ready(TrackFile(entry: UUID(), url: $0)) } ?? .none
        let run = Run(format: format, output: output, next: next)
        run.sources.append(Source(track: TrackFile(entry: UUID(), url: first), file: file, startSeconds: 0))
        return run
    }

    /// Two tracks of one continuous ramp come out as one unbroken ramp, switching at the exact frame.
    func testSameRateTracksJoinSampleExactly() throws {
        let a = try write("a.caf", rate: 44_100, frames: 30_001) { i, _ in Float(i) / 100_000 }
        let b = try write("b.caf", rate: 44_100, frames: 20_000) { i, _ in Float(30_001 + i) / 100_000 }
        let out = drain(try run(a, then: b))
        XCTAssertEqual(out.samples.count, 50_001)
        XCTAssertEqual(out.switches, [30_001])
        for (i, sample) in out.samples.enumerated() where abs(sample - Float(i) / 100_000) > 1e-6 {
            return XCTFail("Sample \(i) is \(sample), expected \(Float(i) / 100_000)")
        }
    }

    /// 44.1 kHz played on 48 kHz hardware: the right length, and a tone that stays clean.
    func testConvertedTrackKeepsLengthAndTone() throws {
        let rate = 44_100.0
        let tone = try write("tone.caf", rate: rate, frames: 44_100) { i, _ in Float(sin(2 * .pi * 1000 * Double(i) / rate) * 0.5) }
        let out = drain(try run(tone, then: nil, outputRate: 48_000))
        XCTAssertEqual(Double(out.samples.count), 48_000, accuracy: 64)
        // Compare the middle of the output with an ideal 1 kHz sine at 48 kHz, after finding its phase.
        let middle = Array(out.samples[12_000..<36_000])
        let ideal = (0..<middle.count).map { Float(sin(2 * .pi * 1000 * Double($0 + 12_000) / 48_000) * 0.5) }
        let best = (-60...60).map { shift -> Double in
            zip(middle.dropFirst(max(0, shift)), ideal.dropFirst(max(0, -shift))).reduce(0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) }
        }.min()!
        let signal = ideal.reduce(0) { $0 + Double($1 * $1) }
        let db = 10 * log10(best / signal)
        print("Conversion residual: \(db) dB")
        XCTAssertLessThan(db, -90, "Residual after conversion is \(db) dB")
    }

    /// A tone split across two 44.1 kHz tracks, converted to 48 kHz, has no click at the join.
    func testConvertedTracksJoinWithoutAClick() throws {
        let rate = 44_100.0
        let tone: (Int) -> Float = { Float(sin(2 * .pi * 997 * Double($0) / rate) * 0.5) }
        let a = try write("a.caf", rate: rate, frames: 33_333) { i, _ in tone(i) }
        let b = try write("b.caf", rate: rate, frames: 22_050) { i, _ in tone(33_333 + i) }
        let out = drain(try run(a, then: b, outputRate: 48_000))
        XCTAssertEqual(out.switches.count, 1)
        let join = Int(out.switches.first ?? 0)
        XCTAssertEqual(Double(join), 33_333 * 48_000 / rate, accuracy: 64)
        // Compare 2,000 samples either side of the join with an ideal continuous tone.
        let window = Array(out.samples[(join - 2_000)..<(join + 2_000)])
        let ideal = (0..<window.count).map { Float(sin(2 * .pi * 997 * Double($0 + join - 2_000) / 48_000) * 0.5) }
        let best = (-60...60).map { shift -> Double in
            zip(window.dropFirst(max(0, shift)), ideal.dropFirst(max(0, -shift))).reduce(0) { $0 + Double(($1.0 - $1.1) * ($1.0 - $1.1)) }
        }.min()!
        let db = 10 * log10(best / ideal.reduce(0) { $0 + Double($1 * $1) })
        print("Join residual: \(db) dB")
        XCTAssertLessThan(db, -90, "Residual around the join is \(db) dB")
    }

    /// 5.1 labeled with rear surrounds plays labeled as standard surrounds, samples untouched.
    func testRearSurroundFiveOneIsRelabeled() throws {
        let six = try write("six.caf", rate: 48_000, frames: 4_800, channels: 6, layout: kAudioChannelLayoutTag_WAVE_5_1_B) { i, c in
            Float(c + 1) / 10
        }
        let file = try AVAudioFile(forReading: six)
        let format = TrackFormat(file.processingFormat)
        XCTAssertEqual(format.channels, 6)
        XCTAssertEqual(format.layoutTag, kAudioChannelLayoutTag_MPEG_5_1_A)
        let out = drain(try run(six, then: nil))
        XCTAssertEqual(out.channels, 6)
        XCTAssertEqual(out.samples.first ?? 0, 0.1, accuracy: 1e-6)  // channel 0 is still channel 0
    }

    /// A track of another format is not joined: the run ends and says why.
    func testDifferentFormatEndsTheRun() throws {
        let a = try write("a.caf", rate: 48_000, frames: 4_800) { _, _ in 0.1 }
        let b = try write("b.caf", rate: 96_000, frames: 4_800) { _, _ in 0.2 }
        let first = try run(a, then: b)
        let out = drain(first)
        XCTAssertEqual(out.samples.count, 4_800)
        XCTAssertTrue(first.nextIncompatible)
    }
}
