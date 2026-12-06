import XCTest
@testable import DifKit

/// Flowcharts and the layered layout they share with class, state and ER diagrams.
final class MermaidFlowchartTests: XCTestCase {
    typealias Layered = Mermaid.Layered

    /// A pseudo-random sequence, the same on every run.
    struct Dice {
        var state: UInt64

        mutating func next(_ n: Int) -> Int {
            state = state &* 6_364_136_223_846_793_005 &+ 1_442_695_040_888_963_407
            return Int(state >> 33) % max(n, 1)
        }
    }

    func testLayeredLayoutsKeepNodesAndClustersApart() {
        var dice = Dice(state: 7)
        for round in 0..<80 {
            let n = 1 + dice.next(28)
            let m = dice.next(6)
            var clusters: [Layered.Cluster] = []
            for c in 0..<m {
                let parent = c > 0 && dice.next(2) == 0 ? dice.next(c) : nil
                let dir: Layered.Dir? = [nil, nil, .right, .down, .up][dice.next(5)]
                clusters.append(Layered.Cluster(parent: parent, dir: dir, title: CGSize(width: CGFloat(dice.next(120)), height: 14), pad: 10))
            }
            var nodes: [Layered.Node] = []
            for _ in 0..<n {
                let w = 10 + CGFloat(dice.next(90))
                let h = 14 + CGFloat(dice.next(40))
                let cluster = m > 0 && dice.next(2) == 0 ? dice.next(m) : nil
                nodes.append(Layered.Node(w: w, h: h, cluster: cluster))
            }
            var edges: [Layered.Edge] = []
            for _ in 0..<dice.next(n * 2 + 1) {
                func end(_ dice: inout Dice) -> Layered.End {
                    m > 0 && dice.next(8) == 0 ? .cluster(dice.next(m)) : .node(dice.next(n))
                }
                let from = end(&dice)
                let to = end(&dice)
                let label = dice.next(4) == 0 ? CGSize(width: 20 + CGFloat(dice.next(60)), height: 14) : nil
                edges.append(Layered.Edge(from: from, to: to, minlen: 1 + dice.next(2), weight: 1, label: label))
            }
            let dir: Layered.Dir = [.down, .up, .right, .left][round % 4]
            let g = Layered.Graph(dir: dir, nodeSep: 30, rankSep: 30, edgeSep: 10, loopSize: 13.5, nodes: nodes, edges: edges, clusters: clusters)
            Self.checkLayered(g, Layered.layout(g), "round \(round)")
        }
    }

    static func overlap(_ a: MermaidRect, _ b: MermaidRect) -> Bool {
        a.x < b.right - 0.5 && b.x < a.right - 0.5 && a.y < b.bottom - 0.5 && b.y < a.bottom - 0.5
    }

    static func within(_ inner: MermaidRect, _ outer: MermaidRect) -> Bool {
        inner.x >= outer.x - 0.5 && inner.y >= outer.y - 0.5 && inner.right <= outer.right + 0.5 && inner.bottom <= outer.bottom + 0.5
    }

    static func checkLayered(_ g: Layered.Graph, _ l: Layered.Layout, _ what: String) {
        let whole = MermaidRect(0, 0, l.width, l.height)
        XCTAssert(l.width.isFinite && l.height.isFinite, what)
        for (i, r) in l.nodes.enumerated() {
            XCTAssert([r.x, r.y, r.w, r.h].allSatisfy(\.isFinite), "\(what): node \(i)")
            XCTAssert(within(r, whole), "\(what): node \(i) \(r) outside \(l.width) x \(l.height)")
            XCTAssert(abs(r.w - g.nodes[i].w) < 0.01 && abs(r.h - g.nodes[i].h) < 0.01, "\(what): node \(i) resized")
            for j in (i + 1)..<l.nodes.count {
                XCTAssertFalse(overlap(r, l.nodes[j]), "\(what): nodes \(i) \(r) and \(j) \(l.nodes[j]) overlap")
            }
            var c = g.nodes[i].cluster
            while let k = c {
                XCTAssert(within(r, l.clusters[k]), "\(what): node \(i) \(r) outside cluster \(k) \(l.clusters[k])")
                c = g.clusters[k].parent
            }
        }
        for (k, r) in l.clusters.enumerated() {
            XCTAssert(within(r, whole), "\(what): cluster \(k) \(r) outside")
            if let p = g.clusters[k].parent {
                XCTAssert(within(r, l.clusters[p]), "\(what): cluster \(k) \(r) outside its parent \(p) \(l.clusters[p])")
            }
            for j in (k + 1)..<l.clusters.count where g.clusters[j].parent == g.clusters[k].parent {
                XCTAssertFalse(overlap(r, l.clusters[j]), "\(what): sibling clusters \(k) \(r) and \(j) \(l.clusters[j]) overlap")
            }
            // What is not in a cluster stays out of it.
            for (i, n) in l.nodes.enumerated() {
                var c = g.nodes[i].cluster
                var inside = false
                while let x = c {
                    inside = inside || x == k
                    c = g.clusters[x].parent
                }
                if !inside {
                    XCTAssertFalse(overlap(n, r), "\(what): node \(i) \(n) inside cluster \(k) \(r)")
                }
            }
        }
        func rectOf(_ end: Layered.End) -> MermaidRect {
            switch end {
            case .node(let i): return l.nodes[i]
            case .cluster(let c): return l.clusters[c]
            }
        }
        for (e, route) in zip(g.edges, l.edges) where !route.points.isEmpty {
            XCTAssert((route.points + [route.label].compactMap { $0 }).allSatisfy { $0.x.isFinite && $0.y.isFinite }, what)
            XCTAssert(route.points.allSatisfy { within(MermaidRect($0.x, $0.y, 0, 0), whole) }, "\(what): route outside")
            let (first, last) = (route.points[0], route.points[route.points.count - 1])
            XCTAssert(within(MermaidRect(first.x, first.y, 0, 0), rectOf(e.from)), "\(what): an edge starts outside its node")
            XCTAssert(within(MermaidRect(last.x, last.y, 0, 0), rectOf(e.to)), "\(what): an edge ends outside its node")
            XCTAssertEqual(route.label != nil, e.label != nil, "\(what): label")
        }
    }

    func testEdgesEndOnTheOutlinesOfTheirNodes() {
        let m = Mermaid.Flowchart.Measures(13)
        let r = MermaidRect(100, 100, 120, 60)
        let all: [Mermaid.Flowchart.NodeShape] = [.rect, .round, .stadium, .subroutine, .cylinder, .circle, .doubleCircle, .asymmetric,
                                                  .rhombus, .hexagon, .leanRight, .leanLeft, .trapezoid, .invTrapezoid]
        for shape in all {
            let outline = Mermaid.Flowchart.outline(shape, r, m)
            for k in 0..<16 {
                let a = CGFloat(k) / 16 * 2 * .pi
                let far = CGPoint(x: 160 + 200 * cos(a), y: 130 + 200 * sin(a))
                var points = [far, CGPoint(x: 150, y: 125), r.center]
                Mermaid.Shapes.clipEnd(&points, outline)
                guard let end = points.last else { return XCTFail("no point") }
                var nearest = CGFloat.greatestFiniteMagnitude
                for (i, p) in outline.enumerated() {
                    nearest = min(nearest, Self.segmentDistance(end, p, outline[(i + 1) % outline.count]))
                }
                XCTAssertLessThan(nearest, 0.05, "\(shape) at \(k): \(end) is \(nearest) from the outline")
            }
        }
    }

    static func segmentDistance(_ p: CGPoint, _ a: CGPoint, _ b: CGPoint) -> CGFloat {
        let (dx, dy) = (b.x - a.x, b.y - a.y)
        let length = dx * dx + dy * dy
        let t = length > 0 ? min(max(((p.x - a.x) * dx + (p.y - a.y) * dy) / length, 0), 1) : 0
        return hypot(p.x - (a.x + t * dx), p.y - (a.y + t * dy))
    }

    /// Names are told apart as Rust tells strings apart, by their scalars: the Kelvin sign is not a K, though Swift's
    /// strings count them equal.
    func testNamesAreToldApartByTheirScalars() throws {
        XCTAssertEqual(try Mermaid.Flowchart.parse(Mermaid.Source("flowchart LR\n  K --> \u{212A}")).nodes.count, 2)
        XCTAssertEqual(try Mermaid.ClassDiagram.parse(Mermaid.Source("classDiagram\n  K <|-- \u{212A}")).classes.count, 2)
        XCTAssertFalse("K"[...].equalsIgnoringASCIICase("\u{212A}"))
    }

    func testABigFlowchartLaysOutInTheInterfaceFaceQuickly() throws {
        let source = try String(contentsOf: MermaidCases.folder.appendingPathComponent("gallery/flow-big.mmd"), encoding: .utf8)
        let size = MermaidRender.fontSize(body: 16)
        _ = try Mermaid.layout(source, fontSize: size, measure: MermaidRender.measure)
        let started = Date()
        let d = try Mermaid.layout(source, fontSize: size, measure: MermaidRender.measure)
        let elapsed = Date().timeIntervalSince(started)
        MermaidTests.check("flow-big", d)
        XCTAssertLessThan(elapsed, 0.02, String(format: "%.1f ms", elapsed * 1000))
    }
}

extension MermaidDescribe {
    /// What the reader makes of a flowchart.
    static func flowchart(_ source: Mermaid.Source) throws -> String {
        let chart = try Mermaid.Flowchart.parse(source)
        var out = ["flowchart \(name(chart.dir))"]
        for s in chart.subgraphs {
            var line = "subgraph \(s.id) «\(s.title.described)»"
            if let p = s.parent { line += " in \(chart.subgraphs[p].id)" }
            if let dir = s.dir { line += " dir \(name(dir))" }
            if !s.nodes.isEmpty { line += " nodes \(s.nodes.joined(separator: " "))" }
            if !s.classes.isEmpty { line += " class \(s.classes.joined(separator: " "))" }
            line += styled(s.style)
            out.append(line)
        }
        for n in chart.nodes {
            var line = "node \(n.id) \(name(n.shape)) «\(n.label.described)»"
            if !n.classes.isEmpty { line += " class \(n.classes.joined(separator: " "))" }
            line += styled(n.style)
            out.append(line)
        }
        for e in chart.edges {
            var line = "edge \(e.from) \(linkText(e.stroke, e.start, e.end, e.length)) \(e.to)"
            if !e.label.isEmpty { line += " «\(e.label.described)»" }
            line += styled(e.style)
            out.append(line)
        }
        for def in chart.classDefs {
            out.append("classDef \(def.name) \(def.style.described)")
        }
        return out.joined(separator: "\n")
    }

    static func name(_ dir: Mermaid.Layered.Dir) -> String {
        switch dir {
        case .down: return "TB"
        case .up: return "BT"
        case .right: return "LR"
        case .left: return "RL"
        }
    }

    static func name(_ shape: Mermaid.Flowchart.NodeShape) -> String {
        switch shape {
        case .rect: return "rect"
        case .round: return "round"
        case .stadium: return "stadium"
        case .subroutine: return "subroutine"
        case .cylinder: return "cylinder"
        case .circle: return "circle"
        case .doubleCircle: return "double-circle"
        case .asymmetric: return "asymmetric"
        case .rhombus: return "rhombus"
        case .hexagon: return "hexagon"
        case .leanRight: return "lean-right"
        case .leanLeft: return "lean-left"
        case .trapezoid: return "trapezoid"
        case .invTrapezoid: return "inv-trapezoid"
        }
    }

    /// An edge as Mermaid writes it: `-->`, `-.->`, `==>`, `<-->`, `---o`, `~~~`.
    static func linkText(_ stroke: Mermaid.Flowchart.Stroke, _ start: Mermaid.Marker, _ end: Mermaid.Marker, _ length: Int) -> String {
        func head(_ m: Mermaid.Marker, _ left: Bool) -> String {
            switch m {
            case .arrow: return left ? "<" : ">"
            case .circle: return "o"
            case .cross: return "x"
            default: return ""
            }
        }
        let (a, b) = (head(start, true), head(end, false))
        switch stroke {
        case .normal: return a + String(repeating: "-", count: length + 1) + (b.isEmpty ? "-" : b)
        case .thick: return a + String(repeating: "=", count: length + 1) + (b.isEmpty ? "=" : b)
        case .dotted: return a + "-" + String(repeating: ".", count: length) + "-" + b
        case .invisible: return String(repeating: "~", count: length + 2)
        }
    }
}
