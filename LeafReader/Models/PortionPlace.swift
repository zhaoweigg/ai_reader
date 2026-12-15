import Foundation

/// A place in a book for Today's portion: where a portion starts, where it stops, or where reading reached.
struct PortionPlace: Codable, Equatable {
    /// Flowing text: a collapsed CFI. PDF: `pdf:<page index from 0>`.
    var locator: String
    /// The book fraction there, 0...1, by the measure behind the percent the reader shows.
    var progress: Double
}
