import Foundation

/// Word n-gram ("shingle") overlap, the measure the similarity check uses to compare a sentence with a source's
/// title and abstract. Lowercased words, punctuation dropped.
public enum Shingles {
    public static func words(_ s: String) -> [String] {
        s.lowercased().split { !($0.isLetter || $0.isNumber) }.map(String.init)
    }

    public static func set(_ s: String, n: Int) -> Set<[String]> {
        let w = words(s)
        guard w.count >= n else { return w.isEmpty ? [] : [w] }
        return Set((0...(w.count - n)).map { Array(w[$0..<($0 + n)]) })
    }

    /// The share of `sentence`'s shingles found in `source`, 0…1 (containment, not Jaccard: a short sentence copied
    /// from a long abstract scores 1).
    public static func containment(of sentence: String, in source: String, n: Int = 4) -> Double {
        let a = set(sentence, n: n)
        guard !a.isEmpty else { return 0 }
        return Double(a.intersection(set(source, n: n)).count) / Double(a.count)
    }
}
