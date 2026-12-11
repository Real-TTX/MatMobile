import MatRemoteCore
import SwiftUI

/// How large the numbers in the picture are (`Preferences.perfSize`).
enum PerfSize: String, CaseIterable {
    case off, small, medium, large

    var title: LocalizedStringKey {
        switch self {
        case .off: return "Off"
        case .small: return "Small"
        case .medium: return "Medium"
        case .large: return "Large (with graph)"
        }
    }
}

/// Their corner (`Preferences.perfCorner`).
enum PerfCorner: String, CaseIterable {
    case topLeft = "top-left", topRight = "top-right", bottomLeft = "bottom-left", bottomRight = "bottom-right"

    var title: LocalizedStringKey {
        switch self {
        case .topLeft: return "Top left"
        case .topRight: return "Top right"
        case .bottomLeft: return "Bottom left"
        case .bottomRight: return "Bottom right"
        }
    }

    var alignment: Alignment {
        switch self {
        case .topLeft: return .topLeading
        case .topRight: return .topTrailing
        case .bottomLeft: return .bottomLeading
        case .bottomRight: return .bottomTrailing
        }
    }

    var trailing: Bool { self == .topRight || self == .bottomRight }
    var top: Bool { self == .topLeft || self == .topRight }
}

/// The numbers in the picture, as Matgate's page draws them (`#perf`): small = one line (frames a second, latency), medium = two lines (the
/// frames sent / shown, latency, data rate; the desktop's size, the encoder, what a picture cost), large = the two lines and the last minute as a
/// graph. A SwiftUI layer over the picture, changed once a second – the remote picture is not drawn again for it.
struct PerformanceOverlay: View {
    let model: SessionModel
    let size: PerfSize
    let corner: PerfCorner

    static let fpsColour = Color(red: 0x3e / 255, green: 0xcf / 255, blue: 0x8e / 255)
    static let latencyColour = Color(red: 0xf0 / 255, green: 0xb4 / 255, blue: 0x29 / 255)
    static let rateColour = Color(red: 140 / 255, green: 170 / 255, blue: 1).opacity(0.35)

    var body: some View {
        let text = Self.lines(model.meter.latest, size: size, desktop: model.desktopSize)
        VStack(alignment: corner.trailing ? .trailing : .leading, spacing: 4) {
            Text(verbatim: text)
                .font(.system(size: fontSize, design: .monospaced))
                .multilineTextAlignment(corner.trailing ? .trailing : .leading)
                .fixedSize()
            if size == .large {
                PerformanceGraph(samples: model.meter.samples)
                    .frame(width: 240, height: 64)
                legend
            }
        }
        .foregroundStyle(Color(red: 0xe6 / 255, green: 0xef / 255, blue: 0xe9 / 255))
        .shadow(color: .black.opacity(0.6), radius: 0, x: 0, y: 1)
        .padding(.horizontal, size == .small ? 6 : size == .large ? 8 : 7)
        .padding(.vertical, size == .small ? 2 : size == .large ? 6 : 4)
        .background(Color(red: 11 / 255, green: 15 / 255, blue: 13 / 255).opacity(0.62), in: RoundedRectangle(cornerRadius: 6, style: .continuous))
        .allowsHitTesting(false)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(Text(verbatim: text))
        .accessibilityIdentifier("perfOverlay")
    }

    private var fontSize: CGFloat {
        switch size {
        case .small: return 10
        case .large: return 12
        default: return 11
        }
    }

    private var legend: some View {
        let latest = model.meter.latest
        return HStack(spacing: 10) {
            entry(Self.fpsColour, Text(verbatim: "fps " + (latest.map { "\(Int(($0.sent ?? $0.shown).rounded()))" } ?? "")))
            if model.meter.samples.contains(where: { $0.rttMs != nil }) {
                entry(Self.latencyColour, Text("Latency") + Text(verbatim: latest.flatMap(SessionMeter.latency).map { " " + $0 } ?? ""))
            }
            if model.meter.samples.contains(where: { $0.kbps != nil }) {
                entry(Self.rateColour.opacity(1), Text("Data rate"))
            }
        }
        .font(.system(size: 10))
    }

    private func entry(_ colour: Color, _ label: Text) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 1).fill(colour).frame(width: 10, height: 3)
            label
        }
    }

    /// The text of the numbers ("Messe …" before the first second).
    static func lines(_ sample: SessionMeter.Sample?, size: PerfSize, desktop: PixelSize) -> String {
        guard let sample else { return String(localized: "Measuring…") }
        let shown = Int(sample.shown.rounded())
        let latency = SessionMeter.latency(sample)
        if size == .small {
            return [(sample.sent.map { "\(Int($0.rounded()))" } ?? "\(shown)") + " fps", latency].compactMap { $0 }.joined(separator: "  ")
        }
        let frames = sample.sent.map { "\(Int($0.rounded()))/\(shown) fps" } ?? "\(shown) fps"
        let first = [frames, latency, sample.kbps.map(SessionMeter.rate)].compactMap { $0 }.joined(separator: "  ")
        let second = [
            desktop.isEmpty ? nil : "\(desktop.width)×\(desktop.height)",
            sample.encoder,
            sample.agentMs.map { String(format: "%.1f ms", locale: Locale.current, $0) },
        ].compactMap { $0 }.joined(separator: "  ")
        return second.isEmpty ? first : first + "\n" + second
    }
}

/// The last minute (Matgate's `drawHistory`): the frames a second as a line against the limit, the latency as a second line on its own scale, the
/// data rate as a faint area beneath both; a few faint lines across so an empty minute still reads as a graph.
struct PerformanceGraph: View {
    let samples: [SessionMeter.Sample]

    var body: some View {
        Canvas { context, size in
            let width = size.width, height = size.height
            let top: CGFloat = 2
            let usable = height - top - 1
            for part in [0.0, 0.5, 1.0] {
                context.fill(Path(CGRect(x: 0, y: (top + part * (usable - 1)).rounded(), width: width, height: 1)), with: .color(.gray.opacity(0.18)))
            }
            guard !samples.isEmpty else { return }
            let step = width / CGFloat(SessionMeter.seconds - 1)
            func x(_ index: Int) -> CGFloat { width - CGFloat(samples.count - 1 - index) * step }
            func y(_ value: Double, _ maximum: Double) -> CGFloat { height - 1 - min(1, value / maximum) * usable }

            // the data rate: an area
            let rates = samples.map(\.kbps)
            if let most = rates.compactMap({ $0 }).max(), most > 0 {
                var area = Path()
                var open = false
                for (index, rate) in rates.enumerated() {
                    guard let rate else {
                        if open { area.addLine(to: CGPoint(x: x(index - 1), y: height)); open = false }
                        continue
                    }
                    if !open { area.move(to: CGPoint(x: x(index), y: height)); open = true }
                    area.addLine(to: CGPoint(x: x(index), y: y(rate, most)))
                }
                if open { area.addLine(to: CGPoint(x: x(rates.count - 1), y: height)) }
                context.fill(area, with: .color(PerformanceOverlay.rateColour))
            }

            func line(_ values: [Double?], _ maximum: Double, _ colour: Color) {
                var path = Path()
                var drawing = false
                for (index, value) in values.enumerated() {
                    guard let value else { drawing = false; continue }
                    let point = CGPoint(x: x(index), y: y(value, maximum))
                    if drawing { path.addLine(to: point) } else { path.move(to: point) }
                    drawing = true
                }
                context.stroke(path, with: .color(colour), style: StrokeStyle(lineWidth: 1.5, lineJoin: .round))
            }
            let latencies = samples.map(\.latency)
            line(latencies, max(100, (latencies.compactMap { $0 }.max() ?? 0) * 1.15), PerformanceOverlay.latencyColour)
            let frames = samples.map { $0.sent ?? $0.shown }
            let limit = samples.last?.fpsLimit ?? 0
            line(frames.map { $0 }, max(limit, frames.max() ?? 0, 30), PerformanceOverlay.fpsColour)
        }
        .accessibilityHidden(true)
    }
}
