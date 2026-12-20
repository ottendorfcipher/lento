import LentoKit
import SwiftUI

/// Track overview. Click to jump; drag across to select and switch on a loop.
struct WaveformView: View {
    let session: PracticeSession
    @State private var dragSpan: (Double, Double)?

    var body: some View {
        GeometryReader { geo in
            let size = geo.size
            ZStack(alignment: .topLeading) {
                loopShade(size: size)
                WaveBars(peaks: session.peaks, color: Theme.faint)
                WaveBars(peaks: session.peaks, color: Theme.text.opacity(0.85))
                    .mask(alignment: .leading) {
                        Rectangle().frame(width: size.width * fraction(session.position))
                    }
                BarLines(frames: session.barLines, total: Double(session.frameCount))
                markerLines(size: size)
                Rectangle()
                    .fill(Theme.accent)
                    .frame(width: 2, height: size.height)
                    .offset(x: size.width * fraction(session.position) - 1)
            }
            .contentShape(Rectangle())
            .gesture(scrub(width: size.width))
        }
        .frame(height: 170)
        .padding(.vertical, 6)
        .background(Theme.panel, in: RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(Theme.hairline))
    }

    private func fraction(_ frame: Int64) -> CGFloat {
        guard session.frameCount > 0 else { return 0 }
        return CGFloat(Double(frame) / Double(session.frameCount))
    }

    @ViewBuilder
    private func loopShade(size: CGSize) -> some View {
        let span: (Double, Double)? = dragSpan ?? {
            guard let a = session.settings.loopStart, let b = session.settings.loopEnd, a < b else { return nil }
            return (Double(fraction(a)), Double(fraction(b)))
        }()
        if let (a, b) = span {
            let on = dragSpan != nil || session.settings.loopEnabled
            let color = on ? Theme.accent : Theme.secondary
            Rectangle()
                .fill(color.opacity(on ? 0.14 : 0.08))
                .overlay(alignment: .leading) { Rectangle().fill(color).frame(width: 1) }
                .overlay(alignment: .trailing) { Rectangle().fill(color).frame(width: 1) }
                .frame(width: max(1, size.width * CGFloat(b - a)), height: size.height)
                .offset(x: size.width * CGFloat(a))
        }
    }

    private func markerLines(size: CGSize) -> some View {
        ForEach(session.settings.markers) { marker in
            let x = size.width * fraction(marker.frame)
            ZStack(alignment: .topLeading) {
                Rectangle().fill(Theme.secondary.opacity(0.7)).frame(width: 1, height: size.height)
                Text(marker.name)
                    .font(Theme.font(10, .semibold))
                    .foregroundStyle(Theme.text)
                    .padding(.horizontal, 4)
                    .background(Theme.background.opacity(0.8), in: RoundedRectangle(cornerRadius: 3))
                    .offset(x: 3, y: 2)
                    .fixedSize()
            }
            .offset(x: x)
            .allowsHitTesting(false)
        }
    }

    private func scrub(width: CGFloat) -> some Gesture {
        DragGesture(minimumDistance: 0)
            .onChanged { drag in
                guard abs(drag.translation.width) > 4 else { return }
                let a = Double(max(0, min(drag.startLocation.x, drag.location.x)) / width)
                let b = Double(min(width, max(drag.startLocation.x, drag.location.x)) / width)
                dragSpan = (a, min(1, b))
            }
            .onEnded { drag in
                let total = Double(session.frameCount)
                if let (a, b) = dragSpan {
                    session.setLoop(from: Int64(a * total), to: Int64(b * total))
                } else {
                    session.seek(to: Int64(Double(max(0, min(drag.location.x, width)) / width) * total))
                }
                dragSpan = nil
            }
    }
}

/// Vertical bars, one per two points of width, each the loudest peak in its column.
struct WaveBars: View, Equatable {
    let peaks: [Float]
    let color: Color

    var body: some View {
        Canvas { context, size in
            guard !peaks.isEmpty else { return }
            let step: CGFloat = 2
            let columns = max(1, Int(size.width / step))
            let mid = size.height / 2
            var path = Path()
            for col in 0..<columns {
                let lo = col * peaks.count / columns
                let hi = max(lo + 1, (col + 1) * peaks.count / columns)
                let level = CGFloat(peaks[lo..<min(hi, peaks.count)].max() ?? 0)
                let h = max(1, level * (size.height - 8) / 2)
                path.addRect(CGRect(x: CGFloat(col) * step, y: mid - h, width: step - 0.6, height: h * 2))
            }
            context.fill(path, with: .color(color))
        }
    }
}
