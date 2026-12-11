import SwiftUI
import UIKit

/// A native boundary around the map's content and recognizers. SwiftUI can
/// accept a pan from outside a clipped shape when hosted in a scroll view.
struct ReadingMapTouchHost<Content: View>: UIViewControllerRepresentable {
    let content: Content

    init(@ViewBuilder content: () -> Content) {
        self.content = content()
    }

    func makeUIViewController(context: Context) -> Controller {
        Controller(content: content)
    }

    func updateUIViewController(_ controller: Controller, context: Context) {
        controller.host.rootView = content
    }

    final class Controller: UIViewController {
        let host: UIHostingController<Content>

        init(content: Content) {
            host = UIHostingController(rootView: content)
            super.init(nibName: nil, bundle: nil)
        }

        required init?(coder: NSCoder) { nil }

        override func loadView() {
            let region = ReadingMapHitView()
            view = region
            addChild(host)
            host.safeAreaRegions = []
            host.view.backgroundColor = .clear
            host.view.frame = region.bounds
            host.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            region.addSubview(host.view)
            host.didMove(toParent: self)
        }
    }
}

final class ReadingMapHitView: UIView {
    static let cornerRadius: CGFloat = 20

    override func point(inside point: CGPoint, with event: UIEvent?) -> Bool {
        guard super.point(inside: point, with: event) else { return false }
        return CGPath(roundedRect: bounds, cornerWidth: Self.cornerRadius, cornerHeight: Self.cornerRadius,
                      transform: nil).contains(point)
    }
}
