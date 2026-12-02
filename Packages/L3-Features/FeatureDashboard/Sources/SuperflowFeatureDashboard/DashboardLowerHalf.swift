import AppKit
import SuperflowDesignSystem
import SuperflowIcons
import SuperflowUIComponents
import SwiftUI
import UniformTypeIdentifiers

/// Real app icon from the system. Falls back to the generic application icon.
public struct AppIcon: View {
    private let bundleID: String
    private let size: CGFloat
    @State private var image: NSImage?

    public init(bundleID: String, size: CGFloat = 20) {
        self.bundleID = bundleID
        self.size = size
    }

    public var body: some View {
        Group {
            if let image {
                Image(nsImage: image)
                    .resizable()
                    .interpolation(.high)
            } else {
                Color.clear
            }
        }
        .frame(width: size, height: size)
        .onAppear {
            if image == nil { image = Self.load(bundleID) }
        }
        .accessibilityHidden(true)
    }

    private static func load(_ bundleID: String) -> NSImage {
        if let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: bundleID) {
            return NSWorkspace.shared.icon(forFile: url.path)
        }
        return NSWorkspace.shared.icon(for: .applicationBundle)
    }
}

/// Your hours: the day cut into three eight-hour blocks, so the shape of the
/// working day is legible before reading a single label. The readout above is
/// the tooltip; there is no floating label.
public struct HoursCard: View {
    private let values: [Int]
    private let peak: Int?
    @State private var hovered: Int?
    @Environment(\.accessibilityReduceMotion) private var reduceMotion

    public init(hours: [Int]) {
        let values = (0..<24).map { hours.indices.contains($0) ? max(0, hours[$0]) : 0 }
        self.values = values
        let highest = values.max() ?? 0
        peak = highest > 0 ? values.firstIndex(of: highest) : nil
    }

    private var focus: Int? { hovered ?? peak }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.sm) {
            SectionHeader("Your hours", note: "Words by hour, last 90 days")
            Card(padding: Space.md) {
                VStack(alignment: .leading, spacing: Space.sm) {
                    readout
                    HourColumns(values: values, peak: peak, hovered: $hovered)
                }
            }
        }
        .animation(reduceMotion ? nil : .easeOut(duration: 0.15), value: focus)
    }

    /// Label and number on the left, the count for that hour on the right edge.
    /// The pair is the whole story; no caption underneath repeating the unit.
    private var readout: some View {
        HStack(spacing: Space.xs) {
            Text(hovered == nil ? "Peak hour" : "Hour")
                .foregroundStyle(Tok.text2)
            if let focus {
                Text(focus.hourLabel)
                    .foregroundStyle(Tok.text)
                    .contentTransition(.numericText(value: Double(focus)))
            }
            Spacer(minLength: Space.sm)
            Text(focus.map { "\(values[$0].formatted()) words" } ?? "No words yet")
                .foregroundStyle(Tok.text2)
                .contentTransition(.numericText(value: Double(focus.map { values[$0] } ?? 0)))
        }
        .appType(.caption)
        .monospacedDigit()
    }
}

/// Twenty-four columns, eight cells tall, split into three blocks of eight hours.
/// The gap between blocks is the same month gap the 12-month graph uses, so the
/// two charts are one language.
public struct HourColumns: View {
    private let values: [Int]
    private let peak: Int?
    @Binding private var hovered: Int?
    private let rows = 8
    private let cell: CGFloat = 6
    private let gap: CGFloat = 2
    private let blockGap: CGFloat = 8
    private let hoursPerBlock = 8

    public init(values: [Int], peak: Int?, hovered: Binding<Int?>) {
        self.values = values
        self.peak = peak
        _hovered = hovered
    }

    private var pitch: CGFloat { cell + gap }
    private var blockWidth: CGFloat { CGFloat(hoursPerBlock) * pitch - gap }

    private func origin(of hour: Int) -> CGFloat {
        CGFloat(hour / hoursPerBlock) * (blockWidth + blockGap)
    }

    private func hour(at x: CGFloat) -> Int? {
        guard x >= 0 else { return nil }
        let stride = blockWidth + blockGap
        let block = Int(x / stride)
        let offset = x - CGFloat(block) * stride
        guard block < 3, offset < blockWidth else { return nil }
        return block * hoursPerBlock + Int(offset / pitch)
    }

    public var body: some View {
        VStack(alignment: .leading, spacing: Space.xs) {
            grid
            HStack(spacing: blockGap) {
                ForEach(Array(Swift.stride(from: 0, to: 24, by: hoursPerBlock)), id: \.self) { hour in
                    Text(hour.hourLabel)
                        .appType(.caption)
                        .foregroundStyle(Tok.text2)
                        .frame(width: blockWidth, alignment: .leading)
                }
            }
            .accessibilityHidden(true)
        }
    }

    private var grid: some View {
        Canvas { context, _ in
            let maxValue = max(values.max() ?? 0, 1)
            for hour in 0..<min(values.count, 24) {
                let value = values[hour]
                let lit = value == 0
                    ? 0
                    : max(1, Int((Double(value) / Double(maxValue) * Double(rows)).rounded()))
                let tone = hour == hovered ? Ramp.blue[4]
                    : hour == peak ? Ramp.blue[3]
                    : Ramp.blue[2]
                let x = origin(of: hour) + CGFloat(hour % hoursPerBlock) * pitch
                for row in 0..<rows {
                    let rect = CGRect(x: x,
                                      y: CGFloat(rows - 1 - row) * pitch,
                                      width: cell, height: cell)
                    context.fill(Path(rect),
                                 with: .color(row < lit ? tone : Tok.control), style: FillStyle(antialiased: false))
                }
            }
        }
        .frame(width: 3 * blockWidth + 2 * blockGap, height: CGFloat(rows) * pitch - gap)
        .onContinuousHover { phase in
            switch phase {
            case .active(let point):
                let hour = hour(at: point.x)
                if hour != hovered { hovered = hour }
            case .ended:
                hovered = nil
            }
        }
        .accessibilityLabel("Dictation words by hour of day")
    }
}

public extension Int {
    /// 0...23 to "2 PM", or "14" in 24-hour locales.
    var hourLabel: String {
        let date = Calendar.current.date(bySettingHour: self, minute: 0, second: 0,
                                         of: Date()) ?? Date()
        return date.formatted(.dateTime.hour())
    }
}
