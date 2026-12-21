import SwiftUI
import UIKit

enum ReadingPlacesPrivacyVisibility: Equatable {
    case covered, sharing, visible
}

struct ReadingPlacesPrivacyState: Equatable {
    private var sceneActive = false
    private var captured: Bool?
    private var revealed = false

    var isPrivate: Bool { sceneActive && captured == false }

    var visibility: ReadingPlacesPrivacyVisibility {
        visibility(allowsReveal: true)
    }

    func visibility(allowsReveal: Bool) -> ReadingPlacesPrivacyVisibility {
        guard sceneActive, let captured else { return .covered }
        return captured && !(allowsReveal && revealed) ? .sharing : .visible
    }

    mutating func observe(sceneActive: Bool, captured: Bool?) {
        if !sceneActive || captured != self.captured { revealed = false }
        self.sceneActive = sceneActive
        self.captured = captured
    }

    mutating func reveal() {
        guard visibility == .sharing else { return }
        revealed = true
    }

    mutating func revokeReveal() { revealed = false }
}

@MainActor
final class ReadingPlacesPrivacySession: ObservableObject {
    @Published private(set) var state = ReadingPlacesPrivacyState()
    private var surfaces: Set<UUID> = []
    let observesSystemScene: Bool

    init(observesSystemScene: Bool = true) { self.observesSystemScene = observesSystemScene }

    var hasPrivateSurface: Bool { !surfaces.isEmpty }

    func setVisible(_ visible: Bool, surface id: UUID) {
        if visible { surfaces.insert(id) }
        else { surfaces.remove(id) }
        if surfaces.isEmpty {
            var next = state
            next.revokeReveal()
            if next != state { state = next }
        }
    }

    func observe(sceneActive: Bool, captured: Bool?) {
        var next = state
        next.observe(sceneActive: sceneActive, captured: captured)
        if next != state { state = next }
    }

    func reveal() {
        var next = state
        next.reveal()
        if next != state { state = next }
    }
}

private struct ReadingPlacesPrivacyKey: EnvironmentKey {
    static let defaultValue: ReadingPlacesPrivacySession? = nil
}

extension EnvironmentValues {
    var readingPlacesPrivacy: ReadingPlacesPrivacySession? {
        get { self[ReadingPlacesPrivacyKey.self] }
        set { self[ReadingPlacesPrivacyKey.self] = newValue }
    }
}

extension View {
    /// Install once near the root of each scene. Presented views share its reveal decision.
    func readingPlacesPrivacyScope() -> some View { modifier(ReadingPlacesPrivacyScope()) }

    /// Apply to each map, list, and independently presented sheet that contains geographic data.
    func readingPlacesPrivacyShield(language: OfflineMapLanguage = .preferred, allowsReveal: Bool = true) -> some View {
        modifier(ReadingPlacesPrivacyShield(language: language, allowsReveal: allowsReveal))
    }
}

private struct ReadingPlacesPrivacyScope: ViewModifier {
    @Environment(\.leafTheme) private var theme
    @StateObject private var session = ReadingPlacesPrivacySession()

    func body(content: Content) -> some View {
        content
            .environment(\.readingPlacesPrivacy, session)
            .background {
                ReadingPlacesCaptureMonitor(session: session, coverColor: UIColor(theme.canvas))
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
    }
}

private struct ReadingPlacesPrivacyShield: ViewModifier {
    @Environment(\.readingPlacesPrivacy) private var session
    let language: OfflineMapLanguage
    let allowsReveal: Bool

    func body(content: Content) -> some View {
        if let session {
            ReadingPlacesShieldedContent(session: session, language: language, allowsReveal: allowsReveal) { content }
        } else {
            // A new entry point without an attached scope should never show a place.
            ReadingPlacesPrivacyCover(sharing: false, language: language, reveal: nil)
        }
    }
}

private struct ReadingPlacesShieldedContent<Content: View>: View {
    @ObservedObject var session: ReadingPlacesPrivacySession
    @Environment(\.leafTheme) private var theme
    let language: OfflineMapLanguage
    let allowsReveal: Bool
    @ViewBuilder let content: () -> Content
    @State private var surface = UUID()

    var body: some View {
        let visibility = session.state.visibility(allowsReveal: allowsReveal)
        let reveal: (() -> Void)? = allowsReveal ? { session.reveal() } : nil
        ZStack {
            if visibility == .visible {
                content().privacySensitive()
            } else {
                ReadingPlacesPrivacyCover(sharing: visibility == .sharing, language: language,
                                          reveal: reveal)
            }
        }
        .background {
            if session.observesSystemScene {
                // A full-screen presentation can detach the app's root view.
                ReadingPlacesCaptureMonitor(session: session, coverColor: UIColor(theme.canvas))
                    .frame(width: 0, height: 0)
                    .allowsHitTesting(false)
                    .accessibilityHidden(true)
            }
        }
        .onAppear { session.setVisible(true, surface: surface) }
        .onDisappear { session.setVisible(false, surface: surface) }
        .transaction {
            if visibility != .visible { $0.animation = nil; $0.disablesAnimations = true }
        }
    }
}

private struct ReadingPlacesPrivacyCover: View {
    @Environment(\.leafTheme) private var theme
    let sharing: Bool
    let language: OfflineMapLanguage
    let reveal: (() -> Void)?

    var body: some View {
        VStack(spacing: 14) {
            Image(systemName: "eye.slash").font(.title2).accessibilityHidden(true)
            Text(verbatim: language.text("Reading places hidden", "阅读地点已隐藏", "閱讀地點已隱藏"))
                .font(.headline)
            if sharing {
                Text(verbatim: language.text("Your screen is being shared.", "你正在共享屏幕。", "你正在分享螢幕。"))
                    .font(.subheadline)
            }
            if sharing, let reveal {
                Button(action: reveal) {
                    Text(verbatim: language.text("Reveal reading places", "显示阅读地点", "顯示閱讀地點"))
                        .frame(minHeight: 44)
                        .foregroundStyle(theme.onAccent)
                }
                .buttonStyle(.borderedProminent)
                .accessibilityIdentifier("revealReadingPlaces")
            }
        }
        .multilineTextAlignment(.center)
        .padding(20)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .foregroundStyle(theme.foreground)
        .tint(theme.accent)
        .background(theme.canvas.ignoresSafeArea())
        .accessibilityElement(children: .contain)
        .accessibilityIdentifier("readingPlacesPrivacyCover")
    }
}
