import Foundation

/// Selection follows stable IDs, never list offsets that can change as meetings reload.
public struct MeetingPaletteSelection: Equatable, Sendable {
    public enum Item: Hashable, Sendable {
        case meeting(String)
        case command(String)
    }

    private var selected: Item?
    private var selectionQuery: String?

    public init() {}

    public func active(query: String, items: [Item]) -> Item? {
        if query == selectionQuery, let selected, items.contains(selected) {
            return selected
        }
        // Return can open a search result, but must never start recording implicitly.
        guard !query.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              case let .meeting(id)? = items.first else { return nil }
        return .meeting(id)
    }

    public mutating func move(forward: Bool, query: String, items: [Item]) {
        let current = active(query: query, items: items)
        selectionQuery = query
        guard let current, let index = items.firstIndex(of: current) else {
            selected = forward ? items.first : items.last
            return
        }
        let next = index + (forward ? 1 : -1)
        selected = items[items.indices.contains(next) ? next : (forward ? 0 : items.count - 1)]
    }
}
