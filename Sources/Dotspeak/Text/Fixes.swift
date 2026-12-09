import Foundation

/// What putting a dictation right by hand teaches: the words that were changed, as the dictionary keeps them.
enum Fixes {
    /// One thing that was put right.
    struct Change: Equatable {
        /// What was typed: "pria".
        var heard: String
        /// What it was changed to: "Priya".
        var write: String
        /// Whether it reads as a name or a term, which is worth keeping. "their" put right to "there" is
        /// not: kept, it would change every "their" from then on.
        var likely: Bool
    }

    /// The most words on either side of one change. More than that is a rewrite and teaches nothing.
    static let longest = 3
    /// The most changes that are offered from one text.
    static let most = 5

    private struct Word {
        /// The word with the marks around it taken off: "Priya" of "Priya,".
        var core: String
        /// Whether it begins a sentence, where a capital says nothing about the word.
        var first: Bool
    }

    private static let enders: Set<Character> = [".", "!", "?", "…", "。", "！", "？"]

    private static func words(_ text: String) -> [Word] {
        var result: [Word] = []
        var first = true
        for raw in text.split(whereSeparator: \.isWhitespace) {
            let core = String(raw).trimmingCharacters(in: .punctuationCharacters.union(.symbols))
            if !core.isEmpty { result.append(Word(core: core, first: first)) }
            if let last = raw.last, enders.contains(last) { first = true } else if !core.isEmpty { first = false }
        }
        return result
    }

    /// Whether a word carries a capital that is its own: one past its first letter, or a first one that
    /// does not come from beginning a sentence.
    private static func named(_ word: Word) -> Bool {
        let letters = Array(word.core)
        if letters.dropFirst().contains(where: \.isUppercase) { return true }
        return !word.first && letters.first?.isUppercase == true
    }

    /// The words that differ between what was typed and what it was put right to: a word or a few changed
    /// for a word or a few. Words that were only added or taken out teach nothing.
    static func changes(from old: String, to new: String) -> [Change] {
        let a = words(old), b = words(new)
        guard !a.isEmpty, !b.isEmpty, a.count * b.count <= 4_000_000 else { return [] }
        let same: (Int, Int) -> Bool = { a[$0].core.lowercased() == b[$1].core.lowercased() }
        // The longest run of words the two share, by the table of how much the ends of each have in common.
        var table = [[Int]](repeating: [Int](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                table[i][j] = same(i, j) ? table[i + 1][j + 1] + 1 : max(table[i + 1][j], table[i][j + 1])
            }
        }
        var result: [Change] = []
        func add(_ heard: [Word], _ write: [Word]) {
            guard !heard.isEmpty, !write.isEmpty, heard.count <= longest, write.count <= longest else { return }
            let said = heard.map(\.core).joined(separator: " ").lowercased()
            let wanted = write.map(\.core).joined(separator: " ")
            // A number written out or a mark changed is the rules' business, not a word to learn.
            guard said.contains(where: \.isLetter), wanted.contains(where: \.isLetter) else { return }
            let likely = write.contains(where: named)
            // The same letters with other capitals are a word to learn only when the capitals are its own.
            if said == wanted.lowercased(), !likely { return }
            let change = Change(heard: said, write: wanted, likely: likely)
            if !result.contains(where: { $0.heard == change.heard && $0.write == change.write }) { result.append(change) }
        }
        var i = 0, j = 0
        var gone: [Word] = [], come: [Word] = []
        while i < a.count || j < b.count {
            if i < a.count, j < b.count, same(i, j) {
                add(gone, come)
                gone = []
                come = []
                if a[i].core != b[j].core { add([a[i]], [b[j]]) }
                i += 1
                j += 1
            } else if j >= b.count || (i < a.count && table[i + 1][j] >= table[i][j + 1]) {
                gone.append(a[i])
                i += 1
            } else {
                come.append(b[j])
                j += 1
            }
        }
        add(gone, come)
        return Array(result.prefix(most))
    }

    /// The dictionary with what was learnt added: a word it has already gains another way it is heard.
    static func learn(_ changes: [Change], into terms: [Term]) -> [Term] {
        var terms = terms
        for change in changes {
            let heard = change.heard.lowercased() == change.write.lowercased() ? [] : [change.heard]
            // What is already heard as something else stays that.
            if let said = heard.first, terms.contains(where: { $0.heard.contains { $0.lowercased() == said } }) { continue }
            if let index = terms.firstIndex(where: { $0.write == change.write }) {
                terms[index].heard += heard
            } else {
                terms.insert(Term(write: change.write, heard: heard), at: 0)
            }
        }
        return terms
    }
}
