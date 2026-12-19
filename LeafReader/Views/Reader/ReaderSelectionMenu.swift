import UIKit
import UIKit.UIGestureRecognizerSubclass
import WebKit
import PDFKit

enum ReaderSelectionIntent: String, CaseIterable {
    case ask, explain, summarize, translate
    var title: String {
        switch self {
        case .ask: return "Ask a question"; case .explain: return "Explain selection"
        case .summarize: return "Summarize selection"; case .translate: return "Translate selection"
        }
    }
    func prompt(for text: String) -> String {
        let chinese = ReaderChatMessage.usesChinese(text)
        switch self {
        case .ask: return ""
        case .explain: return chinese ? "请解释这段文字。" : "Explain this passage."
        case .summarize: return chinese ? "请总结这段文字。" : "Summarize this passage."
        // Written in the language the reader wants back: Chinese text goes to English, anything else to Chinese.
        case .translate: return chinese ? "Translate this passage into English." : "请把这段文字翻译成简体中文。"
        }
    }
}

struct ReaderSelectionRequest: Identifiable, Equatable {
    let id = UUID()
    let intent: ReaderSelectionIntent
    let context: ReadingChatContext
}

enum ReaderAnnotationIntent: Equatable { case highlight, note, voiceNote }
struct ReaderListeningRequest: Equatable { let id = UUID(); let locator: String }

/// What a book surface asks the reader model when its native selection settles.
/// Getters snapshot the current selection; the optional handlers perform an
/// action. Read-only surfaces supply the selection without those handlers.
struct ReaderSelectionHooks {
    var theme: () -> ReadingTheme = { .day }
    var context: () -> ReadingChatContext? = { nil }
    var action: ((ReaderSelectionIntent, ReadingChatContext) -> Void)?
    var annotation: () -> BookAnnotationSelection? = { nil }
    var annotate: ((ReaderAnnotationIntent, BookAnnotationSelection) -> Void)?
    var listeningPosition: () -> String? = { nil }
    var listen: ((String) -> Void)?
    var earlierMentions: ((String, String) -> Void)?
}

enum ReaderLookupTerm {
    static let maximumLength = 24
    static let maximumWords = 4

    static func from(_ selection: String) -> String? {
        let words = selection.split(whereSeparator: \.isWhitespace)
        guard !words.isEmpty, words.count <= maximumWords else { return nil }
        let term = words.joined(separator: " ")
        guard term.count <= maximumLength, term.rangeOfCharacter(from: .letters) != nil else { return nil }
        return term
    }
}

@MainActor private func showSelectionMenu(on view: UIView, presenter: ReaderSelectionMenuPresenter, hooks: ReaderSelectionHooks) {
    let context = hooks.context()
    #if DEBUG
    readerSelectionMenuTrace("request", source: view, context: context?.isEmpty == false)
    #endif
    guard let context, !context.isEmpty else { return }
    let annotation = hooks.annotation()
    var actions: [ReaderSelectionAction] = []
    if let action = hooks.action {
        actions.append(ReaderSelectionAction(title: "Ask Leaf", image: "leaf", id: "ask") { action(.ask, context) })
    }
    if let position = hooks.listeningPosition(), let listen = hooks.listen {
        actions.append(ReaderSelectionAction(title: "Listen from here", compactTitle: "Listen", image: "headphones", id: "listen") { listen(position) })
    }
    // Ask Leaf translates: the passage is quoted in the chat and the request is sent at once.
    if let action = hooks.action {
        actions.append(ReaderSelectionAction(title: "Translate", image: UIImage(systemName: "translate") == nil ? "character.bubble" : "translate", id: "translate") {
            action(.translate, context)
        })
    }
    if let annotation, let annotate = hooks.annotate {
        actions.append(ReaderSelectionAction(title: "Highlight", image: "highlighter", id: "highlight") { annotate(.highlight, annotation) })
        actions.append(ReaderSelectionAction(title: "Add Note", compactTitle: "Note", image: "square.and.pencil", id: "note") { annotate(.note, annotation) })
        actions.append(ReaderSelectionAction(title: "Voice Note", compactTitle: "Voice", image: "mic", id: "voiceNote") { annotate(.voiceNote, annotation) })
    }
    let copiedText = view.selectionText
    let responder = view.selectionFirstResponder ?? view
    actions.append(ReaderSelectionAction(title: "Copy", image: "doc.on.doc", id: "copy") { [weak responder, weak presenter, weak view] in
        #if DEBUG
        readerSelectionMenuTrace("copyInvokedWithMatchingSnapshot", source: view, context: copiedText == context.text)
        readerSelectionMenuTrace("copyNativeRangeStillMatchesMenu", source: view, context: view?.selectionText == context.text)
        #endif
        if let copiedText { UIPasteboard.general.string = copiedText }
        else { responder?.perform(#selector(UIResponderStandardEditActions.copy(_:)), with: nil) }
        #if DEBUG
        if let copiedText { readerSelectionMenuTrace("copyClipboardMatchesSnapshot", source: view, context: UIPasteboard.general.string == copiedText) }
        #endif
        presenter?.observeCopiedSelection()
    })
    if let term = ReaderLookupTerm.from(context.text) {
        actions.append(ReaderSelectionAction(title: "Look Up", image: "book", id: "lookup",
                                             placement: .reference, keepsPalette: true) { [weak presenter] in
            presenter?.showLookup(term)
        })
        if let annotation, let earlierMentions = hooks.earlierMentions {
            let location = annotation.pdfRanges.first.map { PDFLocator.position(page: $0.page, offset: $0.location) }
                ?? annotation.locator
            actions.append(ReaderSelectionAction(title: "Earlier mentions", image: "text.magnifyingglass", id: "earlier-mentions",
                                                 placement: .reference) {
                earlierMentions(context.text.trimmingCharacters(in: .whitespacesAndNewlines), location)
            })
        }
    }
    #if DEBUG
    if UITesting.isActive {
        let identity = (view is PDFView && annotation?.pdfRanges.isEmpty == false)
            ? context.locator + "|" + (annotation?.pdfRanges.map { "\($0.page):\($0.location):\($0.length)" }.joined(separator: ",") ?? "")
            : context.locator
        for index in actions.indices { actions[index].testLocator = identity }
    }
    #endif
    presenter.schedule(on: view, actions: actions, theme: hooks.theme(), selectedText: context.text)
}

// Internal rather than private: the UI-test trace in UITesting/SelectionMenuTrace.swift reads these.
extension UIView {
    var selectionCharacterRanges: [PDFAnnotationRange] {
        guard let pdf = self as? PDFView, let document = pdf.document, let selection = pdf.currentSelection else { return [] }
        return selection.annotationRanges(in: document)
    }
    var selectionStatusBarOwner: UIViewController? {
        var responder: UIResponder? = self
        while let current = responder {
            if let controller = current as? UIViewController { return controller }
            responder = current.next
        }
        return nil
    }
    var selectionFirstResponder: UIView? {
        if isFirstResponder { return self }
        return subviews.lazy.compactMap(\.selectionFirstResponder).first
    }
    var selectionEditMenu: UIEditMenuInteraction? {
        interactions.compactMap { $0 as? UIEditMenuInteraction }.first
            ?? subviews.lazy.compactMap(\.selectionEditMenu).first
    }
    var selectionText: String? {
        if let pdf = self as? PDFView { return pdf.currentSelection?.string }
        guard let input = selectionFirstResponder as? UITextInput, let range = input.selectedTextRange else { return nil }
        return input.text(in: range)
    }
    func selectionContains(_ point: CGPoint) -> Bool {
        if let pdf = self as? PDFView, let selection = pdf.currentSelection {
            return selection.pages.contains { pdf.convert(selection.bounds(for: $0), from: $0).insetBy(dx: -18, dy: -12).contains(point) }
        }
        guard let input = selectionFirstResponder as? (UIView & UITextInput), let range = input.selectedTextRange, !range.isEmpty else { return false }
        let local = input.convert(point, from: self)
        return input.selectionRects(for: range).contains { $0.rect.insetBy(dx: -18, dy: -12).contains(local) }
    }
    var selectionRectangles: [CGRect] {
        if let pdf = self as? PDFView, let selection = pdf.currentSelection {
            return selection.selectionsByLine().flatMap { line in
                line.pages.map { pdf.convert(line.bounds(for: $0), from: $0) }
            }
        }
        guard let input = selectionFirstResponder as? (UIView & UITextInput), let range = input.selectedTextRange else { return [] }
        return input.selectionRects(for: range).map { convert($0.rect, from: input) }.filter { !$0.isEmpty }
    }
    var selectionAnchor: CGRect {
        let rect = selectionRectangles.reduce(CGRect.null) { $0.union($1) }.intersection(bounds)
        return rect.isNull || rect.isEmpty ? CGRect(x: bounds.midX, y: bounds.midY, width: 1, height: 1) : rect
    }
    var nativeSelectionHandleViews: [UIView & UITextSelectionHandleView] {
        if let handle = self as? (UIView & UITextSelectionHandleView), window != nil, !isHidden, alpha > 0.01 { return [handle] }
        let displays = interactions.compactMap { $0 as? UITextSelectionDisplayInteraction }
        let handles = displays.flatMap(\.handleViews).filter { $0.window != nil && !$0.isHidden && $0.alpha > 0.01 }
        if !handles.isEmpty { return handles }
        return subviews.flatMap(\.nativeSelectionHandleViews)
    }
    var selectionHandles: [CGRect] {
        let native = nativeSelectionHandleViews
        if native.count == 2 { return native.map { convert($0.bounds, from: $0).insetBy(dx: -10, dy: -10) } }
        let rects = selectionRectangles
        guard let first = rects.first, let last = rects.last else { return [] }
        // Native selection stems/knobs extend beyond the selected glyphs. Keep
        // the menu clear of both endpoints, including a multi-line selection.
        return [CGRect(x: first.minX - 18, y: first.minY - 24, width: 36, height: first.height + 36),
                CGRect(x: last.maxX - 18, y: last.minY - 12, width: 36, height: last.height + 36)]
    }
    func selectionHandleContains(_ point: CGPoint) -> Bool {
        let handles = nativeSelectionHandleViews
        if handles.count == 2 {
            return handles.contains { convert($0.bounds, from: $0).insetBy(dx: -10, dy: -10).contains(point) }
        }
        return selectionHandles.contains { $0.contains(point) } && !selectionRectangles.contains { $0.contains(point) }
    }
}

/// How the palette's single row shares its width among the actions.
enum ReaderSelectionRow {
    /// The smallest comfortable touch target.
    static let minimum: CGFloat = 44
    /// Equal shares while every label fits its share, which keeps a short row
    /// even. Once a label would be squeezed, short labels give up their spare
    /// width to long ones; only a row too narrow for all of them shrinks labels.
    static func widths(fitting natural: [CGFloat], in row: CGFloat) -> [CGFloat] {
        guard !natural.isEmpty, row > 0 else { return natural.map { _ in 0 } }
        let share = row / CGFloat(natural.count)
        if natural.allSatisfy({ $0 <= share }) { return natural.map { _ in share } }
        let wanted = natural.map { max(minimum, $0) }
        let total = wanted.reduce(0, +)
        if total <= row {
            let spare = (row - total) / CGFloat(natural.count)
            return wanted.map { $0 + spare }
        }
        // Too narrow for every label: keep touch targets where the row allows,
        // and take the shortfall from the labels that are wider than a target.
        let floor = min(minimum, share)
        let flexible = wanted.map { $0 - floor }.reduce(0, +)
        guard flexible > 0 else { return natural.map { _ in share } }
        let scale = (row - floor * CGFloat(natural.count)) / flexible
        return wanted.map { floor + ($0 - floor) * scale }
    }
}

private struct ReaderSelectionAction {
    enum Placement { case primary, reference }
    let title: String
    /// The label on the palette button; the full title stays the accessibility label.
    let compactTitle: String
    let image: String
    let id: String
    let placement: Placement
    let keepsPalette: Bool
    let perform: () -> Void
    #if DEBUG
    var testLocator: String?
    #endif
    init(title: String, compactTitle: String? = nil, image: String, id: String, placement: Placement = .primary,
         keepsPalette: Bool = false, perform: @escaping () -> Void) {
        self.title = title; self.compactTitle = compactTitle ?? title; self.image = image; self.id = id
        self.placement = placement; self.keepsPalette = keepsPalette; self.perform = perform
    }
}

/// Observes completion without recognizing a gesture. WebKit/PDFKit keep sole
/// ownership of their long press, selection grips, scrolling, and cancellation.
private final class ReaderSelectionTouchObserver: UIGestureRecognizer {
    enum Phase { case began, moved, ended, cancelled }
    var observe: ((Phase, CGPoint, TimeInterval) -> Void)?
    private var tracking = false
    override func canPrevent(_ preventedGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func canBePrevented(by preventingGestureRecognizer: UIGestureRecognizer) -> Bool { false }
    override func touchesBegan(_ touches: Set<UITouch>, with event: UIEvent) {
        guard !tracking, touches.count == 1, event.allTouches?.count == 1, let touch = touches.first else {
            cancelObservation(); return
        }
        tracking = true; observe?(.began, touch.location(in: view), touch.timestamp)
    }
    override func touchesMoved(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracking, let touch = touches.first else { return }
        guard event.allTouches?.count == 1 else { cancelObservation(); return }
        observe?(.moved, touch.location(in: view), touch.timestamp)
    }
    override func touchesEnded(_ touches: Set<UITouch>, with event: UIEvent) {
        guard tracking, let touch = touches.first else { state = .failed; return }
        tracking = false; observe?(.ended, touch.location(in: view), touch.timestamp)
        state = .failed
    }
    override func touchesCancelled(_ touches: Set<UITouch>, with event: UIEvent) { cancelObservation(touch: touches.first) }
    private func cancelObservation(touch: UITouch? = nil) {
        if tracking { observe?(.cancelled, touch?.location(in: view) ?? .zero, touch?.timestamp ?? 0) }
        tracking = false; state = .failed
    }
    override func reset() { tracking = false; super.reset() }
}

@MainActor private final class ReaderSelectionMenuPresenter: NSObject, UIGestureRecognizerDelegate {
    private weak var source: UIView?
    private weak var window: UIWindow?
    private var controller: ReaderSelectionActionsController?
    private var menuWindow: ReaderSelectionWindow?
    private var observers: [UIGestureRecognizer] = []
    private var deactivationObserver: NSObjectProtocol?
    #if DEBUG
    private var orientationObserver: NSObjectProtocol?
    private var activationObserver: NSObjectProtocol?
    #endif
    private var pdfSelectionObserver: NSObjectProtocol?
    private var pdfSelectionRanges: [PDFAnnotationRange] = []
    private var selectionRefreshTask: Task<Void, Never>?
    private var selectionTouch: ReaderSelectionTouchObserver?
    private struct BookTouch {
        let start: CGPoint
        let timestamp: TimeInterval
        let beganOnHandle: Bool
        /// What was selected when the finger came down.
        let selection: String?
        var distance: CGFloat = 0
        var selectionChanged = false
    }
    private var bookTouch: BookTouch?
    // UIKit can deliver a reader tap just after its native selection completes.
    // A short monotonic grace protects only that completed selection gesture.
    private var completedSelectionTouchUntil: TimeInterval = 0
    var isHandlingNativeSelectionGesture: Bool {
        let now = ProcessInfo.processInfo.systemUptime
        if now < completedSelectionTouchUntil { return true }
        guard let touch = bookTouch else { return false }
        return touch.beganOnHandle || now - touch.timestamp >= 0.45 && touch.distance <= 20
    }
    private var adjustingSelectionHandle = false
    private var requestMenu: (() async -> Void)?
    private var requestTask: Task<Void, Never>?
    private var revision = 0
    func observeSelection(on source: UIView, request: @escaping () async -> Void) {
        if self.source !== source { detach() }
        self.source = source; requestMenu = request
        guard selectionTouch == nil else { return }
        let touch = ReaderSelectionTouchObserver(target: nil, action: nil)
        touch.cancelsTouchesInView = false; touch.delaysTouchesBegan = false; touch.delaysTouchesEnded = false
        touch.requiresExclusiveTouchType = false; touch.delegate = self
        touch.observe = { [weak self] phase, point, timestamp in self?.observeBookTouch(phase, point: point, timestamp: timestamp) }
        source.addGestureRecognizer(touch); selectionTouch = touch
        if let pdf = source as? PDFView {
            pdfSelectionRanges = pdf.selectionCharacterRanges
            pdfSelectionObserver = NotificationCenter.default.addObserver(forName: .PDFViewSelectionChanged, object: pdf, queue: .main) { [weak self, weak pdf] _ in
                Task { @MainActor in
                    guard let self, let pdf else { return }
                    let ranges = pdf.selectionCharacterRanges
                    guard ranges != self.pdfSelectionRanges else { return }
                    self.pdfSelectionRanges = ranges
                    self.selectionDidChange()
                }
            }
        }
        if let scene = source.window?.windowScene {
            deactivationObserver = NotificationCenter.default.addObserver(forName: UIScene.willDeactivateNotification, object: scene, queue: .main) { [weak self] _ in
                Task { @MainActor in
                    #if DEBUG
                    readerSelectionMenuTrace("sceneDeactivated", source: self?.source)
                    #endif
                    self?.dismiss()
                }
            }
            #if DEBUG
            if UITesting.isActive {
                orientationObserver = NotificationCenter.default.addObserver(forName: UIDevice.orientationDidChangeNotification, object: nil, queue: .main) { [weak source] _ in
                    Task { @MainActor in readerSelectionMenuTrace("deviceOrientationChanged", source: source) }
                }
                activationObserver = NotificationCenter.default.addObserver(forName: UIScene.didActivateNotification, object: scene, queue: .main) { [weak source] _ in
                    Task { @MainActor in readerSelectionMenuTrace("sceneActivated", source: source) }
                }
            }
            #endif
        }
    }
    /// Follows the source into and out of a window: observing its selection while
    /// attached and tearing everything down when it leaves.
    func windowDidChange(for source: UIView, request: @escaping () async -> Void) {
        if source.window == nil { detach() } else { observeSelection(on: source, request: request) }
    }
    /// The passive native-selection observer presents Leaf's palette; a book
    /// surface must never expose a second, stock toolbar from UIKit's cached hierarchy.
    static func suppressStockMenu(_ builder: UIMenuBuilder) {
        builder.replaceChildren(ofMenu: .root) { _ in [] }
    }
    func detach() {
        #if DEBUG
        readerSelectionMenuTrace("sourceDetached", source: source)
        #endif
        dismiss()
        completedSelectionTouchUntil = 0
        if let selectionTouch { selectionTouch.observe = nil; selectionTouch.view?.removeGestureRecognizer(selectionTouch) }
        selectionTouch = nil; requestMenu = nil; source = nil
        if let deactivationObserver { NotificationCenter.default.removeObserver(deactivationObserver) }; deactivationObserver = nil
        if let pdfSelectionObserver { NotificationCenter.default.removeObserver(pdfSelectionObserver) }; pdfSelectionObserver = nil
        #if DEBUG
        for observer in [orientationObserver, activationObserver].compactMap({ $0 }) { NotificationCenter.default.removeObserver(observer) }
        orientationObserver = nil; activationObserver = nil
        #endif
    }
    func observeCopiedSelection() {
        guard let source, let window = source.window, window.windowScene?.activationState == .foregroundActive,
              source.selectionText?.isEmpty == false else { return }
        // Copy dismisses actions, while UIKit keeps its native range and grips.
        // Keep watching that range until an outside gesture or reader teardown.
        adjustingSelectionHandle = true
        installOutsideObservers(on: window)
    }
    func selectionDidChange() {
        if bookTouch != nil {
            bookTouch?.selectionChanged = true
            if controller != nil || adjustingSelectionHandle {
                adjustingSelectionHandle = true
                dismiss(keepingHandleObserver: true)
            }
            return
        }
        guard controller != nil || adjustingSelectionHandle else { return }
        adjustingSelectionHandle = true
        dismiss(keepingHandleObserver: true)
        let expectedRevision = revision
        selectionRefreshTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(180))
            guard !Task.isCancelled, let self, self.revision == expectedRevision else { return }
            self.selectionRefreshTask = nil
            self.requestCurrentMenu()
        }
    }
    func requestCurrentMenu() {
        guard let window = source?.window, window.windowScene?.activationState == .foregroundActive else { return }
        selectionRefreshTask?.cancel(); selectionRefreshTask = nil
        revision += 1; let expectedRevision = revision; requestTask?.cancel()
        installOutsideObservers(on: window)
        requestTask = Task { [weak self] in
            let request = self?.requestMenu
            await request?()
            guard let self, self.revision == expectedRevision else { return }
            self.requestTask = nil
            if self.controller == nil { self.adjustingSelectionHandle = false; self.removeOutsideObservers() }
        }
        UIMenuSystem.context.setNeedsRebuild()
    }
    private func observeBookTouch(_ phase: ReaderSelectionTouchObserver.Phase, point: CGPoint, timestamp: TimeInterval) {
        guard let source else { bookTouch = nil; return }
        switch phase {
        case .began:
            completedSelectionTouchUntil = 0
            bookTouch = BookTouch(start: point, timestamp: timestamp, beganOnHandle: source.selectionHandleContains(point), selection: source.selectionText)
            #if DEBUG
            readerSelectionMenuTrace("bookTouchBegan", source: source, context: bookTouch?.beganOnHandle, point: point)
            #endif
        case .moved:
            guard var touch = bookTouch else { return }
            touch.distance = max(touch.distance, hypot(point.x - touch.start.x, point.y - touch.start.y))
            bookTouch = touch
            if touch.beganOnHandle, touch.distance > 3, controller != nil {
                adjustingSelectionHandle = true; dismiss(keepingHandleObserver: true)
            }
        case .ended:
            guard let touch = bookTouch else { return }
            bookTouch = nil
            let longPress = timestamp - touch.timestamp >= 0.45 && touch.distance <= 20
            let adjusted = touch.beganOnHandle && (touch.selectionChanged || touch.distance > 3) || reselected(by: touch)
            // The reader's single tap waits for double-tap failure and can arrive
            // >350ms later. A fresh book touch clears this grace immediately.
            if longPress || adjusted { completedSelectionTouchUntil = ProcessInfo.processInfo.systemUptime + 0.6 }
            #if DEBUG
            readerSelectionMenuTrace("bookTouchEnded", source: source, context: longPress || adjusted, point: point)
            #endif
            // Native selection can move/scroll under the finger. Snapshot its
            // current range after completion, never gate on the old touch rect.
            if longPress || adjusted { requestCurrentMenu() }
        case .cancelled:
            #if DEBUG
            readerSelectionMenuTrace("bookTouchCancelled", source: source, context: timestamp > 0, point: point,
                duration: bookTouch.map { timestamp - $0.timestamp }, distance: bookTouch?.distance)
            #endif
            bookTouch = nil; dismiss()
        }
    }
    /// Whether the touch left a different passage selected. UIKit lets a finger catch a
    /// grip well outside the grip's own frame, and a long press can go on to drag out a
    /// longer passage, so where a touch began does not say whether it selected.
    private func reselected(by touch: BookTouch) -> Bool {
        guard let selected = source?.selectionText, !selected.isEmpty else { return false }
        return touch.selectionChanged || selected != touch.selection
    }
    func schedule(on source: UIView, actions: [ReaderSelectionAction], theme: ReadingTheme, selectedText: String) {
        guard !Task.isCancelled, let window = source.window, let scene = window.windowScene, scene.activationState == .foregroundActive else { return }
        self.source = source
        adjustingSelectionHandle = false
        // A completed user request drives presentation; building UIKit's cached
        // hierarchy has no presentation side effects. Native selection stays intact.
        source.selectionEditMenu?.dismissMenu()
        if let controller {
            controller.update(actions: actions, selectedText: selectedText); return
        }
        let controller = ReaderSelectionActionsController(actions: actions, theme: theme, source: source)
        controller.choose = { [weak self] action in
            if !action.keepsPalette { self?.dismiss() }
            action.perform()
        }
        let menuWindow = ReaderSelectionWindow(windowScene: scene)
        menuWindow.backgroundColor = .clear; menuWindow.windowLevel = window.windowLevel + 1
        menuWindow.overrideUserInterfaceStyle = source.traitCollection.userInterfaceStyle
        menuWindow.rootViewController = controller
        menuWindow.isHidden = false
        self.menuWindow = menuWindow
        controller.scrollView.accessibilityValue = selectedText
        self.controller = controller
        installOutsideObservers(on: window)
        #if DEBUG
        readerSelectionMenuTrace("shown", source: source)
        #endif
    }
    func showLookup(_ term: String) {
        guard let controller, controller.presentedViewController == nil else { return }
        // Present from the non-key selection window so the book keeps its native range.
        if UIReferenceLibraryViewController.dictionaryHasDefinition(forTerm: term) {
            let definition = UIReferenceLibraryViewController(term: term)
            definition.modalPresentationStyle = .formSheet
            controller.present(definition, animated: true)
        } else {
            let notice = UIAlertController(title: "No definition found",
                message: "No installed dictionary has a definition for “\(term)”. Try a shorter selection or add a dictionary for its language in Settings › General › Dictionary.",
                preferredStyle: .alert)
            notice.addAction(UIAlertAction(title: "Done", style: .cancel))
            controller.present(notice, animated: true)
        }
    }
    private func installOutsideObservers(on window: UIWindow) {
        guard observers.isEmpty else { return }
        self.window = window
        // A long press that selects another passage ends in place, as a tap does. Counting it
        // as a tap away cancelled the palette that the new selection had just asked for.
        let tap = ReaderTapRecognizer(target: self, action: #selector(outsideGesture(_:)))
        let pan = UIPanGestureRecognizer(target: self, action: #selector(outsideGesture(_:)))
        observers = [tap, pan]
        for observer in observers {
            observer.cancelsTouchesInView = false; observer.delaysTouchesEnded = false
            observer.delegate = self; window.addGestureRecognizer(observer)
        }
    }
    private func removeOutsideObservers() {
        for observer in observers { window?.removeGestureRecognizer(observer) }
        observers = []; window = nil
    }
    func dismiss(keepingHandleObserver: Bool = false) {
        selectionRefreshTask?.cancel(); selectionRefreshTask = nil
        revision += 1; requestTask?.cancel(); requestTask = nil
        #if DEBUG
        readerSelectionMenuTrace("dismiss", source: source)
        #endif
        if !keepingHandleObserver { bookTouch = nil; adjustingSelectionHandle = false; removeOutsideObservers() }
        menuWindow?.isHidden = true; menuWindow?.rootViewController = nil; menuWindow = nil
        controller = nil
        UIMenuSystem.context.setNeedsRebuild()
    }
    @objc private func outsideGesture(_ gesture: UIGestureRecognizer) {
        guard gesture is UIPanGestureRecognizer else {
            if gesture.state == .ended || gesture.state == .began { dismiss() }
            return
        }
        switch gesture.state {
        case .began:
            // A drag on the book may be changing the selection: a web page reports that
            // only after the drag has begun. Hide the actions but keep following the
            // touch, so that its end can bring them back.
            dismiss(keepingHandleObserver: adjustingSelectionHandle || bookTouch != nil)
        case .ended, .cancelled, .failed:
            // The touch's own end and this one arrive in either order.
            let selected = gesture.state == .ended && (adjustingSelectionHandle || bookTouch.map(reselected(by:)) == true
                || ProcessInfo.processInfo.systemUptime < completedSelectionTouchUntil)
            dismiss()
            guard selected else { return }
            let expectedRevision = revision
            Task { @MainActor [weak self] in
                await Task.yield()
                guard let self, self.revision == expectedRevision else { return }
                self.requestCurrentMenu()
            }
        default: break
        }
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldReceive touch: UITouch) -> Bool {
        guard let source, let view = touch.view else { return false }
        let point = touch.location(in: source)
        let onHandle = source.selectionHandleContains(point)
        if gestureRecognizer === selectionTouch {
            var ancestor: UIView? = view
            while let current = ancestor, current !== source {
                if current is UIControl { return false }; ancestor = current.superview
            }
            return view.isDescendant(of: source)
        }
        // Native grip stems can overlap selected glyphs. Only the passive book
        // observer watches their completion; an outside pan losing arbitration
        // to UIKit must not dismiss the newly refreshed actions afterward.
        if onHandle { return false }
        if gestureRecognizer is UIPanGestureRecognizer { adjustingSelectionHandle = onHandle }
        #if DEBUG
        readerSelectionMenuTrace(onHandle ? "handleTouch" : "outsideTouch", source: source, point: point, target: view)
        #endif
        if let controller { return !view.isDescendant(of: controller.view) }
        return requestTask != nil || adjustingSelectionHandle
    }
    func gestureRecognizer(_ gestureRecognizer: UIGestureRecognizer, shouldRecognizeSimultaneouslyWith otherGestureRecognizer: UIGestureRecognizer) -> Bool { true }
}

final class ReaderSelectionWindow: UIWindow {
    override var canBecomeKey: Bool { false }
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if rootViewController?.presentedViewController != nil { return super.hitTest(point, with: event) }
        guard let root = rootViewController?.view else { return nil }
        return root.hitTest(convert(point, to: root), with: event)
    }
}

private final class ReaderSelectionOverlayView: UIView {
    let card = UIView()
    var selectionHandleRects: [CGRect] = []
    override func hitTest(_ point: CGPoint, with event: UIEvent?) -> UIView? {
        if selectionHandleRects.contains(where: { $0.contains(point) }) { return nil }
        let local = convert(point, to: card)
        return card.bounds.contains(local) ? card.hitTest(local, with: event) : nil
    }
}

@MainActor private final class ReaderSelectionActionsController: UIViewController {
    private var actions: [ReaderSelectionAction]
    var choose: ((ReaderSelectionAction) -> Void)?
    let scrollView = UIScrollView()
    private var buttons: [UIButton] = []
    private var dividers: [UIView] = []
    private let material = UIVisualEffectView(effect: nil)
    private let theme: ReadingTheme
    private weak var source: UIView?
    private let hidesStatusBar: Bool
    private let statusBarStyle: UIStatusBarStyle
    override var prefersStatusBarHidden: Bool { hidesStatusBar }
    override var preferredStatusBarStyle: UIStatusBarStyle { statusBarStyle }
    init(actions: [ReaderSelectionAction], theme: ReadingTheme, source: UIView) {
        self.actions = actions; self.theme = theme; self.source = source
        let status = source.window?.windowScene?.statusBarManager
        var hiddenOwner = source.selectionStatusBarOwner, styleOwner = hiddenOwner
        while let child = hiddenOwner?.childForStatusBarHidden { hiddenOwner = child }
        while let child = styleOwner?.childForStatusBarStyle { styleOwner = child }
        hidesStatusBar = hiddenOwner?.prefersStatusBarHidden ?? status?.isStatusBarHidden ?? true
        statusBarStyle = styleOwner?.preferredStatusBarStyle ?? status?.statusBarStyle ?? .default
        super.init(nibName: nil, bundle: nil)
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    override func loadView() { view = ReaderSelectionOverlayView() }
    override func viewDidLoad() {
        super.viewDidLoad()
        let overlay = view as! ReaderSelectionOverlayView
        overlay.addSubview(overlay.card); overlay.card.addSubview(scrollView)
        overlay.card.backgroundColor = .clear; overlay.card.layer.cornerRadius = 22
        overlay.card.layer.shadowColor = UIColor.black.cgColor; overlay.card.layer.shadowOpacity = 0.16
        overlay.card.layer.shadowRadius = 16; overlay.card.layer.shadowOffset = CGSize(width: 0, height: 5)
        material.effect = UIAccessibility.isReduceTransparencyEnabled ? nil : UIBlurEffect(style: .systemThinMaterial)
        material.contentView.backgroundColor = UIColor(theme.surface).withAlphaComponent(UIAccessibility.isReduceTransparencyEnabled ? 1 : 0.8)
        material.layer.cornerRadius = 22; material.clipsToBounds = true; material.isUserInteractionEnabled = false
        overlay.card.insertSubview(material, at: 0)
        scrollView.showsHorizontalScrollIndicator = false; scrollView.showsVerticalScrollIndicator = false
        scrollView.isDirectionalLockEnabled = true; scrollView.contentInsetAdjustmentBehavior = .never
        scrollView.accessibilityIdentifier = "expandedSelectionMenu"
        scrollView.accessibilityLabel = "Selection actions"
        scrollView.accessibilityHint = "Choose an action for the selected passage."
        rebuildButtons()
    }
    func update(actions: [ReaderSelectionAction], selectedText: String) {
        self.actions = actions; scrollView.accessibilityValue = selectedText
        rebuildButtons(); view.setNeedsLayout()
    }
    private func rebuildButtons() {
        for child in buttons.map({ $0 as UIView }) + dividers { child.removeFromSuperview() }
        buttons = []; dividers = []
        for (index, action) in actions.enumerated() {
            let button = UIButton(type: .system)
            var configuration = UIButton.Configuration.plain()
            configuration.title = action.compactTitle
            configuration.image = UIImage(systemName: action.image)
            configuration.preferredSymbolConfigurationForImage = UIImage.SymbolConfiguration(pointSize: 19, weight: .regular)
            configuration.imagePlacement = action.placement == .primary ? .top : .leading
            configuration.imagePadding = 5
            configuration.contentInsets = NSDirectionalEdgeInsets(top: 6, leading: 3, bottom: 6, trailing: 3)
            configuration.baseForegroundColor = UIColor(action.id == "ask" ? theme.accent : theme.foreground)
            configuration.titleTextAttributesTransformer = UIConfigurationTextAttributesTransformer { attributes in
                var result = attributes
                result.font = UIFontMetrics(forTextStyle: .caption1).scaledFont(
                    for: .systemFont(ofSize: 12, weight: action.id == "ask" ? .semibold : .regular), maximumPointSize: 16)
                return result
            }
            button.configuration = configuration
            button.titleLabel?.adjustsFontForContentSizeCategory = true
            button.titleLabel?.numberOfLines = 1
            button.titleLabel?.adjustsFontSizeToFitWidth = true
            button.titleLabel?.minimumScaleFactor = 0.75
            button.accessibilityLabel = action.title; button.accessibilityIdentifier = "selection-" + action.id
            #if DEBUG
            if action.id == "ask" { button.accessibilityValue = action.testLocator }
            #endif
            button.addAction(UIAction { [weak self] _ in
                guard let self, index < self.actions.count else { return }
                self.choose?(self.actions[index])
            }, for: .touchUpInside)
            scrollView.addSubview(button); buttons.append(button)
        }
        dividers = (0..<(actions.contains { $0.placement == .reference } ? 2 : 1)).map { _ in
            let line = UIView(); line.backgroundColor = UIColor(theme.foreground).withAlphaComponent(0.1); line.isUserInteractionEnabled = false
            scrollView.addSubview(line)
            return line
        }
    }

    override func viewDidLayoutSubviews() {
        super.viewDidLayoutSubviews()
        guard let source, let overlay = view as? ReaderSelectionOverlayView else { return }
        let safe = view.bounds.inset(by: view.safeAreaInsets).insetBy(dx: 12, dy: 8)
        let anchor = source.convert(source.selectionAnchor, to: view)
        let handles = source.selectionHandles.map { source.convert($0, to: view) }
        let primary = zip(buttons, actions).filter { $0.1.placement == .primary }.map(\.0)
        let references = zip(buttons, actions).filter { $0.1.placement == .reference }.map(\.0)
        let primaryHeight = max(56, ceil(primary.map { $0.intrinsicContentSize.height }.max() ?? 56))
        let referenceHeight = references.isEmpty ? 0 : max(44, ceil(references.map { $0.intrinsicContentSize.height }.max() ?? 0))
        let contentHeight = primaryHeight + referenceHeight
        let height = min(contentHeight + 12, safe.height)
        let width = min(420, safe.width)
        // Prefer above the entire selection, with enough clearance for its
        // start knob. If it reaches the top, place below its end knob instead.
        let selectionTop = min(anchor.minY, handles.map(\.minY).min() ?? anchor.minY)
        let selectionBottom = max(anchor.maxY, handles.map(\.maxY).max() ?? anchor.maxY)
        let above = selectionTop - height - 8, below = selectionBottom + 8
        let left = min(max(safe.minX, anchor.midX - width / 2), safe.maxX - width)
        let candidates = [above, below, safe.minY, safe.maxY - height]
            + handles.flatMap { [$0.minY - height - 8, $0.maxY + 8] }
        let top = candidates.first { y in
            let rect = CGRect(x: left, y: y, width: width, height: height)
            return y >= safe.minY && rect.maxY <= safe.maxY && !handles.contains { $0.intersects(rect) }
        } ?? safe.minY
        let frame = CGRect(x: left, y: top, width: width, height: height)
        // Even an unusually short viewport must pass handle touches through.
        overlay.selectionHandleRects = handles
        overlay.card.frame = frame
        overlay.card.layer.shadowPath = UIBezierPath(roundedRect: overlay.card.bounds, cornerRadius: 22).cgPath
        material.frame = overlay.card.bounds
        scrollView.frame = overlay.card.bounds.insetBy(dx: 6, dy: 6)
        let rowWidth = scrollView.bounds.width
        let primaryWidths = ReaderSelectionRow.widths(fitting: primary.map { $0.intrinsicContentSize.width }, in: rowWidth)
        func layOut(_ row: [UIButton], widths: [CGFloat], y: CGFloat, height: CGFloat) {
            var x: CGFloat = 0
            for (button, width) in zip(row, widths) {
                button.frame = CGRect(x: x, y: y, width: width, height: height); x += width
            }
        }
        layOut(primary, widths: primaryWidths, y: 0, height: primaryHeight)
        dividers.first?.frame = CGRect(x: primaryWidths.first ?? 0, y: 6, width: 1, height: max(0, primaryHeight - 12))
        if !references.isEmpty {
            let natural = references.map { max(88, $0.intrinsicContentSize.width + 20) }
            let width = min(rowWidth, natural.reduce(0, +))
            layOut(references, widths: ReaderSelectionRow.widths(fitting: natural, in: width), y: primaryHeight, height: referenceHeight)
            dividers.last?.frame = CGRect(x: 6, y: primaryHeight, width: max(0, rowWidth - 12), height: 1)
        }
        scrollView.contentSize = CGSize(width: rowWidth, height: contentHeight)
        scrollView.isScrollEnabled = contentHeight > scrollView.bounds.height
        scrollView.contentOffset = .zero
        #if DEBUG
        if UITesting.isActive {
            // Geometry only, for real native handle drags; this does not create
            // a selection or intercept touches in the book.
            var markers: [UIAccessibilityElement] = []
            let nativeHandles = source.nativeSelectionHandleViews
            if nativeHandles.count == 2 {
                for (index, handle) in nativeHandles.enumerated() {
                    let rect = handle.convert(handle.bounds, to: view)
                    let start = handle.direction.contains(.leading) || index == 0 && !handle.direction.contains(.trailing)
                    let marker = UIAccessibilityElement(accessibilityContainer: overlay)
                    marker.accessibilityIdentifier = start ? "selection-start-geometry" : "selection-end-geometry"
                    marker.accessibilityLabel = start ? "Selection start geometry" : "Selection end geometry"
                    marker.accessibilityValue = "native"
                    marker.accessibilityFrameInContainerSpace = rect
                    markers.append(marker)
                }
            }
            for (index, rect) in source.selectionRectangles.enumerated() where nativeHandles.count != 2 && (index == 0 || index == source.selectionRectangles.count - 1) {
                let converted = source.convert(rect, to: view)
                let start = index == 0
                let marker = UIAccessibilityElement(accessibilityContainer: overlay)
                marker.accessibilityIdentifier = start ? "selection-start-geometry" : "selection-end-geometry"
                marker.accessibilityLabel = start ? "Selection start geometry" : "Selection end geometry"
                marker.accessibilityFrameInContainerSpace = CGRect(x: (start ? converted.minX - 2 : converted.maxX), y: converted.midY - 1, width: 2, height: 2)
                markers.append(marker)
                if source.selectionRectangles.count == 1 {
                    let end = UIAccessibilityElement(accessibilityContainer: overlay)
                    end.accessibilityIdentifier = "selection-end-geometry"; end.accessibilityLabel = "Selection end geometry"
                    end.accessibilityFrameInContainerSpace = CGRect(x: converted.maxX, y: converted.midY - 1, width: 2, height: 2); markers.append(end)
                }
            }
            overlay.accessibilityElements = [scrollView] + markers
        }
        #endif
    }

}

final class ReaderWebView: WKWebView {
    private let selectionMenu = ReaderSelectionMenuPresenter()
    var selectionHooks = ReaderSelectionHooks()
    var isHandlingNativeSelectionGesture: Bool { selectionMenu.isHandlingNativeSelectionGesture }
    /// Refreshes the renderer's selection snapshot before the palette reads it.
    var prepareSelection: (() async -> Void)?
    func selectionDidChange() { selectionMenu.selectionDidChange() }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        selectionMenu.windowDidChange(for: self) { [weak self] in
            let prepare = self?.prepareSelection
            await prepare?()
            guard !Task.isCancelled, let self, self.window != nil else { return }
            showSelectionMenu(on: self, presenter: self.selectionMenu, hooks: self.selectionHooks)
        }
    }
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        ReaderSelectionMenuPresenter.suppressStockMenu(builder)
    }
}

final class ReaderPDFView: PDFView {
    struct EarlierMentionsPosition: Equatable {
        let destination: PDFDestination
        let offset: CGPoint
        let viewport: CGSize
        let scale: CGFloat
    }

    private let clearance = PDFReadingClearance()
    var readingClearance: CGFloat = 0 {
        didSet { applyPDFClearance() }
    }
    /// What covers the book from above and below while Leaf reads aloud.
    var spokenClearance: UIEdgeInsets = .zero {
        didSet { if spokenClearance != oldValue { spokenCoverChanged(from: cover(oldValue, pill: spokenPill)) } }
    }
    /// How far up from below the way-back pill reaches, while it shows.
    var spokenPill: CGFloat = 0 {
        didSet { if spokenPill != oldValue { spokenCoverChanged(from: cover(spokenClearance, pill: oldValue)) } }
    }
    private var spokenCover: UIEdgeInsets { cover(spokenClearance, pill: spokenPill) }
    private func cover(_ insets: UIEdgeInsets, pill: CGFloat) -> UIEdgeInsets {
        UIEdgeInsets(top: insets.top, left: 0, bottom: max(insets.bottom, pill), right: 0)
    }
    private func spokenCoverChanged(from old: UIEdgeInsets) {
        if spokenCover == .zero { liftsShortDocument = false }
        let wasClear = followedLine.map { spokenMove(to: $0.line, on: $0.page, clearing: old) == nil } ?? false
        applyPDFClearance()
        // The player grew, or the pill, the controls or Ask Leaf came up: the line does not go behind them.
        // A line the reader has scrolled away from stays where it is.
        if wasClear, let followedLine { follow(followedLine.line, on: followedLine.page, byAsLittleAsPossible: true) }
    }
    /// The line being spoken, while the book follows it.
    private var followedLine: (line: CGRect, page: PDFPage)?
    /// A document shorter than the view had to leave its middle for a line behind the player.
    private var liftsShortDocument = false
    private let portionCue = ReaderPortionPDFCue()
    private var portionCuePage: Int?
    private var portionReturnPill: CGRect?
    private var originalPageMargins: UIEdgeInsets?
    private weak var portionScroll: UIScrollView?
    private var portionScrollObservation: NSKeyValueObservation?
    private var lastBoundsSize: CGSize = .zero
    private var changingPDFLayout = false
    var isChangingPDFLayout: Bool { changingPDFLayout || clearance.scroll?.isZooming == true }
    private let selectionMenu = ReaderSelectionMenuPresenter()
    var selectionHooks = ReaderSelectionHooks()
    var afterInitialLayout: (() -> Void)?
    /// Nil while the pages are shown the way iOS does it by itself.
    private(set) var pictureReader: PDFPictureReader?
    /// Call before the view gets a document that can be read. A book of scans only stays as iOS
    /// shows it; in any other book the pages keep their lines, see `PDFPictureReader`.
    func keepLines(of document: PDFDocument, openingAt index: Int) {
        guard pictureReader == nil, PDFPictureCheck.shared.saysYes, document.hasText(openingAt: index) else { return }
        NotificationCenter.default.removeObserver(self, name: .PDFViewVisiblePagesChanged, object: self)
        pictureReader = PDFPictureReader()
    }
    /// Pages that had no text when they showed: iOS reads those, and could read one another way next time.
    var pictures: Set<Int> = []
    func readPictures() {
        if let pictureReader { pictureReader.look(at: self); return }
        guard let document else { return }
        for page in visiblePages where !page.hasText { pictures.insert(document.index(for: page)) }
    }
    func stopReadingPictures() { pictureReader?.stop() }
    /// Makes a move that is not the reader turning a page: a link to another page, whose action
    /// PDFKit performs itself, the spoken line, or room made or taken back at either end.
    var moveForReader: ((() -> Void) -> Void)?
    override func perform(_ action: PDFAction) {
        guard action is PDFActionGoTo, let moveForReader else { super.perform(action); return }
        moveForReader { super.perform(action) }
    }
    /// Keeps the line being spoken clear of whatever covers the book. Nil when nothing is followed.
    /// PDFKit loses the places of the lines on some pages, such as a contents page: then the book
    /// stays where it is, or goes to the top of the spoken page if none of that page shows.
    func followSpoken(_ spoken: (line: CGRect, page: PDFPage)?) {
        guard let (line, page) = spoken else { followedLine = nil; return }
        guard line.hasPlace else {
            let paper = page.bounds(for: displayBox), clear = bounds.inset(by: spokenCover)
            if !convert(paper, from: page).intersects(clear) {
                followedLine = nil
                follow(CGRect(x: paper.minX, y: paper.maxY - 1, width: paper.width, height: 1), on: page)
            }
            return
        }
        followedLine = spoken
        follow(line, on: page)
    }
    private func follow(_ line: CGRect, on page: PDFPage, byAsLittleAsPossible least: Bool = false) {
        guard let scroll = clearance.scroll else { return }
        func make(_ move: () -> Void) { if let moveForReader { moveForReader(move) } else { move() } }
        if !liftsShortDocument, spokenCover.bottom > 0, convert(line, from: page).maxY > bounds.maxY - spokenCover.bottom + 1,
           scroll.contentSize.height + scroll.adjustedContentInset.top + scroll.adjustedContentInset.bottom <= scroll.bounds.height {
            liftsShortDocument = true
            make { applyPDFClearance(); layoutIfNeeded() }
        }
        guard let offset = spokenMove(to: line, on: page, clearing: spokenCover, byAsLittleAsPossible: least) else { return }
        make { scroll.setContentOffset(offset, animated: false) }
    }
    /// Where the book has to go for a line to be in clear view, or nil when it is, or when it can
    /// go no further. The line goes to the top of the clear view, as the next ones are below it.
    /// The zoom stays, and so does the sideways place unless none of the line shows.
    private func spokenMove(to line: CGRect, on page: PDFPage, clearing cover: UIEdgeInsets, byAsLittleAsPossible least: Bool = false) -> CGPoint? {
        guard let scroll = clearance.scroll else { return nil }
        let edge: CGFloat = 8
        let shown = convert(line, from: page), top = bounds.minY + max(edge, cover.top), bottom = bounds.maxY - max(edge, cover.bottom)
        guard shown.minY.isFinite, shown.minX.isFinite, shown.size.height.isFinite else { return nil }
        var offset = scroll.contentOffset
        if shown.minY < top - 1 || shown.maxY > bottom + 1 {
            let range = PDFReadingClearance.range(of: scroll)
            let distance = least && shown.minY >= top ? min(shown.maxY - bottom, shown.minY - top) : shown.minY - top
            offset.y = min(max(offset.y + distance, range.lowerBound), range.upperBound)
        }
        if shown.maxX <= bounds.minX || shown.minX >= bounds.maxX {
            offset.x = min(max(offset.x + shown.minX - edge, 0), max(0, scroll.contentSize.width - scroll.bounds.width))
        }
        return abs(offset.y - scroll.contentOffset.y) > 0.5 || abs(offset.x - scroll.contentOffset.x) > 0.5 ? offset : nil
    }
    var isHandlingNativeSelectionGesture: Bool { selectionMenu.isHandlingNativeSelectionGesture }
    var scrollOffset: CGPoint? { clearance.scroll?.contentOffset }
    #if DEBUG
    /// Where the spoken line is in the window right now, for UI tests.
    override var accessibilityValue: String? {
        get {
            guard UITesting.isActive else { return super.accessibilityValue }
            // JSON has no number for a line without a place.
            func add(_ name: String, _ numbers: [CGFloat]) { if numbers.allSatisfy(\.isFinite) { report[name] = numbers } }
            var report: [String: Any] = [:]
            add("scale", [scaleFactor])
            if let offset = scrollOffset { add("offset", [offset.x, offset.y]) }
            if let selection = highlightedSelections?.first, let page = selection.pages.first {
                let line = convert(convert(selection.bounds(for: page), from: page), to: nil)
                add("line", [line.minX, line.minY, line.width, line.height])
                report["text"] = selection.string ?? ""
            }
            return (try? JSONSerialization.data(withJSONObject: report)).map { String(decoding: $0, as: UTF8.self) }
        }
        set { super.accessibilityValue = newValue }
    }
    #endif
    func earlierMentionsPosition() -> EarlierMentionsPosition? {
        guard let scroll = clearance.scroll, let destination = currentDestination else { return nil }
        return EarlierMentionsPosition(destination: destination, offset: scroll.contentOffset,
                                       viewport: scroll.bounds.size, scale: scaleFactor)
    }
    func restoreEarlierMentionsPosition(_ position: EarlierMentionsPosition) {
        if let scroll = clearance.scroll, scroll.bounds.size == position.viewport, scaleFactor == position.scale {
            scroll.setContentOffset(position.offset, animated: false)
        } else {
            go(to: position.destination)
        }
    }
    override func layoutSubviews() {
        let wasChanging = changingPDFLayout
        changingPDFLayout = wasChanging || bounds.size != lastBoundsSize
        lastBoundsSize = bounds.size
        super.layoutSubviews()
        applyPDFClearance()
        positionPortionCue()
        afterInitialLayout?()
        changingPDFLayout = wasChanging
    }

    func setPortionCue(page index: Int?, theme: ReadingTheme, returnPillFrame: CGRect?) {
        guard index != nil || portionCuePage != nil else { return }
        portionCuePage = index
        portionReturnPill = returnPillFrame
        portionCue.textColor = UIColor(theme.foreground)
        if index != nil, portionCue.superview == nil { addSubview(portionCue) }
        if originalPageMargins == nil { originalPageMargins = pageBreakMargins }
        if var margins = originalPageMargins {
            if index != nil { margins.bottom = max(margins.bottom, portionCue.pageGap) }
            if pageBreakMargins != margins { setPortionPageMargins(margins) }
        }
        applyPDFClearance()
        positionPortionCue()
    }

    func positionPortionCue() {
        if portionCuePage == nil {
            portionScrollObservation = nil
            portionScroll = nil
        } else if let scroll = clearance.scroll, portionScroll !== scroll {
            portionScroll = scroll
            portionScrollObservation = scroll.observe(\.contentOffset, options: [.old, .new]) { [weak self] _, change in
                guard change.oldValue != change.newValue else { return }
                MainActor.assumeIsolated { self?.positionPortionCue() }
            }
        }
        portionCue.position(in: self, pageIndex: portionCuePage, avoiding: portionReturnPill.map { convert($0, from: nil) })
    }

    private func applyPDFClearance() {
        let finalPage = document.map { $0.pageCount - 1 }
        let cueHeight = portionCuePage != nil && portionCuePage == finalPage ? portionCue.pageGap : 0
        var height = readingClearance
        if cueHeight > 0, let pill = portionReturnPill.map({ convert($0, from: nil) }),
           bounds.maxX - pill.maxX < portionCue.minimumWidth + ReaderPortionPDFCue.pillGap {
            height = max(height, bounds.maxY - pill.minY + ReaderPortionPDFCue.pillGap)
        }
        let before = scrollOffset
        clearance.apply(height, to: self, portionCueHeight: cueHeight, spoken: spokenClearance, pill: spokenPill, startsAtTop: liftsShortDocument)
        if before != nil, scrollOffset != before, !changingPDFLayout { moveForReader? {} }
    }

    private func setPortionPageMargins(_ margins: UIEdgeInsets) {
        let page = currentPage
        let previousTop = page.map { convert($0.bounds(for: displayBox), from: $0).minY }
        let wasChanging = changingPDFLayout
        changingPDFLayout = true
        pageBreakMargins = margins
        layoutDocumentView()
        if let scroll = clearance.scroll, let page, let previousTop {
            let top = convert(page.bounds(for: displayBox), from: page).minY
            let minimum = -scroll.adjustedContentInset.top
            let maximum = max(minimum, scroll.contentSize.height + scroll.adjustedContentInset.bottom - scroll.bounds.height)
            let offset = min(maximum, max(minimum, scroll.contentOffset.y + top - previousTop))
            if abs(offset - scroll.contentOffset.y) > 0.5 { scroll.contentOffset.y = offset }
        }
        changingPDFLayout = wasChanging
    }
    override func didMoveToWindow() {
        super.didMoveToWindow()
        selectionMenu.windowDidChange(for: self) { [weak self] in
            guard !Task.isCancelled, let self, self.window != nil else { return }
            showSelectionMenu(on: self, presenter: self.selectionMenu, hooks: self.selectionHooks)
        }
    }
    override func buildMenu(with builder: UIMenuBuilder) {
        super.buildMenu(with: builder)
        ReaderSelectionMenuPresenter.suppressStockMenu(builder)
    }
}
