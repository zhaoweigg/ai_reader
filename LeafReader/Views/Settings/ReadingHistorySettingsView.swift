import SwiftUI

extension EnvironmentValues {
    /// Reading statistics, for the screens: settings, the receipt and the switches. Nil in previews.
    @Entry var readingHistory: (any ReadingHistoryQuerying)? = nil
}
