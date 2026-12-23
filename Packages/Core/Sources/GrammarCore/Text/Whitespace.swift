import Foundation

extension String {
    /// Every run of whitespace as one space, for comparisons only.
    var collapsingWhitespace: String { replacingOccurrences(of: "\\s+", with: " ", options: .regularExpression) }
}
