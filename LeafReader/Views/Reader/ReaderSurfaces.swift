import SwiftUI
import WebKit
import PDFKit
import UIKit.UIGestureRecognizerSubclass

extension ReaderModel {
    /// The selection palette's view of this model. Every closure holds the model
    /// weakly; a surface drops the hooks when it is dismantled.
    var selectionHooks: ReaderSelectionHooks {
        if isPreview {
            return ReaderSelectionHooks(
                theme: { [weak self] in self?.preferences?.theme ?? .day },
                context: { [weak self] in self?.selectedReadingContext() })
        }
        return ReaderSelectionHooks(
            theme: { [weak self] in self?.preferences?.theme ?? .day },
            context: { [weak self] in self?.selectedReadingContext() },
            action: { [weak self] intent, snapshot in self?.askAboutSelection(intent, context: snapshot) },
            annotation: { [weak self] in self?.selectedAnnotationSelection() },
            annotate: { [weak self] intent, snapshot in self?.annotateSelection(intent, selection: snapshot) },
            listeningPosition: { [weak self] in self?.listeningSelectionPosition() },
            listen: { [weak self] locator in self?.listeningRequest = ReaderListeningRequest(locator: locator) },
            earlierMentions: { [weak self] term, location in self?.openEarlierMentions(term: term, location: location) })
    }
}

/// UIKit's tap recognizer tolerates far more finger movement than a scroll
/// needs to begin, and the reader's recognizers run alongside the native
/// scroll views instead of being cancelled by them. A short slow pull (20-40
/// points) therefore used to end in a tap that opened the controls, which the
/// settled scroll then hid again. Once the finger has moved as far as a scroll
/// takes to start, this is no tap.
@MainActor final class ReaderTapRecognizer: UITapGestureRecognizer {
    private var gate = TapMovementGate()
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesBegan(touches, with: event)
        if let touch = touches.first { gate.begin(at: touch.location(in: nil), timestamp: touch.timestamp) }
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        super.touchesMoved(touches, with: event)
        guard let point = touches.first?.location(in: nil), gate.scrolled(to: point), state == .possible else { return }
        state = .failed
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        // Native selection can finish before the delayed reader tap fires.
        // Reject its long press from the touch itself, without relying on a
        // selection menu's transient state or suppressing the next short tap.
        if let touch = touches.first, state == .possible, gate.isLongPress(endingAt: touch.timestamp) {
            state = .failed
            return
        }
        super.touchesEnded(touches, with: event)
    }
}

/// Where a touch landed and whether it has since moved as far as a scroll
/// takes to begin. The start is replaced by the next touch-down, never cleared.
struct TapMovementGate {
    static let allowedMovement: CGFloat = 10
    static let selectionDuration: TimeInterval = 0.45
    private var start: CGPoint?
    private var beganAt: TimeInterval?
    mutating func begin(at point: CGPoint, timestamp: TimeInterval? = nil) { start = point; beganAt = timestamp }
    mutating func scrolled(to point: CGPoint) -> Bool {
        guard let start else { return false }
        return hypot(point.x - start.x, point.y - start.y) > Self.allowedMovement
    }
    func isLongPress(endingAt timestamp: TimeInterval) -> Bool {
        guard let beganAt else { return false }
        return timestamp - beganAt >= Self.selectionDuration
    }
}

@MainActor private func installReaderGestures(on view: UIView, target: NSObject, delegate: UIGestureRecognizerDelegate, tap action: Selector, pan panAction: Selector) {
    let tap = ReaderTapRecognizer(target: target, action: action)
    let doubleTap = ReaderTapRecognizer()
    doubleTap.numberOfTapsRequired = 2
    tap.require(toFail: doubleTap)
    let pan = UIPanGestureRecognizer(target: target, action: panAction)
    for gesture: UIGestureRecognizer in [tap, doubleTap, pan] {
        gesture.cancelsTouchesInView = false
        gesture.delegate = delegate
        view.addGestureRecognizer(gesture)
    }
    ReaderScrollDiagnostics.shared.observe(view)
}

@MainActor private final class ReaderScrollTouch {
    private weak var stoppingTouch: UITouch?
    private var stoppingTimestamp: TimeInterval = -1
    private var observations: [ObjectIdentifier: NSKeyValueObservation] = [:]
    private var lastCoast: [ObjectIdentifier: TimeInterval] = [:]

    /// UIKit halts a coasting scroll view as soon as a finger lands on it, so
    /// by the time a tap recognizer asks, a slow slide no longer reports
    /// deceleration. Remember when each viewport last moved without a finger.
    private func watch(_ scroll: UIScrollView) {
        let id = ObjectIdentifier(scroll)
        guard observations[id] == nil else { return }
        observations[id] = scroll.observe(\.contentOffset, options: [.old, .new]) { [weak self] scroll, change in
            guard change.oldValue != change.newValue else { return }
            MainActor.assumeIsolated {
                guard !scroll.isTracking else { return }
                self?.lastCoast[id] = CACurrentMediaTime()
            }
        }
    }

    func accepts(_ touch: UITouch, in view: UIView?) -> Bool {
        // Both reader tap recognizers receive the same touch. Stopping the first
        // must not make the second mistake that touch for a stationary tap.
        if stoppingTouch === touch, stoppingTimestamp == touch.timestamp { return false }
        var moving: [UIScrollView] = [], all: [UIScrollView] = []
        func visit(_ view: UIView) {
            if let scroll = view as? UIScrollView {
                all.append(scroll)
                watch(scroll)
                var active = scroll.isDecelerating || scroll.isDragging
                if #available(iOS 17.4, *) { active = active || scroll.isScrollAnimating }
                // A slide this touch just halted still counts as motion. The touch
                // is stamped at touch-down, so coast frames drawn before it was
                // delivered can be slightly newer; only a bogus stamp is far off.
                if let coast = lastCoast[ObjectIdentifier(scroll)], (-1..<0.15).contains(touch.timestamp - coast) { active = true }
                if active { moving.append(scroll) }
            }
            view.subviews.forEach(visit)
        }
        if let view { visit(view) }
        let coastAge = { (scroll: UIScrollView) in self.lastCoast[ObjectIdentifier(scroll)].map { touch.timestamp - $0 } }
        #if DEBUG
        ReaderScrollTouchTrace.record(all, accepted: moving.isEmpty, at: touch.timestamp, coastAge: coastAge)
        #endif
        ReaderScrollDiagnostics.shared.touch(touch, scrolls: all, moving: moving, coastAge: coastAge)
        guard !moving.isEmpty else { return true }
        stoppingTouch = touch; stoppingTimestamp = touch.timestamp
        // A drift after lift-off still reports isDragging until it settles, and
        // on a device UIKit does not always halt it for the new touch. Leave
        // only a page that a finger is actually dragging right now.
        for scroll in moving where scroll.isDecelerating || !scroll.isDragging {
            // Explicitly stop the native scroller, including a slow animated
            // offset change. Rejecting the reader tap alone only hides chrome;
            // it does not cancel motion in WebKit's nested scroll views.
            if #available(iOS 17.4, *) { scroll.stopScrollingAndZooming() }
            else { scroll.setContentOffset(scroll.contentOffset, animated: false) }
        }
        ReaderScrollDiagnostics.shared.afterStop(moving)
        // The slide is over; the next stationary touch is an ordinary tap.
        for scroll in moving { lastCoast[ObjectIdentifier(scroll)] = nil }
        return false
    }
}

struct WebBookSurface: UIViewRepresentable {
    @ObservedObject var model: ReaderModel
    let url: URL
    let preferences: ReaderPreferences
    var onReaderTap: (() -> Bool)? = nil
    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeUIView(context: Context) -> WKWebView {
        context.coordinator.onReaderTap = onReaderTap
        let configuration = WKWebViewConfiguration()
        configuration.websiteDataStore = .nonPersistent()
        configuration.userContentController.add(context.coordinator, name: "leaf")
        guard let assets = Bundle.main.url(forResource: "Reader", withExtension: nil), let format = model.book?.format else { return WKWebView() }
        configuration.setURLSchemeHandler(ReaderAssetHandler(bookURL: url, format: format, assets: assets), forURLScheme: "leaf-reader")
        configuration.preferences.javaScriptCanOpenWindowsAutomatically = false
        let view = ReaderWebView(frame: .zero, configuration: configuration)
        view.selectionHooks = model.selectionHooks
        view.prepareSelection = { [weak model] in await model?.refreshSelectedWebContext() }
        view.isOpaque = false
        view.backgroundColor = UIColor(preferences.theme.background)
        view.clipsToBounds = true
        view.scrollView.contentInsetAdjustmentBehavior = .never
        view.scrollView.isScrollEnabled = false
        view.scrollView.delegate = context.coordinator
        view.navigationDelegate = context.coordinator
        installReaderGestures(on: view, target: context.coordinator, delegate: context.coordinator, tap: #selector(Coordinator.tapped(_:)), pan: #selector(Coordinator.panned(_:)))
        view.accessibilityIdentifier = "bookWebView"
        view.isInspectable = true
        model.webView = view
        model.preferences = preferences
        view.load(URLRequest(url: URL(string: "leaf-reader://reader/index.html")!))
        return view
    }
    func updateUIView(_ view: WKWebView, context: Context) {
        context.coordinator.onReaderTap = onReaderTap
        view.backgroundColor = UIColor(preferences.theme.background)
        // Deferring avoids publishing into SwiftUI while it is rendering the representable.
        if model.preferences != preferences { Task { @MainActor in model.applyPreferences(preferences) } }
    }
    static func dismantleUIView(_ view: WKWebView, coordinator: Coordinator) {
        view.configuration.userContentController.removeScriptMessageHandler(forName: "leaf")
        view.navigationDelegate = nil
        view.scrollView.delegate = nil
        coordinator.onReaderTap = nil
        (view as? ReaderWebView)?.selectionHooks = ReaderSelectionHooks()
        (view as? ReaderWebView)?.prepareSelection = nil
        if coordinator.model.webView === view { coordinator.model.webView = nil }
        view.stopLoading()
        view.evaluateJavaScript("window.Leaf?.close()") { [weak view] _, _ in
            view?.loadHTMLString("", baseURL: nil)
        }
    }
    @MainActor final class Coordinator: NSObject, WKScriptMessageHandler, WKNavigationDelegate, UIScrollViewDelegate, UIGestureRecognizerDelegate {
        let model: ReaderModel
        var onReaderTap: (() -> Bool)?
        private let scrollTouch = ReaderScrollTouch()
        init(_ model: ReaderModel) { self.model = model }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            !(gestureRecognizer is UITapGestureRecognizer) || scrollTouch.accepts(touch, in: gestureRecognizer.view)
        }
        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            guard let view = gesture.view as? WKWebView, model.isReady else { return }
            let point = gesture.location(in: view)
            ReaderScrollDiagnostics.shared.note("tapAction", ["state": gesture.state.rawValue, "x": point.x, "y": point.y,
                                                              "selecting": (view as? ReaderWebView)?.isHandlingNativeSelectionGesture ?? false])
            // WebKit's completed long press can also finish the reader's tap.
            // Keep native selection and handle adjustments out of reader chrome.
            if let view = view as? ReaderWebView, view.isHandlingNativeSelectionGesture { return }
            let payload = ["x": point.x / max(1, view.bounds.width), "y": point.y / max(1, view.bounds.height)]
            view.evaluateJavaScript("window.Leaf.allowsReaderTap()") { [weak self, weak view] allowed, _ in
                ReaderScrollDiagnostics.shared.note("tapAllowed", ["allowed": allowed as? Bool ?? false])
                guard let self, let view, self.model.webView === view, allowed as? Bool == true else { return }
                if let view = view as? ReaderWebView, view.isHandlingNativeSelectionGesture { return }
                if self.onReaderTap?() == true { return }
                self.model.evaluate("tap", payload)
            }
        }
        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            if gesture.state != .changed {
                let shift = gesture.translation(in: gesture.view)
                ReaderScrollDiagnostics.shared.note("panAction", ["state": gesture.state.rawValue, "dx": shift.x, "dy": shift.y])
            }
            if gesture.state == .began { model.hideControls() }
        }
        func scrollViewDidScroll(_ scrollView: UIScrollView) {
            // Foliate scrolls its own document. WebKit's focus restoration after
            // dismissing a sheet must not scroll the outer reader surface.
            if scrollView.contentOffset != .zero { scrollView.setContentOffset(.zero, animated: false) }
        }
        func userContentController(_ userContentController: WKUserContentController, didReceive message: WKScriptMessage) {
            guard message.webView === model.webView, message.frameInfo.isMainFrame, let body = message.body as? [String: Any] else { return }
            let previousSelection = model.selectedReadingContext()
            model.receive(body)
            if body["type"] as? String == "selection", previousSelection != model.selectedReadingContext() {
                (message.webView as? ReaderWebView)?.selectionDidChange()
            }
        }
        func webView(_ webView: WKWebView, decidePolicyFor navigationAction: WKNavigationAction, decisionHandler: @escaping (WKNavigationActionPolicy) -> Void) {
            let url = navigationAction.request.url
            let allowed = url?.scheme == "leaf-reader" || url?.scheme == "blob" || url?.absoluteString == "about:blank"
            decisionHandler(allowed ? .allow : .cancel)
        }
        func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
            if model.webView === webView { model.error = error.localizedDescription }
        }
        func webViewWebContentProcessDidTerminate(_ webView: WKWebView) { model.webProcessTerminated(webView) }
    }
}

struct PDFBookSurface: UIViewRepresentable {
    @ObservedObject var model: ReaderModel
    let url: URL
    let theme: ReadingTheme
    var onReaderTap: (() -> Bool)? = nil
    var portionStopPage: Int? = nil
    var returnPillFrame: CGRect? = nil
    func makeCoordinator() -> Coordinator { Coordinator(model) }
    func makeUIView(context: Context) -> PDFView {
        context.coordinator.onReaderTap = onReaderTap
        let view = ReaderPDFView()
        view.selectionHooks = model.selectionHooks
        view.autoScales = true
        view.displayMode = .singlePageContinuous
        view.displayDirection = .vertical
        view.backgroundColor = UIColor(theme.background)
        view.accessibilityIdentifier = "bookPDFView"
        context.coordinator.observe(view)
        installReaderGestures(on: view, target: context.coordinator, delegate: context.coordinator, tap: #selector(Coordinator.tapped(_:)), pan: #selector(Coordinator.panned(_:)))
        context.coordinator.open(url, in: view)
        return view
    }
    func updateUIView(_ view: PDFView, context: Context) {
        context.coordinator.onReaderTap = onReaderTap
        view.backgroundColor = UIColor(theme.background)
        (view as? ReaderPDFView)?.setPortionCue(page: portionStopPage, theme: theme, returnPillFrame: returnPillFrame)
    }
    static func dismantleUIView(_ view: PDFView, coordinator: Coordinator) {
        coordinator.openTask?.cancel()
        coordinator.onReaderTap = nil
        (view as? ReaderPDFView)?.selectionHooks = ReaderSelectionHooks()
        (view as? ReaderPDFView)?.afterInitialLayout = nil
        (view as? ReaderPDFView)?.moveForReader = nil
        (view as? ReaderPDFView)?.stopReadingPictures()
        view.document = nil
        if coordinator.model.pdfView === view { coordinator.model.pdfView = nil }
    }
    @MainActor final class Coordinator: NSObject, UIGestureRecognizerDelegate {
        let model: ReaderModel
        var onReaderTap: (() -> Bool)?
        var openTask: Task<Void, Never>?
        var token: NSObjectProtocol?
        private var annotationTokens: [NSObjectProtocol] = []
        private let scrollTouch = ReaderScrollTouch()
        init(_ model: ReaderModel) { self.model = model; super.init() }
        func open(_ url: URL, in view: PDFView) {
            // A PDF can become ready synchronously. Publish that state after SwiftUI
            // has installed the surface and the reader's readiness observers.
            openTask = Task { @MainActor [weak self, weak view] in
                await PDFPictureCheck.shared.answer()
                guard !Task.isCancelled, let self, let view else { return }
                self.model.configurePDF(view, url: url)
            }
        }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
        func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
            !(gestureRecognizer is UITapGestureRecognizer) || scrollTouch.accepts(touch, in: gestureRecognizer.view)
        }
        @objc func tapped(_ gesture: UITapGestureRecognizer) {
            // PDFKit can briefly clear currentSelection as its native long press
            // finishes. That interaction must never become an edge-page tap.
            if let view = gesture.view as? ReaderPDFView, view.isHandlingNativeSelectionGesture {
                #if DEBUG
                readerSelectionMenuTrace("pdfReaderTapSuppressed", source: view)
                #endif
                return
            }
            if onReaderTap?() == true { return }
            guard let view = gesture.view as? PDFView, view.currentSelection?.string?.isEmpty != false else { return }
            #if DEBUG
            readerSelectionMenuTrace("pdfReaderTap", source: view)
            #endif
            let point = gesture.location(in: view)
            if let page = view.page(for: point, nearest: false), let annotation = page.annotation(at: view.convert(point, to: page)) {
                model.openPDFAnnotation(annotation)
                return
            }
            let fraction = point.x / max(1, view.bounds.width)
            if fraction < 0.3 { model.send("previous") }
            else if fraction > 0.7 { model.send("next") }
            else { model.toggleControls() }
        }
        @objc func panned(_ gesture: UIPanGestureRecognizer) {
            if gesture.state == .began { model.hideControls() }
        }
        func observe(_ view: PDFView) {
            token = NotificationCenter.default.addObserver(forName: .PDFViewPageChanged, object: view, queue: .main) { [weak self, weak view] _ in
                let duringLayout = MainActor.assumeIsolated { (view as? ReaderPDFView)?.isChangingPDFLayout == true }
                Task { @MainActor in
                    guard let self, let view, self.model.pdfView === view else { return }
                    self.model.pdfPageChanged(countsAsReading: !duringLayout)
                    (view as? ReaderPDFView)?.positionPortionCue()
                }
            }
            for name: Notification.Name in [.PDFViewVisiblePagesChanged, .PDFViewScaleChanged] {
                annotationTokens.append(NotificationCenter.default.addObserver(forName: name, object: view, queue: .main) { [weak self, weak view] _ in
                    Task { @MainActor [weak self, weak view] in
                        guard let self, let view, self.model.pdfView === view else { return }
                        self.model.synchronizeAnnotations()
                        (view as? ReaderPDFView)?.positionPortionCue()
                        (view as? ReaderPDFView)?.readPictures()
                    }
                })
            }
        }
        deinit {
            if let token { NotificationCenter.default.removeObserver(token) }
            for observer in annotationTokens { NotificationCenter.default.removeObserver(observer) }
        }
    }
}
