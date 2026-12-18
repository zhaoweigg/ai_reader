import SwiftUI
import AVFoundation
import UIKit

struct ReaderAudioPlayer: View {
    @Environment(\.leafTheme) private var theme
    @Environment(\.dynamicTypeSize) private var textSize
    @ObservedObject var session: ReadAloudSession
    let onMark: (ReadAloudSpokenPosition) async throws -> Void
    /// Today's portion, when it has a stop in this book: what the player says about it.
    var portion: ReaderPortionListen.Status? = nil
    var onKeepListening: () -> Void = {}
    var onPauseThere: () -> Void = {}
    let onSettings: () -> Void
    private struct MarkFeedback {
        let id = UUID()
        let title: String
        let saved: Bool
    }
    @State private var markFeedback: MarkFeedback?
    var body: some View {
        VStack(spacing: 8) {
            if let portion { portionRow(portion) }
            HStack(spacing: 4) {
                Button(action: onSettings) {
                    HStack(spacing: 8) {
                        Image(systemName: "headphones").foregroundStyle(theme.accent)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(status).font(.caption.weight(.semibold)).lineLimit(session.state == .failed ? 2 : 1).minimumScaleFactor(0.75)
                            Text(session.passage?.label ?? "Read aloud").font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                        }
                        Spacer(minLength: 0)
                    }.contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityLabel("Listening settings").accessibilityValue(session.spokenText).accessibilityIdentifier("listeningSettings")
                Menu {
                    ForEach(ListenSpeed.offered, id: \.self) { speed in
                        Button(ListenSpeed.label(speed)) { session.speed = speed }
                    }
                } label: { Text(session.speedLabel).font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.5).frame(minWidth: 38, minHeight: 44) }
                    .accessibilityLabel("Playback speed").accessibilityValue(session.speedLabel).accessibilityIdentifier("playbackSpeed")
                Button { session.previous() } label: { Image(systemName: "backward.end.fill").frame(width: 36, height: 44) }
                    .disabled(!session.canGoBack).accessibilityLabel("Previous passage").accessibilityIdentifier("audioPrevious")
                Button { session.togglePlayback() } label: {
                    if session.state == .loading { ProgressView().frame(width: 40, height: 44) }
                    else { Image(systemName: session.isPlaying ? "pause.fill" : "play.fill").font(.title3).frame(width: 40, height: 44) }
                }.disabled(!session.canTogglePlayback)
                    .accessibilityLabel(session.isPlaying ? "Pause listening" : "Resume listening").accessibilityIdentifier("audioPlayPause")
                Button { session.next() } label: { Image(systemName: "forward.end.fill").frame(width: 36, height: 44) }
                    .disabled(session.passage == nil || session.state == .finished || session.state == .loading)
                    .accessibilityLabel("Next passage").accessibilityIdentifier("audioNext")
                if !textSize.isAccessibilitySize { markButton }
                Button { session.stop() } label: { Image(systemName: "xmark").frame(width: 32, height: 44) }
                    .accessibilityLabel("Stop listening").accessibilityIdentifier("stopListening")
            }
            #if DEBUG
            if UITesting.flag(.nowPlaying) {
                // Re-rendered on every session change, so the value tracks the system player.
                Text(session.state == .idle ? "" : " ").font(.system(size: 1)).frame(height: 1)
                    .accessibilityIdentifier("nowPlayingProbe").accessibilityValue(SystemNowPlayingPresenter.probe())
                // The system's Play command, as the Lock Screen sends it.
                Button("Remote play") { session.receiveRemote(.play) }.font(.system(size: 1)).frame(height: 1)
                    .accessibilityIdentifier("nowPlayingRemotePlay")
            }
            #endif
            if textSize.isAccessibilitySize {
                HStack(spacing: 8) {
                    caption.frame(maxWidth: .infinity, alignment: .leading)
                    markButton
                }
            } else {
                caption.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        .padding(.horizontal, 12).padding(.vertical, 8)
        .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 22))
        .overlay(RoundedRectangle(cornerRadius: 22).strokeBorder(theme.foreground.opacity(0.08)))
        .foregroundStyle(theme.foreground).tint(theme.accent)
        .accessibilityElement(children: .contain).accessibilityIdentifier("readerAudioPlayer")
        // The container's value mirrors the visible status ("Listening", "Paused", …)
        // so automation can wait for audible playback without changing the button labels.
        .accessibilityValue(portion == .pausedAtStop ? "Paused at today's stop" : status)
        .task(id: markFeedback?.id) {
            guard markFeedback != nil else { return }
            do { try await Task.sleep(for: .seconds(2.5)) } catch { return }
            markFeedback = nil
        }
    }
    /// Today's stop in the player: paused there with Keep listening; still to come, with
    /// "Pause there" unless the pause was chosen here; or past it. Nothing is spoken about it.
    @ViewBuilder private func portionRow(_ portion: ReaderPortionListen.Status) -> some View {
        switch portion {
        case .pausedAtStop:
            VStack(alignment: .leading, spacing: 8) {
                Text("Paused at today's stop").font(.subheadline.weight(.semibold))
                    .accessibilityIdentifier("portionListenStatus")
                Button(action: onKeepListening) {
                    Text("Keep listening").font(.headline)
                        .frame(maxWidth: .infinity, minHeight: 44)
                        .foregroundStyle(theme.onAccent)
                        .background(theme.accent, in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                }
                .buttonStyle(.plain)
                .accessibilityIdentifier("portionKeepListening")
            }
        case .willPause, .pauseThere, .past:
            HStack(spacing: 8) {
                Image(systemName: portion == .past ? "checkmark" : "pause.circle")
                    .foregroundStyle(theme.accent).accessibilityHidden(true)
                Text(portionText(portion)).font(.caption.weight(.semibold)).lineLimit(2).minimumScaleFactor(0.8)
                    .accessibilityIdentifier("portionListenStatus")
                Spacer(minLength: 0)
                if portion == .pauseThere {
                    Button("Pause there", action: onPauseThere)
                        .font(.caption.weight(.semibold))
                        .buttonStyle(.bordered)
                        .frame(minHeight: 44)
                        .accessibilityHint("Listen pauses once at today's stop.")
                        .accessibilityIdentifier("portionPauseThere")
                }
            }
        }
    }
    private func portionText(_ portion: ReaderPortionListen.Status) -> String {
        switch portion {
        case .pausedAtStop: return "Paused at today's stop"
        case .willPause: return "Listen will pause at today's stop"
        case .pauseThere: return "Today's stop is ahead"
        case .past: return session.isPlaying ? "Listening · past today's stop" : "Past today's stop"
        }
    }
    private var markButton: some View {
        Button(action: mark) { Image(systemName: "highlighter").frame(width: 44, height: 44) }
            .disabled(session.markPosition == nil)
            .accessibilityLabel("Mark this sentence")
            .accessibilityHint("Saves a highlight in Saved, under Highlights & notes, and in the Bookmarks tab.")
            .accessibilityIdentifier("markSpokenSentence")
    }
    @ViewBuilder private var caption: some View {
        if let error = session.error {
            VStack(alignment: .leading, spacing: 3) {
                Text(error).foregroundStyle(.red)
                if session.state == .failed, session.passage == nil {
                    Text("Go to a readable passage and start Listen again.")
                }
            }.font(.caption)
        } else if let feedback = markFeedback {
            Label(feedback.title, systemImage: feedback.saved ? "checkmark" : "exclamationmark.circle")
                .font(.caption).foregroundStyle(feedback.saved ? theme.accent : theme.foreground)
                .accessibilityIdentifier("spokenMarkFeedback")
        } else if let passage = session.passage {
            Text(passage.text).font(.caption).lineLimit(1).foregroundStyle(.secondary).accessibilityIdentifier("spokenPassage")
            #if DEBUG
                // Equal paragraphs still have distinct source locations.
                .accessibilityValue(UITesting.flag(.backgroundAudio) ? session.backgroundPlaybackTestEvidence
                    : UITesting.testID == nil ? "" : passage.locator)
            #endif
        }
    }
    private func mark() {
        guard let position = session.markPosition else { return }
        Task {
            let feedback: MarkFeedback
            do {
                try await onMark(position)
                feedback = MarkFeedback(title: "Highlight saved", saved: true)
            } catch {
                feedback = MarkFeedback(title: "Couldn’t save this sentence", saved: false)
            }
            markFeedback = feedback
            UIAccessibility.post(notification: .announcement, argument: feedback.title)
        }
    }
    private var status: String {
        switch session.state {
        case .idle: return "Read aloud"
        case .loading: return "Preparing audio…"
        case .playing: return "Listening"
        case .paused: return "Paused"
        case .finished: return "End of book"
        case .failed: return String(localized: "Could not play audio")
        }
    }
}

struct ReaderAudioSettings: View {
    @Environment(\.leafTheme) private var theme
    @ObservedObject var session: ReadAloudSession
    let onStart: () -> Void
    let onResume: () -> Void
    @State private var voices: [AppleReadingVoice] = []
    /// The speeds are not evenly spaced, so the slider moves through the list. Touching it without moving it picks nothing.
    private var speedPosition: Binding<Double> {
        Binding { Double(ListenSpeed.position(of: session.speed)) } set: {
            let speed = ListenSpeed.offered[min(max(Int($0.rounded()), 0), ListenSpeed.offered.count - 1)]
            if speed != session.speed { session.speed = speed }
        }
    }
    var body: some View {
        Form {
            Section {
                Button(action: onStart) { Label("Listen from this page", systemImage: "play.fill") }
                    .accessibilityIdentifier("listenFromPage")
                if session.bookmark != nil {
                    Button(action: onResume) { Label("Resume saved listening position", systemImage: "play.circle") }
                        .accessibilityIdentifier("resumeSavedListening")
                }
                if session.isPresented {
                    Button(session.isPlaying ? "Pause listening" : "Resume listening") { session.togglePlayback() }
                        .disabled(!session.canTogglePlayback)
                    Button("Stop listening") { session.stop() }
                }
            }.listRowBackground(theme.surface)
            Section {
                if !voices.isEmpty {
                    Picker("Voice", selection: $session.voice) {
                        Text("Automatic · best quality").tag("")
                        if !session.voice.isEmpty, !voices.contains(where: { $0.id == session.voice }) {
                            Text("Selected voice unavailable · using Automatic").tag(session.voice)
                        }
                        ForEach(voices) { voice in
                            Text("\(voice.name) · \(voice.qualityLabel) · \(Locale.current.localizedString(forIdentifier: voice.language) ?? voice.language)").tag(voice.id)
                        }
                    }.accessibilityIdentifier("listeningVoice")
                } else {
                    VStack(alignment: .leading, spacing: 6) {
                        Text("Download an Enhanced or Premium voice").font(.subheadline.weight(.semibold))
                        Text("Add a voice in Accessibility settings, then return to Leaf. Basic voices are not used.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }.accessibilityIdentifier("appleVoiceDownloadGuidance")
                }
                HStack { Text("Speed"); Spacer(); Text(session.speedLabel).monospacedDigit().foregroundStyle(.secondary).accessibilityIdentifier("listeningSpeedValue") }
                Slider(value: speedPosition, in: 0...Double(ListenSpeed.offered.count - 1), step: 1) { Text("Playback speed") }
                    .accessibilityValue(session.speedLabel)
                    .accessibilityIdentifier("listeningSpeedSlider")
                Toggle("Follow the spoken passage", isOn: $session.followsText)
                    .accessibilityIdentifier("followSpokenText")
            } header: { Text("Voice and speed") } footer: {
                Text("Only downloaded Enhanced and Premium Apple voices are used. Automatic prefers Premium for the text’s language. Add voices in Accessibility settings. Listening continues in the background, with play, pause and passage controls on the Lock Screen and in Control Center, which also show the chapter and an estimated time through it; your listening position is saved.")
            }.listRowBackground(theme.surface)
            Section {
                Text("Select text and choose Listen. Mark this sentence saves a highlight in Saved → Highlights & notes and in the Bookmarks tab.").font(.footnote).foregroundStyle(.secondary)
            }.listRowBackground(theme.surface)
        }.leafFormStyle().navigationTitle("Listen")
            .accessibilityIdentifier("listeningForm")
            .onAppear { voices = AppleVoiceCatalog.installed }
            .onChange(of: voices) { _, _ in session.checkVoice() }
            .onReceive(NotificationCenter.default.publisher(for: AVSpeechSynthesizer.availableVoicesDidChangeNotification)) { _ in
                voices = AppleVoiceCatalog.installed
            }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.willEnterForegroundNotification)) { _ in
                voices = AppleVoiceCatalog.installed
            }
    }
}
