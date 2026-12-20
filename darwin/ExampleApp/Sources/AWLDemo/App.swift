import SwiftUI
import AOKWaylandDarwin

@main
struct AWLDemoApp: App {
    var body: some Scene {
        WindowGroup {
            DemoView().ignoresSafeArea()
        }
    }
}

/// Presents the native Wayland host in a full-screen AWLView. The socket is in
/// the app's tmp directory; a rootfs whose /tmp is this directory (or a path
/// the app chooses inside the rootfs tree) sets WAYLAND_DISPLAY to it.
struct DemoView: UIViewRepresentable {
    final class Holder {
        var host: AWLHost?
    }

    func makeCoordinator() -> Holder { Holder() }

    func makeUIView(context: Context) -> AWLView {
        let tmp = NSTemporaryDirectory() as NSString
        let socketPath = tmp.appendingPathComponent("aokwl-darwin.sock")
        let host = AWLHost(socketPath: socketPath, width: 1179, height: 2556)
        host?.start()
        context.coordinator.host = host
        let view = AWLView(frame: .zero, host: host)
        view.backgroundColor = .black
        return view
    }

    func updateUIView(_ uiView: AWLView, context: Context) {}
}
