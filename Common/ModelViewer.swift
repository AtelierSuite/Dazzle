import DazzleEngine
import SceneKit
import SwiftUI

struct ModelViewer: View {
    let data: Data?
    let close: () -> Void
    @State private var model: EmbeddedModel?
    @State private var scene: SCNScene?
    @State private var image: CGImage?
    @State private var angle = CGSize.zero
    @State private var origin = CGSize.zero
    @State private var ready = false

    var body: some View {
        #if os(iOS)
        NavigationStack {
            content
                .padding()
                .navigationTitle("Model.View")
                .navigationBarTitleDisplayMode(.inline)
                .navigationBarBackButtonHidden()
                .toolbar {
                    ToolbarItem(placement: .confirmationAction) {
                        Button(role: .confirm, action: close)
                    }
                }
        }
        #else
        VStack {
            content
            Button("Common.OK", action: close).keyboardShortcut(.defaultAction)
        }
        .padding()
        #endif
    }

    @ViewBuilder
    private var content: some View {
        Group {
            if let scene {
                SceneView(scene: scene, options: [.allowsCameraControl, .autoenablesDefaultLighting])
            } else if let model {
                Group {
                    if let image {
                        Image(decorative: image, scale: 1).resizable().scaledToFit()
                    } else { ProgressView() }
                }
                .contentShape(.rect)
                .gesture(DragGesture().onChanged { event in
                    angle = CGSize(width: origin.width + event.translation.width, height: origin.height + event.translation.height)
                }.onEnded { _ in origin = angle })
                .task(id: angle) {
                    let value = angle
                    let pixels = await Task.detached { model.rgba(yaw: value.width / 100, pitch: value.height / 100) }.value
                    guard !Task.isCancelled, let provider = CGDataProvider(data: pixels as CFData) else { return }
                    image = CGImage(width: 400, height: 400, bitsPerComponent: 8, bitsPerPixel: 32, bytesPerRow: 1600,
                                    space: CGColorSpaceCreateDeviceRGB(), bitmapInfo: CGBitmapInfo(rawValue: CGImageAlphaInfo.last.rawValue),
                                    provider: provider, decode: nil, shouldInterpolate: true, intent: .defaultIntent)
                }
            } else if ready { Text("Model.Unavailable") }
            else { ProgressView() }
        }
        .task {
            defer { ready = true }
            guard let data else { return }
            if data.starts(with: [0x50, 0x4b, 3, 4]) {
                let source = SCNSceneSource(data: data, options: [.checkConsistency: true])
                scene = source?.scene(options: [.checkConsistency: true])
            }
            if scene == nil { model = await Task.detached { EmbeddedModel(data) }.value }
        }
    }
}
