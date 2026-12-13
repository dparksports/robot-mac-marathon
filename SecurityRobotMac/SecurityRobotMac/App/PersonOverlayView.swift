import SwiftUI

/// Draws person bounding boxes over the live preview. Vision reports
/// normalized rects with origin bottom-left; the preview layer aspect-fills
/// the view, so the mapping scales the video size up to fill and centers it.
struct PersonOverlayView: View {
    let boxes: [CGRect]
    /// Pixel dimensions of the delivered video frames (from the pipeline).
    let videoSize: CGSize

    var body: some View {
        GeometryReader { geometry in
            Canvas { context, size in
                guard videoSize.width > 0, videoSize.height > 0 else { return }
                let scale = max(size.width / videoSize.width, size.height / videoSize.height)
                let offsetX = (size.width - videoSize.width * scale) / 2
                let offsetY = (size.height - videoSize.height * scale) / 2

                for box in boxes {
                    let x = offsetX + box.minX * videoSize.width * scale
                    let y = offsetY + (1 - box.maxY) * videoSize.height * scale
                    let width = box.width * videoSize.width * scale
                    let height = box.height * videoSize.height * scale
                    let rect = CGRect(x: x, y: y, width: width, height: height)
                    context.stroke(Path(roundedRect: rect.insetBy(dx: -2, dy: -2), cornerRadius: 6),
                                   with: .color(.green.opacity(0.9)), lineWidth: 2)
                }
            }
        }
        .allowsHitTesting(false)
    }
}
