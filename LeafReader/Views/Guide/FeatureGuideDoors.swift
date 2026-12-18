import SwiftUI

/// The shipped guide, pushed from Settings.
struct FeatureGuidePage: View {
    @Binding var path: NavigationPath
    let availableDestinations: Set<FeatureGuideDestination>
    let onOpen: (FeatureGuideDestination) -> Void

    var body: some View {
        if let catalog = try? FeatureGuideCatalog.bundled.get(), let search = FeatureGuideSearch.bundled {
            FeatureGuideHome(catalog: catalog, search: search, path: $path,
                             availableDestinations: availableDestinations, onOpen: onOpen)
        } else {
            FeatureGuideMissing().guidePage(title: "Leaf guide")
        }
    }
}

extension View {
    /// Adds the “?” that shows this page’s guide entry, read-only, over the page.
    func guideHelp(_ help: FeatureGuideHelp) -> some View {
        modifier(FeatureGuideHelpDoor(help: help))
    }
}

private struct FeatureGuideHelpDoor: ViewModifier {
    let help: FeatureGuideHelp
    @State private var showing = false
    @State private var cursor: FeatureGuideCursor?

    func body(content: Content) -> some View {
        content
            .toolbar {
                ToolbarItem(placement: .topBarTrailing) {
                    FeatureGuideHelpButton(page: help.destination.guideControlName) {
                        cursor = FeatureGuideCursor()
                        showing = true
                    }
                    .accessibilityIdentifier("guide-help-\(help.destination.rawValue)")
                }
            }
            .sheet(isPresented: $showing, onDismiss: {
                cursor?.restore()
                cursor = nil
            }) {
                if let catalog = try? FeatureGuideCatalog.bundled.get(), let entry = catalog.entry(id: help.entryID) {
                    FeatureGuideHelpSheet(catalog: catalog, entry: entry)
                } else {
                    FeatureGuideMissing()
                }
            }
    }
}

private struct FeatureGuideHelpButton: View {
    let page: String
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Label {
                Text(verbatim: "Help with \(page)")
            } icon: {
                Image(systemName: "questionmark.circle")
            }
        }
    }
}

private struct FeatureGuideMissing: View {
    var body: some View {
        ContentUnavailableView("The guide could not be opened", systemImage: "book",
                               description: Text("The rest of Leaf works as usual."))
    }
}

/// The field being typed in when help opens. A sheet ends editing, so this hands the field and
/// the place in its text back afterwards.
@MainActor
private struct FeatureGuideCursor {
    private let field: UIView & UITextInput
    private let start: Int
    private let length: Int

    init?() {
        guard let responder = UIResponder.guideFirstResponder, responder is UITextField || responder is UITextView,
              let field = responder as? UIView & UITextInput, let range = field.selectedTextRange else { return nil }
        self.field = field
        start = field.offset(from: field.beginningOfDocument, to: range.start)
        length = field.offset(from: range.start, to: range.end)
    }

    func restore() {
        guard field.window != nil else { return }
        if !field.isFirstResponder { field.becomeFirstResponder() }
        // A password field empties itself at the first key after editing starts again.
        if let field = field as? UITextField, field.isSecureTextEntry, let text = field.text, !text.isEmpty {
            field.text = ""
            field.insertText(text)
        }
        guard let from = field.position(from: field.beginningOfDocument, offset: start),
              let to = field.position(from: from, offset: length) else { return }
        field.selectedTextRange = field.textRange(from: from, to: to)
    }
}

private extension UIResponder {
    private static weak var found: UIResponder?

    static var guideFirstResponder: UIResponder? {
        found = nil
        // With no target, the action goes to whatever has the keyboard.
        UIApplication.shared.sendAction(#selector(reportAsGuideFirstResponder), to: nil, from: nil, for: nil)
        return found
    }

    @objc func reportAsGuideFirstResponder() {
        UIResponder.found = self
    }
}
