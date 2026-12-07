import CoreGraphics
import Foundation

/// How a tab divides its space among its splits.
///
/// The tree is one split, or a stack of trees side by side or top to bottom, each with its share of the stack. A stack
/// never holds a stack on its own axis, so three splits side by side are one row with two dividers, and evening it
/// gives three equal columns. The tree is a value, so a tab animates any change to it by placing each split again.
struct SplitTree: Equatable, Codable, Sendable {
    /// Which way a stack runs: side by side, or top to bottom.
    enum Axis: String, Codable, Sendable { case horizontal, vertical }

    /// Which way focus moves between splits, and which edge of a split another lands on.
    enum Direction: Sendable { case left, right, up, down }

    enum Node: Equatable, Codable, Sendable {
        case split(UUID)
        case stack(Axis, [Part])
    }

    /// A tree in a stack, with its share of the stack's length. A stack's shares add up to one.
    struct Part: Equatable, Codable, Sendable {
        var node: Node
        var share: Double
    }

    /// A divider between two parts of a stack, named by its axis and the first split after it. Neither changes
    /// however the tree around it does, so a view follows the same divider through any change.
    struct Divider: Hashable, Sendable {
        let axis: Axis
        let next: UUID
    }

    /// Where each split and divider falls in a rect, on whole points.
    struct Frames: Equatable {
        var splits: [UUID: CGRect] = [:]
        var dividers: [Divider: CGRect] = [:]

        /// The split under a point, and the edge whose third of the split holds it, the nearest edge in a corner. The
        /// middle third has no edge.
        func edge(at point: CGPoint) -> (split: UUID, edge: Direction?)? {
            guard let (id, frame) = splits.first(where: { $0.value.contains(point) }) else { return nil }
            let distances: [(edge: Direction, distance: CGFloat)] = [
                (.left, (point.x - frame.minX) / frame.width), (.right, (frame.maxX - point.x) / frame.width),
                (.up, (point.y - frame.minY) / frame.height), (.down, (frame.maxY - point.y) / frame.height),
            ]
            let nearest = distances.min { $0.distance < $1.distance }!
            return (id, nearest.distance < 1.0 / 3 ? nearest.edge : nil)
        }
    }

    /// The half of a split's frame that another split dropped on its edge takes.
    static func half(of frame: CGRect, toward edge: Direction) -> CGRect {
        let (width, height) = (frame.width / 2, frame.height / 2)
        return switch edge {
        case .left: CGRect(x: frame.minX, y: frame.minY, width: width, height: frame.height)
        case .right: CGRect(x: frame.minX + width, y: frame.minY, width: width, height: frame.height)
        case .up: CGRect(x: frame.minX, y: frame.minY, width: frame.width, height: height)
        case .down: CGRect(x: frame.minX, y: frame.minY + height, width: frame.width, height: height)
        }
    }

    private(set) var root: Node

    init(_ split: UUID) { root = .split(split) }
    init(root: Node) { self.root = root }

    /// Every split in reading order, left to right and top to bottom.
    var splits: [UUID] { root.splits }

    func contains(_ id: UUID) -> Bool { root.splits.contains(id) }

    /// The split that takes `id`'s space as it closes, which is the one before it in its stack or, for the first, the
    /// one after it, with the stack's axis and whether `id` comes after that split. A lone split has none.
    func neighbor(takingSpaceOf id: UUID) -> (split: UUID, axis: Axis, after: Bool)? {
        root.neighbor(takingSpaceOf: id)
    }

    /// Opens `new` beside `target` on `axis`, after it or before it, in half of `target`'s space.
    mutating func insert(_ new: UUID, beside target: UUID, on axis: Axis, after: Bool = true) {
        guard contains(target), !contains(new) else { return }
        root = root.inserting(new, beside: target, on: axis, after: after)
    }

    /// Closes a split and shares its space among the rest of its stack, in proportion to what each had. A tab always
    /// holds one split, so the last one stays and this returns false for it.
    @discardableResult mutating func remove(_ id: UUID) -> Bool {
        guard contains(id), root != .split(id), let node = root.removing(id) else { return false }
        root = node
        return true
    }

    /// Moves a split onto another's edge, where it takes half that split's space, as dropping it there by its handle
    /// does.
    mutating func move(_ id: UUID, onto target: UUID, at edge: Direction) {
        guard id != target, contains(target), remove(id) else { return }
        insert(id, beside: target, on: edge == .left || edge == .right ? .horizontal : .vertical,
               after: edge == .right || edge == .down)
    }

    /// Moves a divider `distance` points from where it is in `bounds`, keeping each split at least `minimum` long. A
    /// divider that lands within `snap` points of halving the two splits beside it halves them.
    mutating func move(_ divider: Divider, by distance: CGFloat, in bounds: CGRect, spacing: CGFloat, minimum: CGFloat,
                       snap: CGFloat = 0) {
        root = root.moving(divider, by: distance, in: bounds, spacing: spacing, minimum: minimum, snap: snap)
    }

    /// Whether the two splits beside a divider share their space equally.
    func halves(_ divider: Divider) -> Bool {
        root.halves(divider)
    }

    /// The axis of the stack that holds a split, or nil for a lone split.
    func axis(of id: UUID) -> Axis? {
        root.axis(of: id)
    }

    /// Puts `new` in `old`'s place, with its share of the space.
    mutating func replace(_ old: UUID, with new: UUID) {
        guard contains(old), !contains(new) else { return }
        root = root.replacing(old, with: new)
    }

    /// Gives every part of the divider's stack the same share.
    mutating func even(_ divider: Divider) {
        root = root.evening(divider)
    }

    /// Places every split and divider in `bounds`, with `spacing` points for each divider.
    func frames(in bounds: CGRect, spacing: CGFloat) -> Frames {
        var frames = Frames()
        root.place(in: bounds, spacing: spacing, into: &frames)
        return frames
    }

    /// The split across the nearest edge from `id` in `direction`, choosing the one it overlaps most, and the first in
    /// reading order between equals.
    func neighbor(of id: UUID, toward direction: Direction) -> UUID? {
        let side = CGFloat(1 << 20)
        let frames = frames(in: CGRect(x: 0, y: 0, width: side, height: side), spacing: 0).splits
        guard let origin = frames[id] else { return nil }
        let tolerance: CGFloat = 0.5
        var best: (id: UUID, gap: CGFloat, overlap: CGFloat)?
        for candidate in splits where candidate != id {
            guard let frame = frames[candidate] else { continue }
            let gap: CGFloat, overlap: CGFloat
            switch direction {
            case .left: gap = origin.minX - frame.maxX
            case .right: gap = frame.minX - origin.maxX
            case .up: gap = origin.minY - frame.maxY
            case .down: gap = frame.minY - origin.maxY
            }
            switch direction {
            case .left, .right: overlap = min(origin.maxY, frame.maxY) - max(origin.minY, frame.minY)
            case .up, .down: overlap = min(origin.maxX, frame.maxX) - max(origin.minX, frame.minX)
            }
            guard gap > -tolerance, overlap > tolerance else { continue }
            if let current = best, gap > current.gap + tolerance
                || (abs(gap - current.gap) <= tolerance && overlap <= current.overlap) { continue }
            best = (candidate, gap, overlap)
        }
        return best?.id
    }
}

extension SplitTree.Node {
    var splits: [UUID] {
        switch self {
        case .split(let id): [id]
        case .stack(_, let parts): parts.flatMap(\.node.splits)
        }
    }

    fileprivate func neighbor(takingSpaceOf id: UUID) -> (split: UUID, axis: SplitTree.Axis, after: Bool)? {
        guard case .stack(let axis, let parts) = self else { return nil }
        if let index = parts.firstIndex(where: { $0.node == .split(id) }) {
            return index > 0
                ? (parts[index - 1].node.splits.last!, axis, true)
                : (parts[index + 1].node.splits.first!, axis, false)
        }
        return parts.lazy.compactMap { $0.node.neighbor(takingSpaceOf: id) }.first
    }

    fileprivate func inserting(_ new: UUID, beside target: UUID, on axis: SplitTree.Axis, after: Bool) -> Self {
        switch self {
        case .split(let id):
            guard id == target else { return self }
            let pair = [SplitTree.Part(node: self, share: 0.5), SplitTree.Part(node: .split(new), share: 0.5)]
            return .stack(axis, after ? pair : pair.reversed())
        case .stack(let own, var parts):
            if own == axis, let index = parts.firstIndex(where: { $0.node == .split(target) }) {
                parts[index].share /= 2
                parts.insert(SplitTree.Part(node: .split(new), share: parts[index].share), at: after ? index + 1 : index)
                return .stack(own, parts)
            }
            return .stack(own, parts.map {
                SplitTree.Part(node: $0.node.inserting(new, beside: target, on: axis, after: after), share: $0.share)
            })
        }
    }

    fileprivate func removing(_ id: UUID) -> Self? {
        switch self {
        case .split(let own):
            return own == id ? nil : self
        case .stack(let axis, let parts):
            let kept = parts.compactMap { part in part.node.removing(id).map { SplitTree.Part(node: $0, share: part.share) } }
            guard kept.count > 1 else { return kept.first?.node }
            let total = kept.reduce(0) { $0 + $1.share }
            return .stack(axis, kept.flatMap { part -> [SplitTree.Part] in
                let share = part.share / total
                // A stack left with one tree on this axis joins this one, so stacks keep alternating.
                if case .stack(axis, let inner) = part.node {
                    return inner.map { SplitTree.Part(node: $0.node, share: $0.share * share) }
                }
                return [SplitTree.Part(node: part.node, share: share)]
            })
        }
    }

    fileprivate func moving(_ divider: SplitTree.Divider, by distance: CGFloat, in rect: CGRect, spacing: CGFloat,
                            minimum: CGFloat, snap: CGFloat) -> Self {
        guard case .stack(let axis, var parts) = self else { return self }
        if axis == divider.axis, let next = parts.firstIndex(where: { $0.node.splits.first == divider.next }), next > 0 {
            let length = rect.length(on: axis) - spacing * CGFloat(parts.count - 1)
            guard length > 0 else { return self }
            let pair = parts[next - 1].share + parts[next].share
            let leadingLeast = min(parts[next - 1].node.minimumLength(on: axis, minimum, spacing) / length, pair / 2)
            let trailingLeast = min(parts[next].node.minimumLength(on: axis, minimum, spacing) / length, pair / 2)
            var leading = min(max(parts[next - 1].share + distance / length, leadingLeast), pair - trailingLeast)
            if abs(leading - pair / 2) * length <= snap { leading = pair / 2 }
            parts[next - 1].share = leading
            parts[next].share = pair - leading
            return .stack(axis, parts)
        }
        let rects = SplitTree.rects(of: parts, on: axis, in: rect, spacing: spacing)
        return .stack(axis, zip(parts, rects).map { part, rect in
            SplitTree.Part(node: part.node.moving(divider, by: distance, in: rect, spacing: spacing, minimum: minimum,
                                                  snap: snap),
                           share: part.share)
        })
    }

    fileprivate func halves(_ divider: SplitTree.Divider) -> Bool {
        guard case .stack(let axis, let parts) = self else { return false }
        if axis == divider.axis, let next = parts.firstIndex(where: { $0.node.splits.first == divider.next }), next > 0 {
            return abs(parts[next - 1].share - parts[next].share) < 1e-9
        }
        return parts.contains { $0.node.halves(divider) }
    }

    fileprivate func axis(of id: UUID) -> SplitTree.Axis? {
        guard case .stack(let axis, let parts) = self else { return nil }
        for part in parts {
            if part.node == .split(id) { return axis }
            if let inner = part.node.axis(of: id) { return inner }
        }
        return nil
    }

    fileprivate func replacing(_ old: UUID, with new: UUID) -> Self {
        switch self {
        case .split(let id): id == old ? .split(new) : self
        case .stack(let axis, let parts):
            .stack(axis, parts.map { SplitTree.Part(node: $0.node.replacing(old, with: new), share: $0.share) })
        }
    }

    fileprivate func evening(_ divider: SplitTree.Divider) -> Self {
        guard case .stack(let axis, let parts) = self else { return self }
        if axis == divider.axis, parts.dropFirst().contains(where: { $0.node.splits.first == divider.next }) {
            return .stack(axis, parts.map { SplitTree.Part(node: $0.node, share: 1 / Double(parts.count)) })
        }
        return .stack(axis, parts.map { SplitTree.Part(node: $0.node.evening(divider), share: $0.share) })
    }

    /// The least length this tree can take on `axis` with each split at least `minimum` long.
    private func minimumLength(on axis: SplitTree.Axis, _ minimum: CGFloat, _ spacing: CGFloat) -> CGFloat {
        switch self {
        case .split: minimum
        case .stack(let own, let parts) where own == axis:
            parts.reduce(spacing * CGFloat(parts.count - 1)) { $0 + $1.node.minimumLength(on: axis, minimum, spacing) }
        case .stack(_, let parts):
            parts.map { $0.node.minimumLength(on: axis, minimum, spacing) }.max() ?? minimum
        }
    }

    fileprivate func place(in rect: CGRect, spacing: CGFloat, into frames: inout SplitTree.Frames) {
        switch self {
        case .split(let id):
            frames.splits[id] = rect
        case .stack(let axis, let parts):
            let rects = SplitTree.rects(of: parts, on: axis, in: rect, spacing: spacing)
            for (index, (part, partRect)) in zip(parts, rects).enumerated() {
                part.node.place(in: partRect, spacing: spacing, into: &frames)
                guard index > 0, let next = part.node.splits.first else { continue }
                let divider = SplitTree.Divider(axis: axis, next: next)
                frames.dividers[divider] = switch axis {
                case .horizontal: CGRect(x: partRect.minX - spacing, y: rect.minY, width: spacing, height: rect.height)
                case .vertical: CGRect(x: rect.minX, y: partRect.minY - spacing, width: rect.width, height: spacing)
                }
            }
        }
    }
}

extension SplitTree {
    /// Divides a stack's rect among its parts, each starting and ending on a whole point and the last ending at the
    /// rect's edge, with `spacing` between each two.
    fileprivate static func rects(of parts: [Part], on axis: Axis, in rect: CGRect, spacing: CGFloat) -> [CGRect] {
        let start = axis == .horizontal ? rect.minX : rect.minY
        let length = rect.length(on: axis) - spacing * CGFloat(parts.count - 1)
        var rects: [CGRect] = []
        var position = start
        var through = 0.0
        for (index, part) in parts.enumerated() {
            through += part.share
            let end = index == parts.count - 1
                ? start + rect.length(on: axis)
                : start + (length * through).rounded() + spacing * CGFloat(index)
            let size = max(end - position, 0)
            rects.append(axis == .horizontal
                ? CGRect(x: position, y: rect.minY, width: size, height: rect.height)
                : CGRect(x: rect.minX, y: position, width: rect.width, height: size))
            position = end + spacing
        }
        return rects
    }
}

extension CGRect {
    fileprivate func length(on axis: SplitTree.Axis) -> CGFloat {
        axis == .horizontal ? width : height
    }
}
