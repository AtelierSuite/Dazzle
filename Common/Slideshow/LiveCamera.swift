import AVFoundation
import SwiftUI

private final class CameraSource: @unchecked Sendable {
    let session = AVCaptureSession()
    private let queue = DispatchQueue(label: "Dazzle.LiveCamera")

    func start() {
        queue.async { [self] in
            if session.inputs.isEmpty {
                #if os(iOS)
                let camera = AVCaptureDevice.default(.builtInWideAngleCamera, for: .video, position: .front)
                #else
                let camera = AVCaptureDevice.default(for: .video)
                #endif
                guard let camera, let input = try? AVCaptureDeviceInput(device: camera), session.canAddInput(input) else { return }
                session.addInput(input)
            }
            session.startRunning()
        }
    }

    func stop() {
        queue.async { [self] in session.stopRunning() }
    }
}

#if os(iOS)
private struct CameraPreview: UIViewRepresentable {
    let session: AVCaptureSession
    final class Preview: UIView {
        override class var layerClass: AnyClass { AVCaptureVideoPreviewLayer.self }
    }
    func makeUIView(context: Context) -> Preview {
        let view = Preview()
        let layer = view.layer as? AVCaptureVideoPreviewLayer
        layer?.session = session
        layer?.videoGravity = .resizeAspectFill
        return view
    }
    func updateUIView(_ view: Preview, context: Context) {}
}
#else
private struct CameraPreview: NSViewRepresentable {
    let session: AVCaptureSession
    func makeNSView(context: Context) -> NSView {
        let view = NSView()
        let preview = AVCaptureVideoPreviewLayer(session: session)
        preview.videoGravity = .resizeAspectFill
        view.layer = preview
        view.wantsLayer = true
        return view
    }
    func updateNSView(_ view: NSView, context: Context) {}
}
#endif

struct LiveCamera: View {
    @State private var source = CameraSource()
    @State private var denied = false

    var body: some View {
        Group {
            if denied { Image(systemName: "video.slash").foregroundStyle(.white) }
            else { CameraPreview(session: source.session) }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.black)
        .clipShape(.rect(cornerRadius: 12))
        .task {
            let allowed = await AVCaptureDevice.requestAccess(for: .video)
            guard !Task.isCancelled else { return }
            if allowed { source.start() } else { denied = true }
        }
        .onDisappear { source.stop() }
    }
}
