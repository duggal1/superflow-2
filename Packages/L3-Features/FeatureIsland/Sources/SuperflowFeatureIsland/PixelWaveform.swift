import Foundation
import SuperflowDesignSystem
import SwiftUI

/// Voice samples travel outward from the center as a crisp, symmetric trace.
struct IslandPixelMeter: View {
    let meter: IslandMeterModel
    var columns = 11
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    var body: some View {
        let cols = columns
        let grid = IslandPixelGrid(scale: scale)
        TimelineView(.animation) { timeline in
            let _ = meter.advance(timeline.date.timeIntervalSinceReferenceDate)
            let live = meter.shown
            let trail = meter.trail
            let phase = reduceMotion ? 0 : meter.phase
            Canvas { context, _ in
                let mid = 2
                for column in 0..<cols {
                    let distance = abs(column - cols / 2)
                    let value = distance == 0
                        ? live
                        : trail[min(distance - 1, trail.count - 1)]
                    let half = value < 0.04 ? 0 : (value < 0.75 ? 1 : 2)
                    let direction: CGFloat = column == cols / 2 ? 0 : (column < cols / 2 ? -1 : 1)
                    let x = CGFloat(column) * 3 + direction * phase * 3
                    guard half > 0 else {
                        cell(&context, grid, x, mid, Tok.accent)
                        continue
                    }
                    cell(&context, grid, x, mid - half, Tok.accent)
                    cell(&context, grid, x, mid + half, Tok.accent)
                }
            }
        }
        .frame(width: grid.length(CGFloat(cols) * 3 - 1), height: grid.length(14))
        .accessibilityHidden(true)
    }
}

/// Meeting-only waveform: direct native port of the landing PixelWave.
struct IslandPixelBarcode: View {
    let meter: IslandMeterModel
    @Environment(\.displayScale) private var scale
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var origin = Date()

    var body: some View {
        let grid = IslandPixelGrid(scale: scale)
        TimelineView(.animation(paused: reduceMotion)) { timeline in
            let clock = reduceMotion ? 0 : max(0, timeline.date.timeIntervalSince(origin))
            Canvas { context, _ in
                for column in 0..<29 {
                    let half = MeetingWaveShape.half(Double(column) / 28, clock: clock, phase: 0, maximum: 4)
                    for offset in -half...half {
                        let tone = half == 0 ? MeetingWaveShape.quiet
                            : abs(offset) == half ? MeetingWaveShape.tip : MeetingWaveShape.core
                        cell(&context, grid, CGFloat(column) * 3, 4 + offset, tone)
                    }
                }
            }
        }
        .frame(width: grid.length(86), height: grid.length(26))
        .accessibilityHidden(true)
    }
}

enum MeetingWaveShape {
    static let quiet = Color(red: 49.0 / 255, green: 85.0 / 255, blue: 143.0 / 255)
    static let core = Color(red: 37.0 / 255, green: 99.0 / 255, blue: 235.0 / 255)
    static let tip = Color(red: 147.0 / 255, green: 197.0 / 255, blue: 253.0 / 255)

    static func half(_ u: Double, clock: Double, phase: Double, maximum: Int) -> Int {
        let x = min(1, max(0, u))
        let taper = pow(max(0, sin(.pi * x)), 0.75)
        let packet = 0.22 + 0.78 * pow(abs(sin(x * 7.8 - clock * 2.2 + phase * 0.2)), 1.8)
        let detail = 0.74 + 0.26 * cos(x * 44 - clock * 7)
        return max(0, min(maximum, Int((Double(maximum) * taper * packet * detail).rounded())))
    }
}

/// One 2 x 2 cell on a 3 pt pitch. Whole device pixels, never antialiased.
private func cell(_ context: inout GraphicsContext, _ grid: IslandPixelGrid, _ x: CGFloat, _ row: Int, _ tone: Color) {
    context.fill(Path(grid.rect(CGRect(x: x, y: CGFloat(row) * 3, width: 2, height: 2))),
                 with: .color(tone),
                 style: FillStyle(antialiased: false))
}
