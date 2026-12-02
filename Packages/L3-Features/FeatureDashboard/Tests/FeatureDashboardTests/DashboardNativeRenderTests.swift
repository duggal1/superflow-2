import AppKit
import AVFoundation
import CoreText
import SwiftUI
import SuperflowKernel
import SuperflowTestKit
import SuperflowUIComponents
import XCTest
@testable import SuperflowFeatureDashboard

@MainActor
final class DashboardNativeRenderTests: XCTestCase {
    func testDashboardWithRecentDictationRendersInBothAppearances() async throws {
        guard let output = ProcessInfo.processInfo.environment["DASHBOARD_SNAPSHOT_DIR"] else { return }
        let repository = InMemoryRepository()
        let now = Date()
        let record = SessionRecord(kind: .dictation, startedAt: now, status: .complete,
                                   frontmostBundleID: "com.apple.TextEdit", modelProfile: "test", wordCount: 14)
        try await repository.createSession(record)
        try await repository.appendSegment(Segment(sessionID: record.id, index: 0,
            startMs: 0, endMs: 5000, source: .mic,
            rawText: "um the budget is twelve thousand dollars",
            cleanedText: "The budget is $12,000, and we meet on Tuesday at 3 PM.", cleanupState: .cleaned))
        for (day, hour, words) in [(39, 9, 12), (27, 15, 32), (21, 19, 28), (18, 20, 46), (10, 21, 68)] {
            let date = try XCTUnwrap(Calendar.current.date(byAdding: .day, value: -day, to: now))
            let time = try XCTUnwrap(Calendar.current.date(bySettingHour: hour, minute: 0, second: 0, of: date))
            try await repository.createSession(SessionRecord(kind: .dictation, startedAt: time, status: .complete,
                                                             modelProfile: "test", wordCount: words))
        }
        let audio = FileManager.default.temporaryDirectory
            .appendingPathComponent(UUID().uuidString).appendingPathExtension("caf")
        defer { try? FileManager.default.removeItem(at: audio) }
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1))
        let file = try AVAudioFile(forWriting: audio, settings: format.settings)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: 16_000))
        buffer.frameLength = 16_000
        try file.write(from: buffer)
        let model = DashboardViewModel(repository: repository, audioLookup: { id in
            id == record.id && FileManager.default.fileExists(atPath: audio.path) ? audio : nil
        })
        await model.load()
        XCTAssertEqual(model.recent.entries.count, 5)
        XCTAssertEqual(model.usage.count, 1)
        XCTAssertEqual(model.recent.entries.first?.audio, audio)
        let clip = await RowClipLoader.load(audio)
        let player = ClipPlayer()
        player.load(try XCTUnwrap(clip))
        player.play()
        XCTAssertEqual(player.state, .playing)
        player.pause()
        XCTAssertEqual(player.state, .paused)
        player.stop()
        try await render(model, output: output)
        try FileManager.default.removeItem(at: audio)
        await model.load()
        XCTAssertNil(model.recent.entries.first?.audio)
    }

    private func render(_ model: DashboardViewModel, output: String) async throws {
        _ = NSApplication.shared
        var root = URL(fileURLWithPath: #filePath)
        for _ in 0..<6 { root.deleteLastPathComponent() }
        for name in ["SerifVinci.otf", "InstrumentSans-Variable.ttf"] {
            _ = CTFontManagerRegisterFontsForURL(root.appendingPathComponent("App/Resources/Fonts/\(name)") as CFURL, .process, nil)
        }
        let directory = URL(fileURLWithPath: output, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        for (name, scheme, width) in [("light", ColorScheme.light, 1040.0), ("dark", ColorScheme.dark, 660.0)] {
            let host = NSHostingView(rootView: DashboardView(model: model)
                .environment(MenuHost()).environment(DialogHost())
                .environment(\.colorScheme, scheme).transaction { $0.disablesAnimations = true })
            host.sizingOptions = []
            let size = CGSize(width: width, height: 1240)
            let window = NSWindow(contentRect: CGRect(origin: CGPoint(x: -10_000, y: -10_000), size: size),
                                  styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.contentView = host
            window.orderBack(nil)
            try await Task.sleep(for: .seconds(1))
            host.layoutSubtreeIfNeeded()
            let bitmap = try XCTUnwrap(NSBitmapImageRep(bitmapDataPlanes: nil,
                pixelsWide: Int(width * 2), pixelsHigh: 2480, bitsPerSample: 8, samplesPerPixel: 4,
                hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0))
            bitmap.size = size
            host.cacheDisplay(in: host.bounds, to: bitmap)
            try XCTUnwrap(bitmap.representation(using: .png, properties: [:]))
                .write(to: directory.appendingPathComponent("dashboard-\(name).png"))
            window.close()
        }
    }
}
