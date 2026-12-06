import SwiftUI

// How the chat history follows a streaming reply, pauses for the reader's own
// scrolling, and how tall the panel may be. The panel itself is ReaderChatPanel.

struct ChatScrollFollowing: Equatable {
    private(set) var followsLatest = true
    private var dragging = false
    private var atBottom = true
    /// Far enough from the newest text that a way back to it is offered.
    private(set) var isAwayFromLatest = false
    /// Set by `hold`. The tap that opened something ends like a drag that never moved,
    /// which must not resume following while the bottom is still in view.
    private var held = false

    /// The reader's finger or momentum is moving the history.
    var isScrolling: Bool { dragging }

    mutating func beginDragging() { dragging = true; followsLatest = false; held = false }
    mutating func endDragging() { dragging = false; followsLatest = atBottom && !held }
    mutating func updateBottomDistance(_ distance: CGFloat) {
        updateAtBottom(distance <= 4)
    }
    mutating func updateAtBottom(_ atBottom: Bool) {
        self.atBottom = atBottom
        // Appending text can move the bottom away. Only a user drag pauses
        // following; reaching the bottom again resumes it, including momentum.
        if !dragging, atBottom { followsLatest = true; held = false }
    }
    mutating func updateAway(_ away: Bool) { isAwayFromLatest = away }
    mutating func resume() { followsLatest = true; isAwayFromLatest = false; held = false }
    /// The reader opened something inside the history to read it: what unfolds below
    /// must not be followed. Reaching the bottom again resumes following.
    mutating func hold() { followsLatest = false; held = true }
}

/// A change of height inside the history that the reader asked for, such as opening a
/// reply's passages. The history stays where it is through the change and then rises
/// only as far as it takes to show what opened, never carrying its opener out of view.
struct ChatHistoryHold: Equatable {
    /// Counts the changes: each new value is one.
    var count = 0
    /// Top and bottom, in the history's viewport, of the control that opened content
    /// below itself; nil when nothing needs bringing into view.
    var opener: ClosedRange<CGFloat>?
    /// How far to raise the history after `growth` points opened below the opener.
    func rise(growth: CGFloat, viewport: CGFloat) -> CGFloat {
        guard let opener else { return 0 }
        return max(0, min(opener.upperBound + growth - viewport, opener.lowerBound))
    }
}

struct ChatHistoryAtBottom: PreferenceKey {
    static var defaultValue: Bool? = nil
    static func reduce(value: inout Bool?, nextValue: () -> Bool?) { value = nextValue() ?? value }
}

enum ReaderChatSizing {
    static let dockedReadingFraction = 0.36
    static func bounds(fullHeight: CGFloat, availableHeight: CGFloat, composing: Bool, hasSelection: Bool, hasStatus: Bool = false) -> ClosedRange<CGFloat> {
        let usable = max(0, availableHeight - 16)
        // Leave actual book text above an expanded portrait composer, rather
        // than just the status area or the chapter's top whitespace.
        let bookReserve = composing && fullHeight >= 500 ? min(220, fullHeight * 0.26, max(0, usable - 176)) : 0
        let maximum = min(fullHeight * 0.85, usable * 0.88, max(0, usable - bookReserve))
        // A stopped reply's notice and Retry row must not consume every
        // message line in a compact landscape panel.
        let minimum: CGFloat = composing ? (fullHeight < 500 ? 176 : (hasSelection ? 256 : 224)) : (fullHeight < 500 ? (hasStatus ? 176 : 132) : (hasSelection ? 260 : 200))
        let lower = min(minimum, maximum)
        return lower...maximum
    }
    static func height(fraction: Double, fullHeight: CGFloat, availableHeight: CGFloat, composing: Bool, hasSelection: Bool, hasStatus: Bool = false) -> CGFloat {
        let limits = bounds(fullHeight: fullHeight, availableHeight: availableHeight, composing: composing, hasSelection: hasSelection, hasStatus: hasStatus)
        let desired: CGFloat
        if composing, !fraction.isFinite || fraction <= 0 {
            desired = max(limits.lowerBound, min(fullHeight / 3, availableHeight * 0.5))
        } else { desired = fullHeight * CGFloat(fraction.isFinite && fraction > 0 ? fraction : 1.0 / 3) }
        return min(limits.upperBound, max(limits.lowerBound, desired))
    }
}

struct ChatHistoryFollowsLatest: ViewModifier {
    let following: Bool
    let paused: Bool
    var held = ChatHistoryHold()
    func body(content: Content) -> some View {
        if #available(iOS 18, *) { content.modifier(ChatHistoryFollowing(following: following, paused: paused, held: held)) }
        else { content }
    }
}

struct ChatHistoryInteraction: ViewModifier {
    @Binding var following: ChatScrollFollowing
    @GestureState private var dragging = false

    static var usesNativeTracking: Bool {
        guard #available(iOS 18, *) else { return false }
        #if DEBUG
        return !UITesting.flag(.chatScrollLegacy)
        #else
        return true
        #endif
    }

    func body(content: Content) -> some View {
        if #available(iOS 18, *), Self.usesNativeTracking {
            content
                // Only crossing the bottom threshold changes follow state.
                // Publishing every pixel invalidates the chat during the swipe.
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.height + geometry.contentInsets.bottom - geometry.contentOffset.y - geometry.containerSize.height <= 4
                } action: { _, atBottom in following.updateAtBottom(atBottom) }
                // Past a few lines, not at the first pixel of a drag.
                .onScrollGeometryChange(for: Bool.self) { geometry in
                    geometry.contentSize.height + geometry.contentInsets.bottom - geometry.contentOffset.y - geometry.containerSize.height > 120
                } action: { _, away in following.updateAway(away) }
                .onScrollPhaseChange { _, phase, context in
                    switch phase {
                    case .tracking, .interacting, .decelerating: following.beginDragging()
                    case .idle:
                        let geometry = context.geometry
                        following.updateBottomDistance(geometry.contentSize.height + geometry.contentInsets.bottom - geometry.contentOffset.y - geometry.containerSize.height)
                        following.endDragging()
                    case .animating: break
                    @unknown default: break
                    }
                }
        } else {
            content
                .simultaneousGesture(DragGesture(minimumDistance: 8)
                    .updating($dragging) { _, dragging, _ in dragging = true })
                .onChange(of: dragging) { _, dragging in
                    // Let the final content-offset preference arrive first.
                    if dragging { following.beginDragging() }
                    else { DispatchQueue.main.async { following.endDragging() } }
                }
        }
    }
}

/// Keeps the newest line visible while following. A bottom-edge scroll
/// position stays pinned in the same layout pass as the reply grows, so the
/// history no longer trails a line behind, catches up in jumps, or overshoots
/// and snaps back. Growth re-pins it after the reader returns to the bottom
/// (a no-op while pinned). Not animated: a programmatic slide is read as the
/// reader scrolling, and re-pinning on that would feed back.
@available(iOS 18, *)
private struct ChatHistoryFollowing: ViewModifier {
    let following: Bool
    let paused: Bool
    let held: ChatHistoryHold
    @State private var position = ScrollPosition(edge: .bottom)
    @State private var offset = Offset()

    /// Read only when pausing; publishing every pixel would invalidate the chat.
    private final class Offset {
        var y: CGFloat = 0
        /// Where the history was when something inside it was about to change height.
        var held: (y: CGFloat, at: Date, hold: ChatHistoryHold)?
    }

    private struct Extent: Equatable {
        var contentHeight: CGFloat
        var gap: CGFloat
        var container: CGFloat
    }

    func body(content: Content) -> some View {
        content
            .scrollPosition($position)
            .onScrollGeometryChange(for: CGFloat.self) { $0.contentOffset.y } action: { [offset] _, y in offset.y = y }
            .onScrollGeometryChange(for: Extent.self) { geometry in
                Extent(contentHeight: geometry.contentSize.height,
                       gap: geometry.contentSize.height + geometry.contentInsets.bottom - geometry.contentOffset.y - geometry.containerSize.height,
                       container: geometry.containerSize.height)
            } action: { [offset] old, new in
                // Something the reader opened unfolded: the history goes back to where
                // it was, in case its bottom edge was followed in that layout pass.
                if let held = offset.held {
                    if Date().timeIntervalSince(held.at) >= 0.5 { offset.held = nil }
                    else if abs(new.contentHeight - old.contentHeight) > 0.5 {
                        offset.held = nil
                        let growth = new.contentHeight - old.contentHeight
                        if growth > 0 { position.scrollTo(y: held.y + held.hold.rise(growth: growth, viewport: new.container)) }
                        return
                    }
                }
                // Only when growth left the newest line below the bottom: a pinned
                // history needs no change, and a collapsed panel has no bottom to follow.
                guard new.contentHeight > old.contentHeight + 0.5, new.gap > 1, new.container > 40, following, !paused else { return }
                position.scrollTo(edge: .bottom)
            }
            .onChange(of: paused) { _, paused in
                // Selected text must not move under its handles while the reply grows.
                if paused { position.scrollTo(y: offset.y) }
            }
            // A bottom-edge position would keep the bottom in view and carry the row
            // the reader just opened out of sight.
            .onChange(of: held) { _, held in offset.held = (offset.y, Date(), held); position.scrollTo(y: offset.y) }
    }
}
