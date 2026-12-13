import SwiftUI

/// Horizontal sound-level meter with a threshold marker. Maps the -60...0
/// dBFS range to 0...1; the fill turns red past the trigger threshold.
struct SoundMeterView: View {
    let db: Double
    let threshold: Double

    private static let floor: Double = -60

    private var level: Double {
        guard db.isFinite else { return 0 }
        return min(max((db - Self.floor) / -Self.floor, 0), 1)
    }

    private var thresholdPosition: Double {
        min(max((threshold - Self.floor) / -Self.floor, 0), 1)
    }

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width
            ZStack(alignment: .leading) {
                Capsule()
                    .fill(Color.gray.opacity(0.25))
                Capsule()
                    .fill(level > (1 - thresholdPosition + 0.001) ? Color.red : Color.green)
                    .frame(width: width * level)
                Rectangle()
                    .fill(Color.orange)
                    .frame(width: 2)
                    .offset(x: width * thresholdPosition)
            }
        }
        .frame(height: 8)
    }
}
