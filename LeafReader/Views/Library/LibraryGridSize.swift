import SwiftUI

enum LibraryGridSize: String, CaseIterable {
    static let defaultsKey = "library.gridSize"

    case large, medium, small

    var title: LocalizedStringKey {
        switch self {
        case .large: "Large covers"
        case .medium: "Medium covers"
        case .small: "Small covers"
        }
    }

    var columnSpacing: CGFloat {
        switch self {
        case .large: 24
        case .medium: 12
        case .small: 8
        }
    }

    var rowSpacing: CGFloat {
        switch self {
        case .large: 28
        case .medium: 20
        case .small: 16
        }
    }

    private var minimumCoverWidth: CGFloat {
        switch self {
        case .large: 145
        case .medium: 98
        case .small: 72
        }
    }

    /// Content width excludes the Library's 24-point margins on both sides.
    func columnCount(width: CGFloat, textSize: DynamicTypeSize) -> Int {
        let scale: CGFloat = textSize >= .accessibility3 ? 2 : textSize.isAccessibilitySize ? 1.5 : 1
        return max(1, Int((width + columnSpacing) / (minimumCoverWidth * scale + columnSpacing)))
    }

    func columns(width: CGFloat, textSize: DynamicTypeSize) -> [GridItem] {
        if self == .large, !textSize.isAccessibilitySize {
            return [GridItem(.adaptive(minimum: minimumCoverWidth, maximum: 195), spacing: columnSpacing, alignment: .top)]
        }
        return Array(repeating: GridItem(.flexible(minimum: 0), spacing: columnSpacing, alignment: .top),
                     count: columnCount(width: width, textSize: textSize))
    }
}
