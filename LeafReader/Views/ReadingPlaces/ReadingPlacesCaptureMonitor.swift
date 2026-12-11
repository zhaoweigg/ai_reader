import SwiftUI
import UIKit

/// Observes the scene containing the private views. A UIKit curtain is installed
/// synchronously at deactivation, before the system can snapshot the window.
struct ReadingPlacesCaptureMonitor: UIViewRepresentable {
    let session: ReadingPlacesPrivacySession
    let coverColor: UIColor

    func makeUIView(context: Context) -> MonitorView {
        MonitorView(session: session)
    }

    func updateUIView(_ monitor: MonitorView, context: Context) {
        monitor.coverColor = coverColor
    }

    final class MonitorView: UIView {
        private weak var session: ReadingPlacesPrivacySession?
        private weak var snapshotCurtain: UIView?
        private var deactivating = false
        var coverColor: UIColor = .systemBackground

        init(session: ReadingPlacesPrivacySession) {
            self.session = session
            super.init(frame: .zero)
            registerForTraitChanges([UITraitSceneCaptureState.self]) { (view: MonitorView, _: UITraitCollection) in
                view.report()
            }
            let notifications = NotificationCenter.default
            notifications.addObserver(self, selector: #selector(willDeactivate), name: UIScene.willDeactivateNotification, object: nil)
            notifications.addObserver(self, selector: #selector(didActivate), name: UIScene.didActivateNotification, object: nil)
            // Some screens do not report the scene trait. Read only this window's screen.
            notifications.addObserver(self, selector: #selector(screenCaptureChanged), name: UIScreen.capturedDidChangeNotification, object: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func didMoveToWindow() {
            super.didMoveToWindow()
            removeCurtain()
            deactivating = false
            // Attaching the view can happen during a SwiftUI update.
            DispatchQueue.main.async { [weak self] in self?.report() }
        }

        @objc private func willDeactivate(_ notification: Notification) {
            guard let window, notification.object as? UIScene === window.windowScene else { return }
            deactivating = true
            if session?.hasPrivateSurface == true { showCurtain(in: window) }
            report()
        }

        @objc private func didActivate(_ notification: Notification) {
            guard let scene = window?.windowScene, notification.object as? UIScene === scene else { return }
            deactivating = false
            report()
            DispatchQueue.main.async { [weak self] in
                guard let self, !self.deactivating else { return }
                self.report()
                self.removeCurtain()
            }
        }

        @objc private func screenCaptureChanged(_ notification: Notification) {
            guard let screen = window?.windowScene?.screen, notification.object as? UIScreen === screen else { return }
            report()
        }

        private func report() {
            guard let scene = window?.windowScene else {
                session?.observe(sceneActive: false, captured: nil)
                return
            }
            let captured: Bool
            switch traitCollection.sceneCaptureState {
            case .active: captured = true
            case .inactive: captured = false
            case .unspecified: captured = scene.screen.isCaptured
            @unknown default: captured = true
            }
            session?.observe(sceneActive: !deactivating && scene.activationState == .foregroundActive, captured: captured)
        }

        private func showCurtain(in window: UIWindow) {
            guard snapshotCurtain == nil else { return }
            let curtain = UIView(frame: window.bounds)
            curtain.backgroundColor = coverColor
            curtain.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            curtain.isUserInteractionEnabled = false
            curtain.accessibilityElementsHidden = true
            window.addSubview(curtain)
            snapshotCurtain = curtain
        }

        private func removeCurtain() {
            snapshotCurtain?.removeFromSuperview()
            snapshotCurtain = nil
        }
    }
}
