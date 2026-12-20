import SwiftUI

/// A thin custom slider. The track fills from `origin` (e.g. 100% speed, 0 cents) toward the
/// value, in amber when the value is away from the origin. Double-click returns to the origin.
struct LentoSlider: View {
    let value: Double
    let range: ClosedRange<Double>
    var origin: Double
    var step: Double = 0.01
    let onChange: (Double) -> Void

    private let thumb: CGFloat = 14

    var body: some View {
        GeometryReader { geo in
            let width = max(1, geo.size.width - thumb)
            let x = position(of: value, width: width)
            let ox = position(of: origin, width: width)
            let off = abs(value - origin) > step / 2
            ZStack(alignment: .leading) {
                Capsule().fill(Theme.hairline).frame(height: 3)
                    .padding(.horizontal, thumb / 2)
                Rectangle()
                    .fill(off ? Theme.accent : Theme.secondary)
                    .frame(width: abs(x - ox), height: 3)
                    .offset(x: min(x, ox) + thumb / 2)
                Rectangle().fill(Theme.faint).frame(width: 1, height: 9)
                    .offset(x: ox + thumb / 2)
                Circle()
                    .fill(Theme.text)
                    .frame(width: thumb, height: thumb)
                    .shadow(color: .black.opacity(0.4), radius: 2, y: 1)
                    .offset(x: x)
            }
            .frame(maxHeight: .infinity)
            .contentShape(Rectangle())
            .gesture(
                DragGesture(minimumDistance: 0).onChanged { drag in
                    onChange(valueAt(drag.location.x - thumb / 2, width: width))
                }
            )
            .simultaneousGesture(TapGesture(count: 2).onEnded { onChange(origin) })
        }
        .frame(height: 22)
    }

    private func position(of v: Double, width: CGFloat) -> CGFloat {
        let t = (min(max(v, range.lowerBound), range.upperBound) - range.lowerBound) / (range.upperBound - range.lowerBound)
        return CGFloat(t) * width
    }

    private func valueAt(_ x: CGFloat, width: CGFloat) -> Double {
        let t = Double(min(max(0, x / width), 1))
        let raw = range.lowerBound + t * (range.upperBound - range.lowerBound)
        return (raw / step).rounded() * step
    }
}
