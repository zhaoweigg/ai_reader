import SwiftUI

/// "Today's stop" in the foot margin of the page or screen where the stop shows, when that
/// margin is free of text. Words as well as colour; nothing is painted over the book.
struct ReaderPortionFoot: View {
    @Environment(\.leafTheme) private var theme

    var body: some View {
        HStack(spacing: 6) {
            Capsule().fill(theme.accent).frame(width: 3, height: 12)
            Text("Today's stop")
                .font(.caption)
                .foregroundStyle(theme.foreground.opacity(0.7))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Today's stop")
        .accessibilityIdentifier("portionFoot")
        .allowsHitTesting(false)
    }
}

#if DEBUG
/// For UI tests: where today's stop stands, read twice a second. The stroke is drawn in the
/// book's own overlay, so its frame comes from the page, in screen points.
struct ReaderPortionProbe: View {
    @ObservedObject var model: ReaderModel
    @ObservedObject var portion: ReaderPortion
    @State private var stroke: CGRect?

    var body: some View {
        Color.clear.frame(width: 2, height: 2).allowsHitTesting(false)
            .accessibilityElement().accessibilityLabel("Portion probe").accessibilityValue(value)
            .accessibilityIdentifier("portionProbe")
            .task {
                while !Task.isCancelled {
                    stroke = await model.portionStrokeFrame()
                    try? await Task.sleep(for: .milliseconds(400))
                }
            }
    }

    private var value: String {
        let today = portion.portion
        var parts = ["state=\(model.portionStopState?.rawValue ?? "none")", "foot=\(model.portionStopHasFoot ? 1 : 0)",
                     "unmatched=\(portion.unmatched ? 1 : 0)", "passed=\(today?.passedAt == nil ? 0 : 1)",
                     "announced=\(portion.announcements)", "basis=\(today?.basis.rawValue ?? "none")",
                     "stop=\(today.map { String(format: "%.6f", $0.stop.progress) } ?? "none")",
                     "from=\(today.map { String(format: "%.6f", $0.from.progress) } ?? "none")",
                     "section=\(today.flatMap { ReaderModel.placeSection(of: $0.stop.locator) }.map(String.init) ?? "none")",
                     "painted=\(model.portionStop == nil ? 0 : 1)"]
        if let stroke { parts.append("stroke=\(Int(stroke.minX)),\(Int(stroke.minY)),\(Int(stroke.width)),\(Int(stroke.height))") }
        else { parts.append("stroke=none") }
        return parts.joined(separator: ";")
    }
}

extension ReaderModel {
    /// The stroke's frame on screen while any of it is inside the reading area, else nil.
    func portionStrokeFrame() async -> CGRect? {
        guard let view = webView, isReady else { return nil }
        let script = """
        const view = document.querySelector('foliate-view');
        for (const content of view?.renderer?.getContents?.() ?? []) {
            const rect = content.overlayer?.element.querySelector('[data-leaf-portion-stop] rect');
            if (!rect) continue;
            // The overlay lies over the chapter's frame and draws in its coordinates.
            const host = content.overlayer.element.getBoundingClientRect();
            const x = +rect.getAttribute('x') + host.left, y = +rect.getAttribute('y') + host.top;
            const w = +rect.getAttribute('width'), h = +rect.getAttribute('height');
            if (x + w <= 0 || x >= innerWidth || y + h <= 0 || y >= innerHeight) continue;
            return [x, y, w, h];
        }
        return null;
        """
        guard let values = try? await view.callAsyncJavaScript(script, arguments: [:], in: nil, contentWorld: .page) as? [NSNumber],
              values.count == 4, let window = view.window else { return nil }
        let origin = view.convert(CGPoint.zero, to: window)
        return CGRect(x: origin.x + CGFloat(values[0].doubleValue), y: origin.y + CGFloat(values[1].doubleValue),
                      width: CGFloat(values[2].doubleValue), height: CGFloat(values[3].doubleValue))
    }
}
#endif
