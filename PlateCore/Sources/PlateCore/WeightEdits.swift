import Foundation

/// The result of carrying the user's manual weights across a re-analysis.
struct WeightCarryOver: Equatable {
    /// The new ingredient list, with the user's weights put back where they still apply.
    var items: [Ingredient]
    /// How many weights were kept.
    var kept = 0
    /// Edited ingredients the new analysis no longer lists, with the weight the
    /// user entered. Their edits could not be kept.
    var dropped: [Ingredient] = []

    /// - Parameters:
    ///   - fresh: the ingredients the new analysis returned.
    ///   - shown: the ingredients on screen, including the user's edits.
    ///   - original: the same list as the previous analysis returned it.
    ///
    /// An ingredient counts as edited when its weight differs from the original's.
    /// A new analysis gives every ingredient a new id, so edits are matched to
    /// the new list by name.
    init(fresh: [Ingredient], shown: [Ingredient], original: [Ingredient]) {
        items = fresh
        let originalGrams = Dictionary(original.map { ($0.id, $0.grams) }, uniquingKeysWith: { first, _ in first })
        var taken = Set<Int>()
        for edited in shown {
            guard let before = originalGrams[edited.id], before != edited.grams else { continue }
            let key = Self.key(edited.name)
            if let index = items.indices.first(where: { !taken.contains($0) && Self.key(items[$0].name) == key }) {
                items[index].grams = edited.grams
                taken.insert(index)
                kept += 1
            } else {
                dropped.append(edited)
            }
        }
    }

    private static func key(_ name: String) -> String {
        name.lowercased().split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }
}
