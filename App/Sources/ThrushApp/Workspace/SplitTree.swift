import CoreGraphics
import Foundation

/// How a tab divides its space among its splits.
///
/// The tree is one split, or a stack of trees side by side or top to bottom, each with its share of the stack. A stack
/// never holds a stack on its own axis, so three splits side by side are one row with two dividers, and evening it
/// gives three equal columns. The tree is a value, so a tab animates any change to it by placing each split again.
package struct SplitTree: Equatable, Codable, Sendable {
    /// Which way a stack runs: side by side, or top to bottom.
    package enum Axis: Sendable { case horizontal, vertical }

    /// Which way focus moves between splits, and which edge of a split another lands on.
    package enum Direction: Sendable {
        case left, right, up, down

        var opposite: Direction {
            switch self {
            case .left: .right
            case .right: .left
            case .up: .down
            case .down: .up
            }
        }
    }

    enum Node: Equatable, Sendable {
        case split(UUID)
        case stack(Axis, [Part])
    }

    /// A tree in a stack, with its share of the stack's length. A stack's shares add up to one.
    struct Part: Equatable, Sendable {
        var node: Node
        var share: Double
    }

    /// A divider between two parts of a stack, named by its axis and the first split after it. Neither changes
    /// however the tree around it does, so a view follows the same divider through any change.
    package struct Divider: Hashable, Sendable {
        let axis: Axis
        let next: UUID
    }

    /// Where dividers meet: a divider, and each divider that ends on it at the same point. Dividers keep their names
    /// as they move, so a view follows the same corner through a drag.
    package struct Corner: Hashable, Sendable {
        let across: Divider
        let ending: [Divider]

        /// Every divider a drag at the corner moves.
        package var dividers: [Divider] { [across] + ending }

        /// The corner's name while a drag moves it, which holds even if the dividers that ended together part.
        var id: [Divider] { [across, ending[0]] }
    }

    /// Where each split and divider falls in a rect, on whole points.
    package struct Frames: Equatable {
        package var splits: [UUID: CGRect] = [:]
        package var dividers: [Divider: CGRect] = [:]

        /// Each corner, at the point where its dividers' lines meet.
        package var corners: [Corner: CGPoint] {
            var ends: [Divider: [(point: CGPoint, divider: Divider)]] = [:]
            for (divider, frame) in dividers {
                let isColumn = divider.axis == .horizontal
                let points = isColumn
                    ? [CGPoint(x: frame.midX, y: frame.minY), CGPoint(x: frame.midX, y: frame.maxY)]
                    : [CGPoint(x: frame.minX, y: frame.midY), CGPoint(x: frame.maxX, y: frame.midY)]
                for end in points {
                    // A divider stops where the line of the one across it starts.
                    guard let (across, line) = dividers.first(where: {
                        $0.key.axis != divider.axis && $0.value.insetBy(dx: -1, dy: -1).contains(end)
                    }) else { continue }
                    let point = isColumn ? CGPoint(x: end.x, y: line.midY) : CGPoint(x: line.midX, y: end.y)
                    ends[across, default: []].append((point, divider))
                }
            }
            var corners: [Corner: CGPoint] = [:]
            for (across, ends) in ends {
                // Dividers that end on the same point from either side make one corner, where four splits meet.
                var points: [(point: CGPoint, ending: [Divider])] = []
                for end in ends {
                    if let index = points.firstIndex(where: { $0.point == end.point }) {
                        points[index].ending.append(end.divider)
                    } else {
                        points.append((end.point, [end.divider]))
                    }
                }
                for (point, ending) in points {
                    corners[Corner(across: across, ending: ending.sorted { $0.next.uuidString < $1.next.uuidString })] =
                        point
                }
            }
            return corners
        }

        /// Whether a divider's top or leading end and its bottom or trailing end each meet another divider, where it
        /// runs on at full strength, rather than the window's edge or the strip, where it stops short.
        package func joins(_ divider: Divider) -> (start: Bool, end: Bool) {
            guard let frame = dividers[divider] else { return (false, false) }
            let ends = corners.filter { $0.key.ending.contains(divider) }.map(\.value)
            let isColumn = divider.axis == .horizontal
            return (ends.contains { isColumn ? $0.y < frame.midY : $0.x < frame.midX },
                    ends.contains { isColumn ? $0.y > frame.midY : $0.x > frame.midX })
        }

        /// The divider along the edge of split `id` that faces `direction`, or nil where that edge is the tab's.
        func divider(along id: UUID, facing direction: Direction) -> Divider? {
            guard let frame = splits[id] else { return nil }
            return dividers.first { divider, line in
                switch direction {
                case .left, .right:
                    divider.axis == .horizontal && line.minY < frame.maxY && frame.minY < line.maxY
                        && abs(direction == .left ? line.maxX - frame.minX : line.minX - frame.maxX) < 0.5
                case .up, .down:
                    divider.axis == .vertical && line.minX < frame.maxX && frame.minX < line.maxX
                        && abs(direction == .up ? line.maxY - frame.minY : line.minY - frame.maxY) < 0.5
                }
            }?.key
        }

        /// The first split in reading order along a divider's side toward `direction`.
        func split(beside divider: Divider, toward direction: Direction) -> UUID? {
            guard let line = dividers[divider] else { return nil }
            return splits.filter { _, frame in
                switch direction {
                case .left, .right:
                    line.minY < frame.maxY && frame.minY < line.maxY
                        && abs(direction == .left ? frame.maxX - line.minX : frame.minX - line.maxX) < 0.5
                case .up, .down:
                    line.minX < frame.maxX && frame.minX < line.maxX
                        && abs(direction == .up ? frame.maxY - line.minY : frame.minY - line.maxY) < 0.5
                }
            }
            .min { ($0.value.minY, $0.value.minX) < ($1.value.minY, $1.value.minX) }?.key
        }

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
        insert(SplitTree(new), beside: target, on: axis, after: after)
    }

    /// Opens another tree's splits beside `target` on `axis`, arranged in half of `target`'s space as they were in
    /// theirs.
    mutating func insert(_ tree: SplitTree, beside target: UUID, on axis: Axis, after: Bool = true) {
        guard contains(target), !tree.splits.contains(where: contains) else { return }
        root = root.inserting(tree.root, beside: target, on: axis, after: after)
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
        guard contains(id) else { return }
        move(SplitTree(id), onto: target, at: edge)
    }

    /// Moves a tree's splits onto a split's edge, where they take half its space arranged as they are in `tree`, as
    /// dropping a split or a tab there does. Any of them this tree holds leave their places first.
    mutating func move(_ tree: SplitTree, onto target: UUID, at edge: Direction) {
        guard !tree.contains(target) else { return }
        var moved = self
        for id in tree.splits where moved.contains(id) {
            guard moved.remove(id) else { return }
        }
        moved.insert(tree, beside: target, on: edge == .left || edge == .right ? .horizontal : .vertical,
                     after: edge == .right || edge == .down)
        self = moved
    }

    /// Whether two trees hold the same splits in the same stacks, whatever share each has.
    func isArranged(like other: SplitTree) -> Bool {
        root.isArranged(like: other.root)
    }

    /// Moves a divider `distance` points from where it is in `bounds`, keeping each split at least `minimum` long, and
    /// a split along the top `covered` points taller still, for what covers the top of `bounds`. A divider that lands
    /// within `snap` points of halving the two splits beside it halves them.
    mutating func move(_ divider: Divider, by distance: CGFloat, in bounds: CGRect, spacing: CGFloat, minimum: CGFloat,
                       covered: CGFloat = 0, snap: CGFloat = 0) {
        root = root.moving(divider, by: distance, in: bounds, spacing: spacing, minimum: minimum, covered: covered,
                           snap: snap)
    }

    /// Moves each divider by the translation along its own axis, as a drag where dividers meet does, each holding at an
    /// even division on its own.
    mutating func move(_ dividers: [Divider], by translation: CGSize, in bounds: CGRect, spacing: CGFloat,
                       minimum: (Axis) -> CGFloat, covered: CGFloat = 0, snap: CGFloat = 0) {
        for divider in dividers {
            move(divider, by: divider.axis == .horizontal ? translation.width : translation.height, in: bounds,
                 spacing: spacing, minimum: minimum(divider.axis), covered: covered, snap: snap)
        }
    }

    /// Whether the two splits beside a divider share their space equally.
    func halves(_ divider: Divider) -> Bool {
        root.halves(divider)
    }

    /// Gives every part of the divider's stack the same share.
    mutating func even(_ divider: Divider) {
        root = root.evening(divider)
    }

    /// Places every split and divider in `bounds`, with `spacing` points for each divider.
    package func frames(in bounds: CGRect, spacing: CGFloat) -> Frames {
        var frames = Frames()
        root.place(in: bounds, spacing: spacing, into: &frames)
        return frames
    }

    /// The divider of split `id` that ⌃⌘ and an arrow move toward `direction`: the one along its edge that faces that
    /// way, or else the one along the opposite edge, so the divider always goes where the arrow points. It's nil where
    /// both edges are the tab's.
    func divider(of id: UUID, toward direction: Direction) -> Divider? {
        let side = CGFloat(1 << 20)
        let frames = frames(in: CGRect(x: 0, y: 0, width: side, height: side), spacing: 1)
        return frames.divider(along: id, facing: direction) ?? frames.divider(along: id, facing: direction.opposite)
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

    fileprivate func inserting(_ new: Self, beside target: UUID, on axis: SplitTree.Axis, after: Bool) -> Self {
        switch self {
        case .split(let id):
            guard id == target else { return self }
            let old = [SplitTree.Part(node: self, share: 0.5)], added = new.parts(on: axis, share: 0.5)
            return .stack(axis, after ? old + added : added + old)
        case .stack(let own, var parts):
            if own == axis, let index = parts.firstIndex(where: { $0.node == .split(target) }) {
                parts[index].share /= 2
                parts.insert(contentsOf: new.parts(on: axis, share: parts[index].share), at: after ? index + 1 : index)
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
            return .stack(axis, kept.flatMap { $0.node.parts(on: axis, share: $0.share / total) })
        }
    }

    /// The node as the parts of a stack on `axis`, sharing `share` of it. A stack on that axis gives its own parts,
    /// so stacks keep alternating.
    private func parts(on axis: SplitTree.Axis, share: Double) -> [SplitTree.Part] {
        guard case .stack(axis, let parts) = self else { return [SplitTree.Part(node: self, share: share)] }
        return parts.map { SplitTree.Part(node: $0.node, share: $0.share * share) }
    }

    /// Moves a divider in the tree that fills `rect`, `covered` being how far the top of `rect` is covered.
    fileprivate func moving(_ divider: SplitTree.Divider, by distance: CGFloat, in rect: CGRect, spacing: CGFloat,
                            minimum: CGFloat, covered: CGFloat, snap: CGFloat) -> Self {
        guard case .stack(let axis, var parts) = self else { return self }
        if axis == divider.axis, let next = parts.firstIndex(where: { $0.node.splits.first == divider.next }), next > 0 {
            let length = rect.length(on: axis) - spacing * CGFloat(parts.count - 1)
            guard length > 0 else { return self }
            let pair = parts[next - 1].share + parts[next].share
            func least(_ index: Int) -> Double {
                let covered = Self.covered(covered, part: index, of: axis)
                return min(parts[index].node.minimumLength(on: axis, minimum, spacing, covered: covered) / length,
                           pair / 2)
            }
            var leading = min(max(parts[next - 1].share + distance / length, least(next - 1)), pair - least(next))
            if abs(leading - pair / 2) * length <= snap { leading = pair / 2 }
            parts[next - 1].share = leading
            parts[next].share = pair - leading
            return .stack(axis, parts)
        }
        let rects = SplitTree.rects(of: parts, on: axis, in: rect, spacing: spacing)
        return .stack(axis, parts.indices.map { index in
            let covered = Self.covered(covered, part: index, of: axis)
            let node = parts[index].node.moving(divider, by: distance, in: rects[index], spacing: spacing,
                                                minimum: minimum, covered: covered, snap: snap)
            return SplitTree.Part(node: node, share: parts[index].share)
        })
    }

    fileprivate func isArranged(like other: Self) -> Bool {
        switch (self, other) {
        case (.split(let id), .split(let other)): id == other
        case (.stack(let axis, let parts), .stack(let other, let others)):
            axis == other && parts.count == others.count
                && zip(parts, others).allSatisfy { $0.node.isArranged(like: $1.node) }
        default: false
        }
    }

    fileprivate func halves(_ divider: SplitTree.Divider) -> Bool {
        guard case .stack(let axis, let parts) = self else { return false }
        if axis == divider.axis, let next = parts.firstIndex(where: { $0.node.splits.first == divider.next }), next > 0 {
            return abs(parts[next - 1].share - parts[next].share) < 1e-9
        }
        return parts.contains { $0.node.halves(divider) }
    }

    fileprivate func evening(_ divider: SplitTree.Divider) -> Self {
        guard case .stack(let axis, let parts) = self else { return self }
        if axis == divider.axis, parts.dropFirst().contains(where: { $0.node.splits.first == divider.next }) {
            return .stack(axis, parts.map { SplitTree.Part(node: $0.node, share: 1 / Double(parts.count)) })
        }
        return .stack(axis, parts.map { SplitTree.Part(node: $0.node.evening(divider), share: $0.share) })
    }

    /// The least length this tree can take on `axis` with each split at least `minimum` long, and those along a top
    /// covered `covered` points taller still.
    private func minimumLength(on axis: SplitTree.Axis, _ minimum: CGFloat, _ spacing: CGFloat,
                               covered: CGFloat) -> CGFloat {
        switch self {
        case .split: minimum + (axis == .vertical ? covered : 0)
        case .stack(let own, let parts) where own == axis:
            parts.indices.reduce(spacing * CGFloat(parts.count - 1)) {
                $0 + parts[$1].node.minimumLength(on: axis, minimum, spacing,
                                                  covered: Self.covered(covered, part: $1, of: own))
            }
        case .stack(_, let parts):
            parts.map { $0.node.minimumLength(on: axis, minimum, spacing, covered: covered) }.max() ?? minimum
        }
    }

    /// How far the top of a stack's part is covered when the top of the stack is covered `covered` points. Only the
    /// first of a column's parts lies along its top.
    private static func covered(_ covered: CGFloat, part index: Int, of axis: SplitTree.Axis) -> CGFloat {
        axis == .vertical && index > 0 ? 0 : covered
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

/// A tree saves as its root, a split as `{"split": id}` and a stack as its axis keyed to its parts, each part with its
/// share beside its node's key.
extension SplitTree {
    fileprivate enum Key: String, CodingKey { case split, horizontal, vertical, share }

    package init(from decoder: any Decoder) throws { root = try Node(from: decoder) }
    package func encode(to encoder: any Encoder) throws { try root.encode(to: encoder) }
}

extension SplitTree.Node: Codable {
    init(from decoder: any Decoder) throws {
        let container = try decoder.container(keyedBy: SplitTree.Key.self)
        if let id = try container.decodeIfPresent(UUID.self, forKey: .split) {
            self = .split(id)
        } else if let parts = try container.decodeIfPresent([SplitTree.Part].self, forKey: .horizontal) {
            self = .stack(.horizontal, parts)
        } else {
            self = .stack(.vertical, try container.decode([SplitTree.Part].self, forKey: .vertical))
        }
    }

    func encode(to encoder: any Encoder) throws {
        var container = encoder.container(keyedBy: SplitTree.Key.self)
        switch self {
        case .split(let id): try container.encode(id, forKey: .split)
        case .stack(let axis, let parts): try container.encode(parts, forKey: axis == .horizontal ? .horizontal : .vertical)
        }
    }
}

extension SplitTree.Part: Codable {
    init(from decoder: any Decoder) throws {
        node = try SplitTree.Node(from: decoder)
        share = try decoder.container(keyedBy: SplitTree.Key.self).decode(Double.self, forKey: .share)
    }

    func encode(to encoder: any Encoder) throws {
        try node.encode(to: encoder)
        var container = encoder.container(keyedBy: SplitTree.Key.self)
        try container.encode(share, forKey: .share)
    }
}
