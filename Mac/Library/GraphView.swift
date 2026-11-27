import SwiftUI

/// The map of the memory: topics as named points, answers as dots, a line
/// from each answer to every topic it is filed under. Topics that share
/// answers end up close together.
struct GraphView: View {
    let cards: [Card]
    let topics: [MemoryIndex.Topic]
    /// Changes when the memory is rebuilt.
    let revision: Int
    var onTopic: (String) -> Void
    var onCard: (UUID) -> Void

    @State private var layout = GraphLayout.empty
    @State private var hovered: String?

    var body: some View {
        GeometryReader { geometry in
            let size = geometry.size
            ZStack {
                if layout.nodes.isEmpty {
                    VStack(spacing: 8) {
                        Image(systemName: "point.3.connected.trianglepath.dotted")
                            .font(.system(size: 26))
                            .foregroundStyle(Theme.inkFaint)
                        Text("The map fills in as you select text")
                            .font(.system(size: 14, weight: .medium))
                            .foregroundStyle(Theme.inkSoft)
                        Text("Each answer is filed under a few topics. Answers that share a topic are joined here.")
                            .font(.system(size: 12))
                            .foregroundStyle(Theme.inkFaint)
                            .multilineTextAlignment(.center)
                            .frame(maxWidth: 320)
                    }
                } else {
                    Canvas { context, _ in
                        for edge in layout.edges {
                            let from = layout.nodes[edge.0]
                            let to = layout.nodes[edge.1]
                            var path = Path()
                            path.move(to: CGPoint(x: from.x, y: from.y))
                            path.addLine(to: CGPoint(x: to.x, y: to.y))
                            let lit = isLit(from) || isLit(to)
                            context.stroke(path, with: .color(lit ? Theme.marker : Theme.inkFaint.opacity(0.3)),
                                           lineWidth: lit ? 1.5 : 0.8)
                        }
                    }

                    ForEach(layout.nodes) { node in
                        if let key = node.topicKey {
                            Button { onTopic(key) } label: {
                                Text(node.label)
                                    .font(.system(size: node.fontSize, weight: .semibold))
                                    .lineLimit(1)
                                    .foregroundStyle(isLit(node) ? Theme.onMarker : Theme.ink)
                                    .padding(.horizontal, 9)
                                    .frame(height: node.halfHeight * 2)
                                    .background(isLit(node) ? Theme.marker : Theme.surface, in: Capsule())
                                    .overlay(Capsule().strokeBorder(Theme.hairline))
                                    .fixedSize()
                            }
                            .buttonStyle(.plain)
                            .onHover { hovered = $0 ? node.id : (hovered == node.id ? nil : hovered) }
                            .help("Answers about \(node.label): \(node.weight). Click to list them.")
                            .position(x: node.x, y: node.y)
                        } else if let cardID = node.cardID {
                            Button { onCard(cardID) } label: {
                                Circle()
                                    .fill(isLit(node) ? Theme.marker : Theme.inkSoft)
                                    .frame(width: 9, height: 9)
                                    .padding(6)
                                    .contentShape(Circle())
                            }
                            .buttonStyle(.plain)
                            .onHover { hovered = $0 ? node.id : (hovered == node.id ? nil : hovered) }
                            .help(node.label)
                            .position(x: node.x, y: node.y)
                        }
                    }

                    if let caption {
                        Text(caption)
                            .font(.system(size: 12.5, weight: .medium, design: .serif))
                            .foregroundStyle(Theme.ink)
                            .lineLimit(2)
                            .multilineTextAlignment(.center)
                            .padding(.horizontal, 12)
                            .padding(.vertical, 7)
                            .background(Theme.raised, in: RoundedRectangle(cornerRadius: 10, style: .continuous))
                            .frame(maxWidth: min(520, size.width - 40))
                            .position(x: size.width / 2, y: size.height - 30)
                            .allowsHitTesting(false)
                    }
                }
            }
            .frame(width: size.width, height: size.height)
            .onAppear { layout = GraphLayout.make(topics: topics, cards: cards, size: size) }
            .onChange(of: size) { _, new in layout = GraphLayout.make(topics: topics, cards: cards, size: new) }
            .onChange(of: revision) { _, _ in layout = GraphLayout.make(topics: topics, cards: cards, size: size) }
        }
        .background(Theme.paper)
    }

    /// A node is lit when the pointer is on it or on a node it is joined to.
    private func isLit(_ node: GraphLayout.Node) -> Bool {
        guard let hovered else { return false }
        return node.id == hovered || layout.neighbours[hovered]?.contains(node.id) == true
    }

    /// The marked text of the answer under the pointer.
    private var caption: String? {
        guard let hovered, hovered.hasPrefix("c:") else { return nil }
        return layout.nodes.first { $0.id == hovered }?.label
    }
}

/// Positions for the map, in points. Connected nodes pull together, all
/// nodes push apart, everything leans toward the middle, and a last pass
/// moves labels off each other.
struct GraphLayout {
    struct Node: Identifiable {
        let id: String
        let label: String
        let weight: Int
        let topicKey: String?
        let cardID: UUID?
        let fontSize: CGFloat
        let halfWidth: Double
        let halfHeight: Double
        var x: Double
        var y: Double
    }

    var nodes: [Node]
    var edges: [(Int, Int)]
    var neighbours: [String: Set<String>]

    static let empty = GraphLayout(nodes: [], edges: [], neighbours: [:])

    static func make(topics allTopics: [MemoryIndex.Topic], cards allCards: [Card], size: CGSize) -> GraphLayout {
        let width = Double(size.width), height = Double(size.height)
        let topics = Array(allTopics.prefix(26))
        guard !topics.isEmpty, width > 200, height > 200 else { return .empty }
        let keys = Set(topics.map(\.key))
        let cards = Array(allCards.reversed().filter { card in
            (card.topics ?? []).contains { keys.contains(MemoryIndex.key($0)) }
        }.prefix(70))

        var nodes: [Node] = []
        var indexOfTopic: [String: Int] = [:]
        for (offset, topic) in topics.enumerated() {
            let name = topic.name.count > 30 ? String(topic.name.prefix(29)) + "…" : topic.name
            let fontSize = min(15, 10.5 + CGFloat(topic.count) * 0.9)
            // Start the topics on a ring so the settling begins untangled.
            let angle = Double(offset) / Double(topics.count) * 2 * .pi
            indexOfTopic[topic.key] = nodes.count
            nodes.append(Node(id: "t:" + topic.key, label: name, weight: topic.count, topicKey: topic.key, cardID: nil,
                              fontSize: fontSize,
                              halfWidth: (Double(name.count) * Double(fontSize) * 0.58 + 22) / 2,
                              halfHeight: Double(fontSize + 13) / 2,
                              x: width / 2 + width * 0.32 * cos(angle), y: height / 2 + height * 0.32 * sin(angle)))
        }
        var edges: [(Int, Int)] = []
        var neighbours: [String: Set<String>] = [:]
        for card in cards {
            let linked = Set((card.topics ?? []).map(MemoryIndex.key)).compactMap { indexOfTopic[$0] }.sorted()
            guard !linked.isEmpty else { continue }
            // A card starts between its topics, nudged by its own id so two cards never start on one spot.
            let seed = Double(card.id.uuidString.unicodeScalars.reduce(0) { ($0 &* 31 &+ Int($1.value)) % 1000 }) / 1000
            let x = linked.map { nodes[$0].x }.reduce(0, +) / Double(linked.count) + (seed - 0.5) * 40
            let y = linked.map { nodes[$0].y }.reduce(0, +) / Double(linked.count) + (0.5 - seed) * 40
            let index = nodes.count
            let id = "c:" + card.id.uuidString
            nodes.append(Node(id: id, label: card.snippet.replacingOccurrences(of: "\n", with: " "),
                              weight: 1, topicKey: nil, cardID: card.id, fontSize: 0, halfWidth: 9, halfHeight: 9, x: x, y: y))
            for topic in linked {
                edges.append((index, topic))
                neighbours[id, default: []].insert(nodes[topic].id)
                neighbours[nodes[topic].id, default: []].insert(id)
            }
        }

        let count = nodes.count
        let ideal = (width * height / Double(count)).squareRoot() * 0.55
        var temperature = min(width, height) / 8

        func clamp() {
            for index in 0..<count {
                let marginX = nodes[index].halfWidth + 14
                let marginY = nodes[index].halfHeight + 14
                nodes[index].x = min(max(nodes[index].x, marginX), max(marginX, width - marginX))
                nodes[index].y = min(max(nodes[index].y, marginY), max(marginY, height - marginY - 34))
            }
        }

        // Fruchterman and Reingold's method, with a pull toward the middle so
        // groups that share nothing do not drift out to the edges.
        for _ in 0..<260 {
            var moveX = [Double](repeating: 0, count: count)
            var moveY = [Double](repeating: 0, count: count)
            for a in 0..<count {
                var b = a + 1
                while b < count {
                    var dx = nodes[a].x - nodes[b].x
                    var dy = nodes[a].y - nodes[b].y
                    if dx == 0, dy == 0 { dx = 0.5; dy = 0.5 }
                    let distance = max(1, (dx * dx + dy * dy).squareRoot())
                    let push = ideal * ideal / distance
                    moveX[a] += dx / distance * push
                    moveY[a] += dy / distance * push
                    moveX[b] -= dx / distance * push
                    moveY[b] -= dy / distance * push
                    b += 1
                }
            }
            for (a, b) in edges {
                let dx = nodes[a].x - nodes[b].x
                let dy = nodes[a].y - nodes[b].y
                let distance = max(1, (dx * dx + dy * dy).squareRoot())
                let pull = distance * distance / ideal
                moveX[a] -= dx / distance * pull
                moveY[a] -= dy / distance * pull
                moveX[b] += dx / distance * pull
                moveY[b] += dy / distance * pull
            }
            for index in 0..<count {
                // The pull is weaker along the longer side, so a wide window gets a wide map.
                moveX[index] -= (nodes[index].x - width / 2) * 0.55 * min(1, height / width)
                moveY[index] -= (nodes[index].y - height / 2) * 0.55 * min(1, width / height)
                let length = max(0.0001, (moveX[index] * moveX[index] + moveY[index] * moveY[index]).squareRoot())
                let step = min(length, temperature)
                nodes[index].x += moveX[index] / length * step
                nodes[index].y += moveY[index] / length * step
            }
            clamp()
            temperature = max(0.6, temperature * 0.975)
        }

        // Move anything that still overlaps apart, along the shorter way out.
        for _ in 0..<80 {
            var moved = false
            for a in 0..<count {
                var b = a + 1
                while b < count {
                    let overlapX = nodes[a].halfWidth + nodes[b].halfWidth + 8 - abs(nodes[a].x - nodes[b].x)
                    let overlapY = nodes[a].halfHeight + nodes[b].halfHeight + 6 - abs(nodes[a].y - nodes[b].y)
                    if overlapX > 0, overlapY > 0 {
                        moved = true
                        if overlapY <= overlapX {
                            let direction: Double = nodes[a].y <= nodes[b].y ? -1 : 1
                            nodes[a].y += direction * overlapY / 2
                            nodes[b].y -= direction * overlapY / 2
                        } else {
                            let direction: Double = nodes[a].x <= nodes[b].x ? -1 : 1
                            nodes[a].x += direction * overlapX / 2
                            nodes[b].x -= direction * overlapX / 2
                        }
                    }
                    b += 1
                }
            }
            clamp()
            if !moved { break }
        }
        return GraphLayout(nodes: nodes, edges: edges, neighbours: neighbours)
    }
}
