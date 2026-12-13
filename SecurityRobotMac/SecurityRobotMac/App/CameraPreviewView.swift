import AVFoundation
import SwiftUI

/// Live preview backed by AVCaptureVideoPreviewLayer (port of the iPad
/// `CameraPreviewView` to NSView). The preview layer is created explicitly
/// and assigned as the view's backing layer — relying on `makeBackingLayer()`
/// creates it lazily, which is too late for callers that touch `layer`.
struct CameraPreviewView: NSViewRepresentable {
    let session: AVCaptureSession

    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        view.wantsLayer = true
        let previewLayer = AVCaptureVideoPreviewLayer()
        previewLayer.session = session
        previewLayer.videoGravity = .resizeAspectFill
        view.layer = previewLayer
        return view
    }

    func updateNSView(_ nsView: NSView, context: Context) {}
}
