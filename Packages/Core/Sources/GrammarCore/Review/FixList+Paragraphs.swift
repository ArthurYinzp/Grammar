import Foundation

extension FixList {
    /// The text was rearranged without edits inside what stays: `place` gives each fix's new range in `newText`
    /// (same length), or nil when its text left (it leaves the list). Fixes keep their order and state. Returns
    /// where each kept fix went (old index → new index).
    @discardableResult
    public mutating func relocate(to newText: String, _ place: (NSRange) -> NSRange?) -> [Int: Int] {
        let oldCurrent = current
        var kept: [Fix] = []
        var newIndex: [Int: Int] = [:]
        for (i, var f) in fixes.enumerated() {
            let r = f.currentRange
            guard let to = place(r), to.length == r.length else {
                if f.status == .applied { retiredApplied += 1 }
                if f.status == .skipped { retiredSkipped += 1 }
                continue
            }
            f.edit.range.location = to.location
            newIndex[i] = kept.count
            kept.append(f)
        }
        text = newText
        fixes = kept
        if let oldCurrent { current = newIndex[oldCurrent] ?? nearestPending(to: 0) }
        return newIndex
    }

    /// Carries the list over when the text is a document of paragraphs that are known by identity (one field per
    /// paragraph, `SegmentMap`): `oldIDs` / `newIDs` name each paragraph of `old` (whose text must be `text`) and
    /// `new`; an equal id is the same paragraph. Paragraphs can come and go at any point (an app that lists only
    /// the paragraphs on screen changes them while scrolling).
    ///
    /// A text diff over the whole document can't do this: repeated text lines up with the wrong paragraph, and a
    /// fix would follow it there. Here a fix stays with its paragraph: an edit inside a paragraph that stayed is
    /// one `textEdited` change in that paragraph; a fix in a paragraph that left goes (or is parked, see
    /// `parksDeparted`). Nil, changing nothing, when `old` isn't `text` or the paragraphs that stayed changed
    /// their order.
    @discardableResult
    public mutating func followParagraphs(from old: SegmentMap, ids oldIDs: [Int], to new: SegmentMap,
                                          ids newIDs: [Int]) -> [Int: Int]? {
        guard old.text == text, oldIDs.count == old.segments.count, newIDs.count == new.segments.count else { return nil }
        var newPosition: [Int: Int] = [:]
        for (n, id) in newIDs.enumerated() where newPosition[id] == nil { newPosition[id] = n }
        let pairs = oldIDs.enumerated().compactMap { o, id in newPosition[id].map { (o: o, n: $0) } }
        guard zip(pairs, pairs.dropFirst()).allSatisfy({ $0.n < $1.n }),
              Set(pairs.map(\.n)).count == pairs.count else { return nil }

        var remap = Dictionary(uniqueKeysWithValues: fixes.indices.map { ($0, $0) })
        func then(_ step: [Int: Int]) {
            remap = remap.compactMapValues { step[$0] }
        }
        // Edits inside paragraphs that stayed, the last first, so the ranges of earlier ones hold.
        var working = old
        for (o, n) in pairs.reversed() {
            guard let local = TextChange.between(working.segments[o], new.segments[n]),
                  let at = working.documentRange(segment: o, local.range) else { continue }
            guard let step = textEdited(TextChange(range: at, replacement: local.replacement)) else { return nil }
            then(step)
            working = working.replacing(segment: o, with: new.segments[n])
        }
        // Paragraphs that came or went: each fix moves with its paragraph, or leaves with it.
        var target: [Int: Int] = [:]
        for p in pairs { target[p.o] = p.n }
        if parksDeparted { park(departedFrom: working, staying: target) }
        then(relocate(to: new.text) { r in
            guard let (o, local) = working.local(r), let n = target[o] else { return nil }
            return new.documentRange(segment: n, local)
        })
        if !parked.isEmpty { then(adoptParked(in: new)) }
        return remap
    }

    // MARK: - Fixes of paragraphs that left the screen

    /// The pending fixes of a paragraph that left the screen, kept for when it comes back (ranges local to it).
    struct ParkedParagraph: Equatable, Sendable {
        var text: String
        var fixes: [Fix]
    }

    /// Pending fixes waiting for their paragraph to come back.
    public var parkedCount: Int { parked.reduce(0) { $0 + $1.fixes.count } }

    /// Forgets the parked fixes and stops parking.
    public mutating func dropParked() {
        parked = []
        parksDeparted = false
    }

    private mutating func park(departedFrom doc: SegmentMap, staying target: [Int: Int]) {
        var groups: [Int: [Fix]] = [:]
        for f in fixes where f.status == .pending {
            guard let (o, local) = doc.local(f.edit.range), target[o] == nil else { continue }
            var fix = f
            fix.edit.range = local
            groups[o, default: []].append(fix)
        }
        for (o, fs) in groups.sorted(by: { $0.key < $1.key }) {
            let text = doc.segments[o]
            // Only a paragraph that is the only one with this text (in the document it left, and among the parked
            // ones) can be told apart when it returns.
            let sameInDocument = doc.segments.lazy.filter { $0 == text }.count
            let clash = parked.contains { $0.text == text }
            if clash { parked.removeAll { $0.text == text } }
            guard sameInDocument == 1, !clash, text.rangeOfCharacter(from: .letters) != nil else { continue }
            parked.append(ParkedParagraph(text: text, fixes: fs))
        }
    }

    /// Puts parked fixes into the paragraphs of `new` that hold exactly their text (once). Returns where each fix
    /// of the list went (old index → new index).
    private mutating func adoptParked(in new: SegmentMap) -> [Int: Int] {
        var added: [Fix] = []
        parked.removeAll { p in
            let at = new.segments.indices.filter { new.segments[$0] == p.text }
            guard at.count == 1 else { return false }
            let ns = new.text as NSString
            for var f in p.fixes {
                f.edit.range.location += new.ranges[at[0]].location
                guard NSMaxRange(f.edit.range) <= ns.length, ns.substring(with: f.edit.range) == f.edit.original else { continue }
                added.append(f)
            }
            return true
        }
        guard !added.isEmpty else { return Dictionary(uniqueKeysWithValues: fixes.indices.map { ($0, $0) }) }
        var step: [Int: Int] = [:]
        var merged: [Fix] = []
        var pending = added.sorted { $0.edit.range.location < $1.edit.range.location }[...]
        for (i, f) in fixes.enumerated() {
            while let a = pending.first, a.edit.range.location < f.edit.range.location {
                merged.append(a)
                pending = pending.dropFirst()
            }
            step[i] = merged.count
            merged.append(f)
        }
        merged.append(contentsOf: pending)
        fixes = merged
        if let c = current { current = step[c] } else { current = merged.firstIndex { $0.status == .pending } }
        return step
    }
}
