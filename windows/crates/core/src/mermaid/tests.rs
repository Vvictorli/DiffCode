use std::time::Instant;

use super::layered::{self, Dir, End};
use super::*;

/// Text as wide as its characters, so that layouts come out the same everywhere.
struct Fixed;

impl TextMeasure for Fixed {
    fn measure(&mut self, text: &str, size: f32, bold: bool) -> (f32, f32) {
        let per = if bold { 0.62 } else { 0.58 };
        let wide = text.chars().filter(|c| (*c as u32) >= 0x2E80).count() as f32;
        let narrow = text.chars().count() as f32 - wide;
        ((narrow * per + wide) * size, size * 1.25)
    }
}

/// What a reader makes of `source`, in the words of `Tests/Mermaid/cases.txt`.
fn describe(source: &str) -> String {
    let source = Source::read(source);
    let Some((_, keyword)) = source.keyword() else { return "empty".to_string() };
    let result = match keyword.as_str() {
        "flowchart" | "graph" | "flowchart-elk" => flowchart::parse(&source).map(|c| describe_flowchart(&c)),
        "sequenceDiagram" => sequence::parse(&source).map(|s| describe_sequence(&s)),
        "pie" => pie::parse(&source).map(|p| describe_pie(&p)),
        "gantt" => gantt::parse(&source).map(|g| describe_gantt(&g)),
        "classDiagram" | "classDiagram-v2" => class::parse(&source).map(|c| describe_class(&c)),
        "stateDiagram" | "stateDiagram-v2" => state::parse(&source).map(|s| describe_state(&s)),
        "erDiagram" => er::parse(&source).map(|d| describe_er(&d)),
        _ => Err(DiagramError::Unsupported(keyword.clone())),
    };
    let mut out = match result {
        Ok(text) => text,
        Err(DiagramError::Unsupported(what)) => format!("unsupported {what}"),
        Err(DiagramError::Parse { message, line }) => format!("error line {line}: {message}"),
    };
    if let Some(title) = &source.title {
        out = format!("title «{title}»\n{out}");
    }
    out
}

fn styled(style: &style::Style) -> String {
    if style.is_empty() {
        String::new()
    } else {
        format!(" style {}", style.describe())
    }
}

fn describe_flowchart(chart: &flowchart::Flowchart) -> String {
    let mut out = vec![format!("flowchart {}", chart.dir.name())];
    for s in &chart.subgraphs {
        let mut line = format!("subgraph {} «{}»", s.id, s.title.describe());
        if let Some(p) = s.parent {
            line += &format!(" in {}", chart.subgraphs[p].id);
        }
        if let Some(dir) = s.dir {
            line += &format!(" dir {}", dir.name());
        }
        if !s.nodes.is_empty() {
            line += &format!(" nodes {}", s.nodes.join(" "));
        }
        if !s.classes.is_empty() {
            line += &format!(" class {}", s.classes.join(" "));
        }
        line += &styled(&s.style);
        out.push(line);
    }
    for n in &chart.nodes {
        let mut line = format!("node {} {} «{}»", n.id, n.shape.name(), n.label.describe());
        if !n.classes.is_empty() {
            line += &format!(" class {}", n.classes.join(" "));
        }
        line += &styled(&n.style);
        out.push(line);
    }
    for e in &chart.edges {
        let mut line = format!("edge {} {} {}", e.from, flowchart::link_text(e.stroke, e.start, e.end, e.length), e.to);
        if !e.label.is_empty() {
            line += &format!(" «{}»", e.label.describe());
        }
        line += &styled(&e.style);
        out.push(line);
    }
    for (name, style) in &chart.class_defs {
        out.push(format!("classDef {name} {}", style.describe()));
    }
    out.join("\n")
}

fn paint_text(paint: &Paint) -> String {
    match paint {
        Paint::Rgb(rgb) => format!("#{rgb:06x}"),
        Paint::Rgba(rgba) => format!("#{rgba:08x}"),
        Paint::None => "none".to_string(),
        Paint::Role(role) => format!("{role:?}"),
    }
}

fn describe_sequence(seq: &sequence::Sequence) -> String {
    use sequence::{Event, Figure, Side};
    let name = |p: usize| seq.participants[p].id.clone();
    let mut out = vec!["sequence".to_string()];
    if let Some(title) = &seq.title {
        out.push(format!("title «{title}»"));
    }
    for p in &seq.participants {
        let kind = if p.figure == Figure::Actor { "actor" } else { "participant" };
        out.push(format!("{kind} {} «{}»", p.id, p.label.describe()));
    }
    for g in &seq.groups {
        let fill = g.fill.as_ref().map_or(String::new(), |p| format!(" fill {}", paint_text(p)));
        let members: Vec<String> = g.members.iter().map(|&p| name(p)).collect();
        out.push(format!("box «{}»{fill} members {}", g.label.describe(), members.join(" ")));
    }
    let mut depth = 0usize;
    for e in &seq.events {
        let (indent, line) = match e {
            Event::Message(m) => {
                let text = if m.text.is_empty() { String::new() } else { format!(" «{}»", m.text.describe()) };
                (depth, format!("message {} {} {}{text}", name(m.from), sequence::arrow_text(m), name(m.to)))
            }
            Event::Note { side, first, last, text } => {
                let side = match side {
                    Side::Left => "left of",
                    Side::Right => "right of",
                    Side::Over => "over",
                };
                let who = if first == last { name(*first) } else { format!("{} {}", name(*first), name(*last)) };
                (depth, format!("note {side} {who} «{}»", text.describe()))
            }
            Event::Activate(p) => (depth, format!("activate {}", name(*p))),
            Event::Deactivate(p) => (depth, format!("deactivate {}", name(*p))),
            Event::Start { kind, label } => {
                depth += 1;
                let extra = match kind {
                    sequence::BlockKind::Rect(paint) => format!(" {}", paint_text(paint)),
                    _ => format!(" «{}»", label.describe()),
                };
                (depth - 1, format!("{}{extra}", kind.name()))
            }
            Event::Section(label) => (depth.saturating_sub(1), format!("section «{}»", label.describe())),
            Event::End => {
                depth = depth.saturating_sub(1);
                (depth, "end".to_string())
            }
            Event::Numbering(Some((start, step))) => (depth, format!("autonumber {start} {step}")),
            Event::Numbering(None) => (depth, "autonumber off".to_string()),
        };
        out.push(format!("{}{line}", "  ".repeat(indent)));
    }
    out.join("\n")
}

fn describe_pie(pie: &pie::Pie) -> String {
    let mut out = vec!["pie".to_string()];
    if let Some(title) = &pie.title {
        out.push(format!("title «{title}»"));
    }
    if pie.show_data {
        out.push("show data".to_string());
    }
    for (label, value) in &pie.slices {
        out.push(format!("slice «{label}» {value}"));
    }
    out.join("\n")
}

fn describe_gantt(g: &gantt::Gantt) -> String {
    let mut out = vec!["gantt".to_string()];
    if let Some(title) = &g.title {
        out.push(format!("title «{title}»"));
    }
    out.push(format!("date format {}", g.date_format));
    if let Some(axis) = &g.axis_format {
        out.push(format!("axis format {axis}"));
    }
    if let Some((every, unit)) = g.tick {
        out.push(format!("tick every {every} {unit:?}"));
    }
    if !g.excludes.is_empty() {
        out.push(format!("excludes {}", g.excludes.join(" ")));
    }
    if g.top_axis {
        out.push("top axis".to_string());
    }
    if g.compact {
        out.push("compact".to_string());
    }
    for (s, name) in g.sections.iter().enumerate() {
        out.push(format!("section «{name}»"));
        for t in g.tasks.iter().filter(|t| t.section == s) {
            let mut line = format!("  task {} «{}» {} → {}", t.id, t.name, gantt::describe_time(t.start), gantt::describe_time(t.end));
            for (on, tag) in [(t.done, "done"), (t.active, "active"), (t.crit, "crit"), (t.milestone, "milestone")] {
                if on {
                    line += &format!(" {tag}");
                }
            }
            out.push(line);
        }
    }
    out.join("\n")
}

fn describe_class(d: &class::ClassDiagram) -> String {
    let mut out = vec![format!("class {}", d.dir.name())];
    for c in &d.classes {
        let mut line = format!("class {} «{}»", c.id, c.name());
        for a in &c.annotations {
            line += &format!(" «{a}»");
        }
        if let Some(n) = c.namespace {
            line += &format!(" in «{}»", d.namespaces[n]);
        }
        if !c.classes.is_empty() {
            line += &format!(" class {}", c.classes.join(" "));
        }
        line += &styled(&c.style);
        out.push(line);
        for (kind, members) in [("attribute", &c.attributes), ("method", &c.methods)] {
            for m in members {
                let mut line = format!("  {kind} «{}»", m.text);
                if m.abstract_ {
                    line += " abstract";
                }
                if m.static_ {
                    line += " static";
                }
                out.push(line);
            }
        }
    }
    let head = |h: class::Head, left: bool| match h {
        class::Head::None => "",
        class::Head::Triangle if left => "<|",
        class::Head::Triangle => "|>",
        class::Head::Diamond => "*",
        class::Head::HollowDiamond => "o",
        class::Head::Arrow if left => "<",
        class::Head::Arrow => ">",
        class::Head::Lollipop => "()",
    };
    for r in &d.relations {
        let link = format!("{}{}{}", head(r.start, true), if r.dashed { ".." } else { "--" }, head(r.end, false));
        let mut line = format!("relation {} {link} {}", r.from, r.to);
        if !r.label.is_empty() {
            line += &format!(" «{}»", r.label);
        }
        if !r.from_card.is_empty() || !r.to_card.is_empty() {
            line += &format!(" cardinality «{}» «{}»", r.from_card, r.to_card);
        }
        out.push(line);
    }
    for n in &d.notes {
        match &n.class {
            Some(c) => out.push(format!("note for {c} «{}»", n.text.replace('\n', "\\n"))),
            None => out.push(format!("note «{}»", n.text.replace('\n', "\\n"))),
        }
    }
    for (name, style) in &d.class_defs {
        out.push(format!("classDef {name} {}", style.describe()));
    }
    out.join("\n")
}

fn describe_state(d: &state::StateDiagram) -> String {
    let mut out = vec![format!("state {}", d.dir.name())];
    for c in &d.composites {
        let mut line = format!("{} {}", if c.region { "region" } else { "composite" }, c.id);
        if let Some(p) = c.parent {
            line += &format!(" in {}", d.composites[p].id);
        }
        if let Some(dir) = c.dir {
            line += &format!(" dir {}", dir.name());
        }
        out.push(line);
    }
    for s in &d.states {
        let mut line = format!("{} {} «{}»", s.kind.name(), s.id, s.label.replace('\n', "\\n"));
        if let Some(c) = s.scope {
            line += &format!(" in {}", d.composites[c].id);
        }
        if s.composite.is_some() {
            line += " composite";
        }
        if !s.classes.is_empty() {
            line += &format!(" class {}", s.classes.join(" "));
        }
        line += &styled(&s.style);
        out.push(line);
        for text in &s.descriptions {
            out.push(format!("  description «{text}»"));
        }
    }
    for t in &d.transitions {
        let mut line = format!("transition {} --> {}", t.from, t.to);
        if !t.label.is_empty() {
            line += &format!(" «{}»", t.label);
        }
        out.push(line);
    }
    for (note, state, side) in &d.notes {
        out.push(format!("{note} {} of {state}", if *side == state::Side::Left { "left" } else { "right" }));
    }
    for (name, style) in &d.class_defs {
        out.push(format!("classDef {name} {}", style.describe()));
    }
    out.join("\n")
}

fn describe_er(d: &er::ErDiagram) -> String {
    let mut out = vec![format!("er {}", d.dir.name())];
    for e in &d.entities {
        let mut line = format!("entity {}", e.id);
        if let Some(alias) = &e.alias {
            line += &format!(" «{alias}»");
        }
        if !e.classes.is_empty() {
            line += &format!(" class {}", e.classes.join(" "));
        }
        line += &styled(&e.style);
        out.push(line);
        for a in &e.attributes {
            let mut line = format!("  attribute «{}» «{}»", a.kind, a.name);
            if !a.keys.is_empty() {
                line += &format!(" {}", a.keys.join(" "));
            }
            if !a.comment.is_empty() {
                line += &format!(" comment «{}»", a.comment);
            }
            out.push(line);
        }
    }
    for r in &d.relationships {
        let line = if r.identifying { "--" } else { ".." };
        out.push(format!("relation {} {}{line}{} {} «{}»", r.from, r.from_card.symbols().0, r.to_card.symbols().1, r.to, r.label));
    }
    for (name, style) in &d.class_defs {
        out.push(format!("classDef {name} {}", style.describe()));
    }
    out.join("\n")
}

struct Case {
    name: String,
    source: String,
    expected: String,
}

/// The cases both engines are held to: `=== name`, the source, `--->`, what the reader makes of it.
fn load_cases() -> Vec<Case> {
    let path = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../Tests/Mermaid/cases.txt");
    let whole = std::fs::read_to_string(path).expect("Tests/Mermaid/cases.txt is read");
    let mut cases: Vec<Case> = Vec::new();
    let mut name: Option<&str> = None;
    let (mut source, mut expected): (Vec<&str>, Vec<&str>) = (Vec::new(), Vec::new());
    let mut in_expected = false;
    let mut close = |name: Option<&str>, source: &mut Vec<&str>, expected: &mut Vec<&str>| {
        if let Some(name) = name {
            // The line break before the next case's header is the file's, not the case's.
            let expected = expected.join("\n").trim_end_matches('\n').to_string();
            cases.push(Case { name: name.to_string(), source: source.join("\n"), expected });
        }
        source.clear();
        expected.clear();
    };
    for line in whole.split('\n') {
        if let Some(title) = line.strip_prefix("=== ") {
            close(name, &mut source, &mut expected);
            in_expected = false;
            name = Some(title);
        } else if line == "--->" {
            in_expected = true;
        } else if in_expected {
            expected.push(line);
        } else {
            source.push(line);
        }
    }
    close(name, &mut source, &mut expected);
    cases
}

#[test]
fn cases() {
    let cases = load_cases();
    assert!(cases.len() > 10, "only {} cases", cases.len());
    let mut failures = Vec::new();
    for case in &cases {
        let got = describe(&case.source);
        if got != case.expected {
            failures.push(format!("=== {}\n--- expected\n{}\n--- got\n{}", case.name, case.expected, got));
        }
    }
    assert!(failures.is_empty(), "{} of {} cases differ:\n{}", failures.len(), cases.len(), failures.join("\n\n"));
}

fn gallery() -> Vec<(String, String)> {
    let dir = concat!(env!("CARGO_MANIFEST_DIR"), "/../../../Tests/Mermaid/gallery");
    let mut files: Vec<(String, String)> = std::fs::read_dir(dir)
        .expect("the gallery is read")
        .filter_map(|e| e.ok().map(|e| e.path()))
        .filter(|p| p.extension().is_some_and(|x| x == "mmd"))
        .map(|p| (p.file_name().unwrap_or_default().to_string_lossy().to_string(), std::fs::read_to_string(&p).unwrap_or_default()))
        .collect();
    files.sort();
    files
}

fn numbers(shape: &Shape) -> Vec<f32> {
    let mut out = vec![shape.stroke_width];
    out.extend(&shape.dash);
    let mut point = |p: &Point| out.extend([p.x, p.y]);
    match &shape.geometry {
        Geometry::Rect { rect, radius } => {
            point(&Point::new(rect.x, rect.y));
            point(&Point::new(rect.w, rect.h));
            point(&Point::new(*radius, 0.0));
        }
        Geometry::Ellipse { center, rx, ry } => {
            point(center);
            point(&Point::new(*rx, *ry));
        }
        Geometry::Polygon(points) => points.iter().for_each(point),
        Geometry::Path(ops) => {
            for op in ops {
                match op {
                    PathOp::Move(p) | PathOp::Line(p) => point(p),
                    PathOp::Quad(a, b) => [a, b].into_iter().for_each(&mut point),
                    PathOp::Cubic(a, b, c) => [a, b, c].into_iter().for_each(&mut point),
                    PathOp::Close => {}
                }
            }
        }
        Geometry::Text(t) => {
            point(&Point::new(t.x, t.y));
            point(&Point::new(t.width, t.size));
            point(&Point::new(t.line_height, 0.0));
        }
    }
    out
}

/// Every number is a number, and everything drawn is inside the diagram's size.
fn check_diagram(name: &str, d: &Diagram) {
    assert!(d.width.is_finite() && d.height.is_finite() && d.width >= 0.0 && d.height >= 0.0, "{name}: size {} x {}", d.width, d.height);
    for shape in &d.shapes {
        assert!(numbers(shape).iter().all(|v| v.is_finite()), "{name}: {shape:?}");
    }
    if let Some(b) = shapes::bounds(&d.shapes) {
        assert!(b.x >= -0.5 && b.y >= -0.5 && b.right() <= d.width + 0.5 && b.bottom() <= d.height + 0.5, "{name}: {b:?} outside {} x {}", d.width, d.height);
    }
}

#[test]
fn gallery_diagrams_lay_out() {
    let files = gallery();
    assert!(files.len() > 5);
    for (name, source) in &files {
        for size in [9.0, 13.5] {
            let d = layout(source, size, &mut Fixed).unwrap_or_else(|e| panic!("{name}: {e}"));
            check_diagram(name, &d);
            assert!(!d.shapes.is_empty(), "{name}");
            let svg = to_svg(&d, &DiagramTheme::light());
            assert!(svg.starts_with("<svg") && svg.ends_with("</svg>"), "{name}");
        }
    }
}

#[test]
fn every_case_lays_out_or_says_why_not() {
    for case in load_cases() {
        match layout(&case.source, 13.0, &mut Fixed) {
            Ok(d) => check_diagram(&case.name, &d),
            Err(e) => assert!(!e.to_string().is_empty(), "{}", case.name),
        }
    }
}

#[test]
fn a_big_flowchart_is_quick() {
    let source = std::fs::read_to_string(concat!(env!("CARGO_MANIFEST_DIR"), "/../../../Tests/Mermaid/gallery/flow-big.mmd")).expect("flow-big.mmd is read");
    let chart = flowchart::parse(&Source::read(&source)).expect("it reads");
    assert!(chart.nodes.len() >= 50);
    let started = Instant::now();
    let d = layout(&source, 13.0, &mut Fixed).expect("it lays out");
    let elapsed = started.elapsed().as_secs_f64() * 1000.0;
    check_diagram("flow-big", &d);
    // Unoptimised test builds are several times slower than the app.
    let limit = if cfg!(debug_assertions) { 150.0 } else { 20.0 };
    assert!(elapsed < limit, "{elapsed:.1} ms");
}

/// A pseudo-random sequence, the same on every run.
struct Dice(u64);

impl Dice {
    fn next(&mut self, n: usize) -> usize {
        self.0 = self.0.wrapping_mul(6364136223846793005).wrapping_add(1442695040888963407);
        ((self.0 >> 33) as usize) % n.max(1)
    }
}

fn overlap(a: &Rect, b: &Rect) -> bool {
    a.x < b.right() - 0.5 && b.x < a.right() - 0.5 && a.y < b.bottom() - 0.5 && b.y < a.bottom() - 0.5
}

fn within(inner: &Rect, outer: &Rect) -> bool {
    inner.x >= outer.x - 0.5 && inner.y >= outer.y - 0.5 && inner.right() <= outer.right() + 0.5 && inner.bottom() <= outer.bottom() + 0.5
}

fn check_layered(g: &layered::Graph, l: &layered::Layout, what: &str) {
    let whole = Rect::new(0.0, 0.0, l.width, l.height);
    assert!(l.width.is_finite() && l.height.is_finite(), "{what}");
    for (i, r) in l.nodes.iter().enumerate() {
        assert!([r.x, r.y, r.w, r.h].iter().all(|v| v.is_finite()), "{what}: node {i}");
        assert!(within(r, &whole), "{what}: node {i} {r:?} outside {} x {}", l.width, l.height);
        assert!((r.w - g.nodes[i].w).abs() < 0.01 && (r.h - g.nodes[i].h).abs() < 0.01, "{what}: node {i} resized");
        for (j, other) in l.nodes.iter().enumerate().skip(i + 1) {
            assert!(!overlap(r, other), "{what}: nodes {i} {r:?} and {j} {other:?} overlap");
        }
        let mut c = g.nodes[i].cluster;
        while let Some(k) = c {
            assert!(within(r, &l.clusters[k]), "{what}: node {i} {r:?} outside cluster {k} {:?}", l.clusters[k]);
            c = g.clusters[k].parent;
        }
    }
    for (k, r) in l.clusters.iter().enumerate() {
        assert!(within(r, &whole), "{what}: cluster {k} {r:?} outside");
        if let Some(p) = g.clusters[k].parent {
            assert!(within(r, &l.clusters[p]), "{what}: cluster {k} {r:?} outside its parent {p} {:?}", l.clusters[p]);
        }
        for (j, other) in l.clusters.iter().enumerate().skip(k + 1) {
            if g.clusters[j].parent == g.clusters[k].parent {
                assert!(!overlap(r, other), "{what}: sibling clusters {k} {r:?} and {j} {other:?} overlap");
            }
        }
        // What is not in a cluster stays out of it.
        for (i, n) in l.nodes.iter().enumerate() {
            let mut c = g.nodes[i].cluster;
            let mut inside = false;
            while let Some(x) = c {
                inside |= x == k;
                c = g.clusters[x].parent;
            }
            if !inside {
                assert!(!overlap(n, r), "{what}: node {i} {n:?} inside cluster {k} {r:?}");
            }
        }
    }
    let rect_of = |end: End| match end {
        End::Node(i) => l.nodes[i],
        End::Cluster(c) => l.clusters[c],
    };
    for (e, route) in g.edges.iter().zip(&l.edges) {
        if route.points.is_empty() {
            continue;
        }
        assert!(route.points.iter().chain(&route.label).all(|p| p.x.is_finite() && p.y.is_finite()), "{what}");
        assert!(route.points.iter().all(|p| whole.contains(*p) || within(&Rect::new(p.x, p.y, 0.0, 0.0), &whole)), "{what}: route outside");
        let (first, last) = (route.points[0], route.points[route.points.len() - 1]);
        assert!(within(&Rect::new(first.x, first.y, 0.0, 0.0), &rect_of(e.from)), "{what}: an edge starts outside its node");
        assert!(within(&Rect::new(last.x, last.y, 0.0, 0.0), &rect_of(e.to)), "{what}: an edge ends outside its node");
        assert_eq!(route.label.is_some(), e.label.is_some(), "{what}: label");
    }
}

#[test]
fn layered_layouts_keep_nodes_and_clusters_apart() {
    let mut dice = Dice(7);
    for round in 0..80 {
        let n = 1 + dice.next(28);
        let m = dice.next(6);
        let clusters: Vec<layered::Cluster> = (0..m)
            .map(|c| layered::Cluster {
                parent: if c > 0 && dice.next(2) == 0 { Some(dice.next(c)) } else { None },
                dir: [None, None, Some(Dir::Right), Some(Dir::Down), Some(Dir::Up)][dice.next(5)],
                title: (dice.next(120) as f32, 14.0),
                pad: 10.0,
            })
            .collect();
        let nodes: Vec<layered::Node> = (0..n)
            .map(|_| layered::Node {
                w: 10.0 + dice.next(90) as f32,
                h: 14.0 + dice.next(40) as f32,
                cluster: if m > 0 && dice.next(2) == 0 { Some(dice.next(m)) } else { None },
            })
            .collect();
        let mut edges = Vec::new();
        for _ in 0..dice.next(n * 2 + 1) {
            let end = |dice: &mut Dice| if m > 0 && dice.next(8) == 0 { End::Cluster(dice.next(m)) } else { End::Node(dice.next(n)) };
            let (from, to) = (end(&mut dice), end(&mut dice));
            let label = if dice.next(4) == 0 { Some((20.0 + dice.next(60) as f32, 14.0)) } else { None };
            edges.push(layered::Edge { from, to, minlen: 1 + dice.next(2), weight: 1, label });
        }
        let dir = [Dir::Down, Dir::Up, Dir::Right, Dir::Left][round % 4];
        let g = layered::Graph { dir, node_sep: 30.0, rank_sep: 30.0, edge_sep: 10.0, loop_size: 13.5, nodes, edges, clusters };
        let l = layered::layout(&g);
        check_layered(&g, &l, &format!("round {round}"));
    }
}

#[test]
fn edges_end_on_the_outlines_of_their_nodes() {
    use flowchart::NodeShape as S;
    let m = flowchart::Measures::new(13.0);
    let r = Rect::new(100.0, 100.0, 120.0, 60.0);
    let all = [S::Rect, S::Round, S::Stadium, S::Subroutine, S::Cylinder, S::Circle, S::DoubleCircle, S::Asymmetric, S::Rhombus, S::Hexagon, S::LeanRight, S::LeanLeft, S::Trapezoid, S::InvTrapezoid];
    for shape in all {
        let outline = flowchart::outline(shape, r, &m);
        for k in 0..16 {
            let a = k as f32 / 16.0 * std::f32::consts::TAU;
            let far = Point::new(160.0 + 200.0 * a.cos(), 130.0 + 200.0 * a.sin());
            let mut points = vec![far, Point::new(150.0, 125.0), r.center()];
            shapes::clip_end(&mut points, &outline);
            let end = *points.last().expect("a point");
            let nearest = outline
                .iter()
                .zip(outline.iter().cycle().skip(1))
                .map(|(p, q)| segment_distance(end, *p, *q))
                .fold(f32::MAX, f32::min);
            assert!(nearest < 0.05, "{shape:?} at {k}: {end:?} is {nearest} from the outline");
        }
    }
}

fn segment_distance(p: Point, a: Point, b: Point) -> f32 {
    let (dx, dy) = (b.x - a.x, b.y - a.y);
    let length = dx * dx + dy * dy;
    let t = if length > 0.0 { (((p.x - a.x) * dx + (p.y - a.y) * dy) / length).clamp(0.0, 1.0) } else { 0.0 };
    (p.x - (a.x + t * dx)).hypot(p.y - (a.y + t * dy))
}

#[test]
fn unknown_diagrams_are_unsupported() {
    assert!(matches!(layout("mindmap\n  root", 13.0, &mut Fixed), Err(DiagramError::Unsupported(k)) if k == "mindmap"));
    assert!(matches!(layout("", 13.0, &mut Fixed), Err(DiagramError::Parse { line: 1, .. })));
    assert!(matches!(layout("%% only a comment\n", 13.0, &mut Fixed), Err(DiagramError::Parse { line: 1, .. })));
}

#[test]
fn errors_name_their_line() {
    match layout("flowchart TD\n  A --> B\n  C --> [\n", 13.0, &mut Fixed) {
        Err(DiagramError::Parse { line, .. }) => assert_eq!(line, 3),
        other => panic!("{other:?}"),
    }
}

#[test]
fn svg_names_every_shape() {
    let d = layout("flowchart LR\n  A[One] -.->|two| B((Three))\n  style A fill:#ff0000\n", 13.0, &mut Fixed).expect("it lays out");
    let svg = to_svg(&d, &DiagramTheme::dark());
    assert!(svg.contains(r##"fill="#ff0000""##), "{svg}");
    assert!(svg.contains("<ellipse") && svg.contains("<path") && svg.contains(">One</tspan>"), "{svg}");
    // Each line says its baseline: WebKit does not hand it down from the text, so the words sat high in Safari.
    assert!(svg.contains(r#" dominant-baseline="central">One</tspan>"#), "{svg}");
    assert!(svg.contains("stroke-dasharray"), "{svg}");
}

fn texts_of(d: &Diagram) -> Vec<(String, f32, f32)> {
    d.shapes
        .iter()
        .filter_map(|s| match &s.geometry {
            Geometry::Text(t) => Some((t.lines.join("\n"), t.x, t.y)),
            _ => None,
        })
        .collect()
}

#[test]
fn sequence_messages_keep_their_order() {
    let mut source = String::from("sequenceDiagram\n    participant A\n    participant B\n    participant C\n");
    for i in 0..12 {
        let (from, to) = [("A", "B"), ("B", "C"), ("C", "A"), ("B", "B")][i % 4];
        source += &format!("    {from}->>{to}: m{i}\n");
        if i == 5 {
            source += "    loop again\n    A->>C: inside\n    end\n    Note over A,C: between\n";
        }
    }
    let d = layout(&source, 13.0, &mut Fixed).expect("it lays out");
    check_diagram("sequence", &d);
    let texts = texts_of(&d);
    let ys: Vec<f32> = (0..12).map(|i| texts.iter().find(|t| t.0 == format!("m{i}")).expect("every message is drawn").2).collect();
    assert!(ys.windows(2).all(|w| w[1] > w[0]), "{ys:?}");
    // Each participant is drawn at the top and at the foot.
    assert_eq!(texts.iter().filter(|t| t.0 == "B").count(), 2);
}

#[test]
fn gantt_dates_read_and_write() {
    let day = |y, m, d| gantt::parse_date(&format!("{y:04}-{m:02}-{d:02}"), "YYYY-MM-DD").expect("a date");
    assert_eq!(day(1970, 1, 1), 0.0);
    assert_eq!(day(2000, 3, 1) - day(2000, 2, 28), 2.0 * 86_400_000.0);
    assert_eq!(gantt::parse_date("2023-02-29", "YYYY-MM-DD"), None);
    assert_eq!(gantt::parse_date("2014-1-1", "YYYY-MM-DD"), None);
    assert_eq!(gantt::parse_date("05/03/2024 14:30", "DD/MM/YYYY HH:mm"), Some(day(2024, 3, 5) + 14.5 * 3_600_000.0));
    assert_eq!(gantt::parse_date("Mar 5th 24", "MMM Do YY"), Some(day(2024, 3, 5)));
    assert_eq!(gantt::parse_date("1700000000", "X"), Some(1_700_000_000_000.0));
    assert_eq!(gantt::parse_date("7:05 pm", "h:mm a"), Some(19.0 * 3_600_000.0 + 5.0 * 60_000.0));
    let t = day(2024, 3, 5) + 9.0 * 3_600_000.0;
    assert_eq!(gantt::format_date(t, "%Y-%m-%d %H:%M"), "2024-03-05 09:00");
    assert_eq!(gantt::format_date(t, "%a %b %e, %-I %p"), "Tue Mar  5, 9 AM");
    assert_eq!(gantt::format_date(t, "%A %B %d %j"), "Tuesday March 05 065");
}

#[test]
fn pie_slices_share_the_circle() {
    let d = layout("pie\n    \"A\" : 1\n    \"B\" : 2\n    \"C\" : 1\n    \"Nothing\" : 0", 13.0, &mut Fixed).expect("it lays out");
    check_diagram("pie", &d);
    let slices = d.shapes.iter().filter(|s| matches!(s.geometry, Geometry::Path(_))).count();
    assert_eq!(slices, 3, "an empty slice draws nothing");
    let texts: Vec<String> = texts_of(&d).into_iter().map(|t| t.0).collect();
    for share in ["50%", "25%"] {
        assert!(texts.iter().any(|t| t == share), "{texts:?}");
    }
    // The legend names every slice, the largest first.
    let legend: Vec<&String> = texts.iter().filter(|t| !t.ends_with('%')).collect();
    assert_eq!(legend, ["B", "A", "C", "Nothing"]);
}

#[test]
fn gantt_bars_follow_their_dates() {
    let source = "gantt\n    dateFormat YYYY-MM-DD\n    section One\n    First  :a, 2024-01-01, 2d\n    Second :after a, 2d\n    section Two\n    Third  :2024-01-02, 1d";
    let d = layout(source, 13.0, &mut Fixed).expect("it lays out");
    check_diagram("gantt", &d);
    // Bars are the rounded rectangles, in the order of their tasks.
    let bars: Vec<Rect> = d
        .shapes
        .iter()
        .filter_map(|s| match s.geometry {
            Geometry::Rect { rect, radius } if radius > 0.0 => Some(rect),
            _ => None,
        })
        .collect();
    assert_eq!(bars.len(), 3);
    let (first, second, third) = (bars[0], bars[1], bars[2]);
    let day = first.w / 2.0;
    assert!((second.x - first.right()).abs() < 0.01 && (second.w - first.w).abs() < 0.01, "{bars:?}");
    assert!((third.x - (first.x + day)).abs() < 0.01 && (third.w - day).abs() < 0.01, "{bars:?}");
    assert!(first.y < second.y && second.y < third.y, "{bars:?}");
}

#[test]
fn class_boxes_stay_apart() {
    for (name, source) in gallery().iter().filter(|(name, _)| name.starts_with("class-")) {
        let d = layout(source, 13.0, &mut Fixed).expect("it lays out");
        let boxes: Vec<Rect> = d
            .shapes
            .iter()
            .filter(|s| s.fill == Paint::Role(Role::NodeFill))
            .filter_map(|s| match s.geometry {
                Geometry::Rect { rect, .. } => Some(rect),
                _ => None,
            })
            .collect();
        assert!(!boxes.is_empty(), "{name}");
        for (i, a) in boxes.iter().enumerate() {
            for b in &boxes[i + 1..] {
                assert!(!overlap(a, b), "{name}: {a:?} and {b:?} overlap");
            }
        }
        // Every member is drawn inside its class.
        for (text, x, y) in texts_of(&d).iter().filter(|t| t.0.starts_with('+') || t.0.starts_with('-')) {
            assert!(boxes.iter().any(|b| b.contains(Point::new(*x + 1.0, *y + 1.0))), "{name}: {text} outside every class");
        }
    }
}

#[test]
fn composite_states_hold_their_states() {
    let source = gallery().into_iter().find(|(name, _)| name == "state-composite.mmd").expect("the sample").1;
    let d = layout(&source, 13.0, &mut Fixed).expect("it lays out");
    check_diagram("state-composite", &d);
    let texts = texts_of(&d);
    let at = |name: &str| texts.iter().find(|t| t.0 == name).map(|t| Point::new(t.1, t.2 + 1.0)).expect("drawn");
    let composites: Vec<Rect> = d
        .shapes
        .iter()
        .filter(|s| s.fill == Paint::Role(Role::ClusterFill))
        .filter_map(|s| match s.geometry {
            Geometry::Rect { rect, .. } => Some(rect),
            _ => None,
        })
        .collect();
    let holder = |name: &str| composites.iter().position(|r| r.contains(at(name)));
    assert_eq!(holder("ReadIndex"), holder("Loading"));
    assert_eq!(holder("Clean"), holder("Ready"));
    assert!(holder("Loading").is_some() && holder("Loading") != holder("Ready"));
    assert_eq!(holder("Idle"), None);
    // Ready lays out its states left to right, as it asks.
    assert!(at("Clean").x < at("Dirty").x && (at("Clean").y - at("Dirty").y).abs() < 1.0);
}

#[test]
fn relationships_meet_their_entities_apart() {
    for (name, source) in gallery().iter().filter(|(name, _)| name.starts_with("er-")) {
        let d = layout(source, 13.0, &mut Fixed).expect("it lays out");
        let boxes: Vec<Rect> = d
            .shapes
            .iter()
            .filter(|s| s.fill == Paint::Role(Role::NodeFill))
            .filter_map(|s| match s.geometry {
                Geometry::Rect { rect, .. } => Some(rect),
                _ => None,
            })
            .collect();
        assert!(boxes.len() > 3, "{name}");
        for (i, a) in boxes.iter().enumerate() {
            for b in &boxes[i + 1..] {
                assert!(!overlap(a, b), "{name}: {a:?} and {b:?} overlap");
            }
        }
        // Each line starts and ends on the side of an entity, and no two ends meet in one place. (The straight
        // strokes of crow's feet are not lines between entities.)
        let mut ends: Vec<Point> = Vec::new();
        for shape in d.shapes.iter().filter(|s| s.stroke == Paint::Role(Role::Edge) && s.fill == Paint::None) {
            let Geometry::Path(ops) = &shape.geometry else { continue };
            if !ops.iter().any(|op| matches!(op, PathOp::Cubic(..))) {
                continue;
            }
            let points: Vec<Point> = ops
                .iter()
                .filter_map(|op| match op {
                    PathOp::Move(p) | PathOp::Line(p) | PathOp::Quad(_, p) | PathOp::Cubic(_, _, p) => Some(*p),
                    PathOp::Close => None,
                })
                .collect();
            for end in [points[0], points[points.len() - 1]] {
                let on_side = boxes.iter().any(|b| {
                    let inside = b.x - 0.5 <= end.x && end.x <= b.right() + 0.5 && b.y - 0.5 <= end.y && end.y <= b.bottom() + 0.5;
                    let edge = (end.x - b.x).abs().min((end.x - b.right()).abs()).min((end.y - b.y).abs()).min((end.y - b.bottom()).abs());
                    inside && edge < 0.5
                });
                assert!(on_side, "{name}: a line ends at {end:?}, on no entity's side");
                assert!(ends.iter().all(|e| shapes::distance(*e, end) > 13.0), "{name}: two lines end at {end:?}");
                ends.push(end);
            }
        }
        assert!(ends.len() >= 8, "{name}");
    }
}
