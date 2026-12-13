import AVFoundation
import AVKit
import SwiftUI
import UIKit

struct CameraPreview: UIViewRepresentable {
    let camera: CameraController
    let redMode: Bool
    let onShutterEvent: () -> Void

    func makeUIView(context: Context) -> PreviewUIView {
        PreviewUIView(previewLayer: camera.previewLayer)
    }

    func updateUIView(_ view: PreviewUIView, context: Context) {
        view.redMode = redMode
        view.onShutterEvent = onShutterEvent
    }
}

final class PreviewUIView: UIView {
    private let previewLayer: AVCaptureVideoPreviewLayer
    /// Multiplying by pure red drops the green and blue channels, so the preview is red-only at night.
    private let redLayer = CALayer()

    var redMode = false {
        didSet { redLayer.isHidden = !redMode }
    }

    /// Volume buttons and the Camera Control button.
    var onShutterEvent: (() -> Void)?

    init(previewLayer: AVCaptureVideoPreviewLayer) {
        self.previewLayer = previewLayer
        super.init(frame: .zero)
        backgroundColor = .black
        layer.addSublayer(previewLayer)
        redLayer.backgroundColor = UIColor.red.cgColor
        redLayer.compositingFilter = "multiplyBlendMode"
        redLayer.isHidden = true
        layer.addSublayer(redLayer)

        if #available(iOS 17.2, *) {
            let interaction = AVCaptureEventInteraction { [weak self] event in
                if event.phase == .ended { self?.onShutterEvent?() }
            }
            addInteraction(interaction)
        }
    }

    required init?(coder: NSCoder) {
        fatalError("init(coder:) has not been implemented")
    }

    override func layoutSubviews() {
        super.layoutSubviews()
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        previewLayer.frame = bounds
        redLayer.frame = bounds
        CATransaction.commit()
    }
}

/// Reports when a finger goes down and comes back up, which SwiftUI's long-press gesture doesn't
/// do reliably (it ends as soon as the hold is recognised). `cancelled` is true when iOS took the
/// touch away (an alert, a system gesture) rather than the finger lifting.
struct PressTracker: UIViewRepresentable {
    let onChange: (_ pressed: Bool, _ cancelled: Bool) -> Void

    func makeUIView(context: Context) -> UIView {
        let view = UIView()
        view.backgroundColor = .clear
        let recognizer = UILongPressGestureRecognizer(target: context.coordinator,
                                                      action: #selector(Coordinator.handle(_:)))
        recognizer.minimumPressDuration = 0
        recognizer.allowableMovement = .greatestFiniteMagnitude
        view.addGestureRecognizer(recognizer)
        return view
    }

    func updateUIView(_ view: UIView, context: Context) {
        context.coordinator.onChange = onChange
    }

    func makeCoordinator() -> Coordinator {
        Coordinator(onChange: onChange)
    }

    final class Coordinator: NSObject {
        var onChange: (Bool, Bool) -> Void

        init(onChange: @escaping (Bool, Bool) -> Void) {
            self.onChange = onChange
        }

        @objc func handle(_ recognizer: UILongPressGestureRecognizer) {
            switch recognizer.state {
            case .began:
                onChange(true, false)
            case .ended:
                // Sliding off the button before lifting cancels it, like any iOS button.
                if let view = recognizer.view,
                   !view.bounds.insetBy(dx: -24, dy: -24).contains(recognizer.location(in: view)) {
                    onChange(false, true)
                } else {
                    onChange(false, false)
                }
            case .cancelled, .failed:
                onChange(false, true)
            default:
                break
            }
        }
    }
}
