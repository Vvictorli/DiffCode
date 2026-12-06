//! The layered layout flowcharts, class, state and ER diagrams share (after Sugiyama): cycles broken, nodes ranked
//! by network simplex, long edges split by dummy nodes, crossings reduced by barycentre sweeps and transposition,
//! coordinates assigned by Brandes–Köpf, edges as runs of points through their dummies.
//!
//! Ranks are doubled: nodes stand on even ranks and every edge has a point on the odd rank between, where its
//! label is placed, so edges leave and reach nodes smoothly. A cluster no edge crosses is laid out on its own, in
//! its own direction, and stands as one node in its parent; any other cluster is laid out with its parent, its
//! members kept together in every layer between border nodes whose chains are its sides.
//!
//! Everything is worked out top to bottom; the other directions swap and mirror at the end.

use std::collections::{HashMap, HashSet};

use super::shapes::segment_hits;
use super::{Point, Rect};

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum Dir {
    Down,
    Up,
    Right,
    Left,
}

impl Dir {
    /// `TB`, `TD`, `BT`, `LR`, `RL` (and the arrows `v ^ > <`).
    pub fn parse(text: &str) -> Option<Dir> {
        match text.trim().to_ascii_uppercase().as_str() {
            "TB" | "TD" | "V" => Some(Dir::Down),
            "BT" | "^" => Some(Dir::Up),
            "LR" | ">" => Some(Dir::Right),
            "RL" | "<" => Some(Dir::Left),
            _ => None,
        }
    }

    #[cfg(test)]
    pub fn name(self) -> &'static str {
        match self {
            Dir::Down => "TB",
            Dir::Up => "BT",
            Dir::Right => "LR",
            Dir::Left => "RL",
        }
    }

    fn across(self) -> bool {
        matches!(self, Dir::Right | Dir::Left)
    }
}

/// An end of an edge: a node, or a cluster as a whole.
#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub(crate) enum End {
    Node(usize),
    Cluster(usize),
}

/// What is laid out: sizes are as drawn, whatever the direction.
pub(crate) struct Graph {
    pub dir: Dir,
    /// Between nodes side by side, between ranks, and between edges side by side.
    pub node_sep: f32,
    pub rank_sep: f32,
    pub edge_sep: f32,
    /// How far a loop from a node back to itself reaches out of its side; each further loop reaches as far again.
    pub loop_size: f32,
    pub nodes: Vec<Node>,
    pub edges: Vec<Edge>,
    pub clusters: Vec<Cluster>,
}

pub(crate) struct Node {
    pub w: f32,
    pub h: f32,
    /// The innermost cluster it is in.
    pub cluster: Option<usize>,
}

pub(crate) struct Edge {
    pub from: End,
    pub to: End,
    /// How many ranks apart its ends are at least.
    pub minlen: usize,
    pub weight: i32,
    /// The size of its label.
    pub label: Option<(f32, f32)>,
}

pub(crate) struct Cluster {
    pub parent: Option<usize>,
    /// Its own direction, kept when no edge crosses it.
    pub dir: Option<Dir>,
    /// The size of its title, drawn at its top (0 by 0 for none).
    pub title: (f32, f32),
    /// The room inside it around what it holds.
    pub pad: f32,
}

/// Where everything went, in points from the layout's top left corner.
#[derive(Clone, Debug, Default)]
pub(crate) struct Layout {
    pub width: f32,
    pub height: f32,
    pub nodes: Vec<Rect>,
    pub clusters: Vec<Rect>,
    pub edges: Vec<Route>,
}

/// An edge's way: from the centre of what it leaves (or of the node standing in for a cluster) through its bends
/// to the centre of what it reaches, for the caller to cut where the ends' outlines are. Empty for an edge that is
/// not drawn (one between a cluster and what it holds).
#[derive(Clone, Debug, Default, PartialEq)]
pub(crate) struct Route {
    pub points: Vec<Point>,
    pub label: Option<Point>,
}

/// Where a cluster's title stands: centred, this far below the cluster's top.
pub(crate) fn title_top(pad: f32) -> f32 {
    pad * 0.5
}

/// The room a cluster keeps above what it holds: its title, and padding.
fn top_room(c: &Cluster) -> f32 {
    if c.title.1 > 0.0 {
        c.title.1 + c.pad * 1.5
    } else {
        c.pad
    }
}

pub(crate) fn layout(g: &Graph) -> Layout {
    let mut engine = Engine::new(g);
    let placed = engine.scope(None, g.dir);
    engine.out.width = placed.w;
    engine.out.height = placed.h;
    engine.out
}

/// What a scope placed, in its own coordinates.
#[derive(Default)]
struct Placed {
    w: f32,
    h: f32,
    nodes: Vec<usize>,
    clusters: Vec<usize>,
    edges: Vec<usize>,
}

#[derive(Clone, Copy, PartialEq, Eq, Hash, Debug)]
enum Item {
    Node(usize),
    Box(usize),
}

struct Engine<'a> {
    g: &'a Graph,
    isolated: Vec<bool>,
    /// The isolated clusters each node and each cluster is inside, innermost first (a cluster's own first, if it is
    /// isolated).
    node_chain: Vec<Vec<usize>>,
    cluster_chain: Vec<Vec<usize>>,
    /// Edges between a cluster and what it holds: not drawn.
    dropped: Vec<bool>,
    out: Layout,
}

impl<'a> Engine<'a> {
    fn new(g: &'a Graph) -> Engine<'a> {
        let ancestors = |mut c: Option<usize>| {
            let mut out = Vec::new();
            while let Some(k) = c {
                if out.contains(&k) || out.len() > g.clusters.len() {
                    break;
                }
                out.push(k);
                c = g.clusters[k].parent;
            }
            out
        };
        // The clusters each end of an edge is strictly inside.
        let inside = |end: End| match end {
            End::Node(n) => ancestors(g.nodes[n].cluster),
            End::Cluster(c) => ancestors(g.clusters[c].parent),
        };
        let mut dropped = vec![false; g.edges.len()];
        let mut crossed = vec![false; g.clusters.len()];
        for (i, e) in g.edges.iter().enumerate() {
            let (a, b) = (inside(e.from), inside(e.to));
            let holds = |end: End, other: &[usize]| matches!(end, End::Cluster(c) if other.contains(&c));
            if holds(e.from, &b) || holds(e.to, &a) || e.from == e.to && matches!(e.from, End::Cluster(_)) {
                dropped[i] = true;
                continue;
            }
            for k in a.iter().filter(|k| !b.contains(k)).chain(b.iter().filter(|k| !a.contains(k))) {
                crossed[*k] = true;
            }
        }
        let isolated: Vec<bool> = crossed.iter().map(|c| !c).collect();
        let node_chain = g.nodes.iter().map(|n| ancestors(n.cluster).into_iter().filter(|k| isolated[*k]).collect()).collect();
        let cluster_chain = (0..g.clusters.len()).map(|c| ancestors(Some(c)).into_iter().filter(|k| isolated[*k]).collect()).collect();
        let out = Layout {
            width: 0.0,
            height: 0.0,
            nodes: vec![Rect::default(); g.nodes.len()],
            clusters: vec![Rect::default(); g.clusters.len()],
            edges: vec![Route::default(); g.edges.len()],
        };
        Engine { g, isolated, node_chain, cluster_chain, dropped, out }
    }

    /// The isolated cluster a cluster's parent is laid out in (None: the top).
    fn home_of_parent(&self, c: usize) -> Option<usize> {
        let parent = self.g.clusters[c].parent?;
        self.cluster_chain[parent].first().copied()
    }

    /// What stands for a node or a cluster in a scope: itself, or the isolated cluster of the scope it is inside.
    /// None when it is not in the scope at all.
    fn item_in(&self, end: End, scope: Option<usize>) -> Option<Item> {
        let (chain, own) = match end {
            End::Node(n) => (&self.node_chain[n], Item::Node(n)),
            End::Cluster(c) => (&self.cluster_chain[c], Item::Box(c)),
        };
        let at = match scope {
            Some(s) => chain.iter().position(|k| *k == s)?,
            None => chain.len(),
        };
        if at == 0 {
            return match end {
                End::Cluster(c) if self.isolated[c] => None,
                End::Cluster(c) => self.representative(c, scope),
                End::Node(_) => Some(own),
            };
        }
        Some(Item::Box(chain[at - 1]))
    }

    /// A node of a crossed cluster that edges to the cluster are drawn to (and cut at its sides).
    fn representative(&self, c: usize, scope: Option<usize>) -> Option<Item> {
        let g = self.g;
        let within = |mut k: Option<usize>| {
            while let Some(x) = k {
                if x == c {
                    return true;
                }
                k = g.clusters[x].parent;
            }
            false
        };
        if let Some(n) = (0..g.nodes.len()).find(|&n| within(g.nodes[n].cluster)) {
            return self.item_in(End::Node(n), scope);
        }
        (0..g.clusters.len()).find(|&d| d != c && within(Some(d))).and_then(|d| self.item_in(End::Cluster(d), scope))
    }

    /// Lays out what stands directly in `scope` (the top, or an isolated cluster), clusters inside it first.
    fn scope(&mut self, scope: Option<usize>, dir: Dir) -> Placed {
        let g = self.g;
        let boxes: Vec<usize> = (0..g.clusters.len()).filter(|&c| self.isolated[c] && self.home_of_parent(c) == scope).collect();
        let mut inner: HashMap<usize, Placed> = HashMap::new();
        for &d in &boxes {
            let placed = self.scope(Some(d), g.clusters[d].dir.unwrap_or(dir));
            inner.insert(d, placed);
        }
        let mut items: Vec<Item> = (0..g.nodes.len()).filter(|&n| self.node_chain[n].first().copied() == scope).map(Item::Node).collect();
        items.extend(boxes.iter().map(|&d| Item::Box(d)));
        let index: HashMap<Item, usize> = items.iter().enumerate().map(|(i, it)| (*it, i)).collect();

        // The clusters laid out with this scope, numbered here.
        let compound: Vec<usize> = (0..g.clusters.len()).filter(|&c| !self.isolated[c] && self.cluster_chain[c].first().copied() == scope).collect();
        let local: HashMap<usize, usize> = compound.iter().enumerate().map(|(i, c)| (*c, i)).collect();
        let parent: Vec<Option<usize>> = compound.iter().map(|&c| g.clusters[c].parent.and_then(|p| local.get(&p).copied())).collect();
        let group_of = |cluster: Option<usize>| cluster.and_then(|c| local.get(&c).copied());

        let mut sizes = Vec::new();
        let mut groups = Vec::new();
        for item in &items {
            match *item {
                Item::Node(n) => {
                    sizes.push((g.nodes[n].w, g.nodes[n].h));
                    groups.push(group_of(g.nodes[n].cluster));
                }
                Item::Box(d) => {
                    let p = &inner[&d];
                    let c = &g.clusters[d];
                    let w = p.w.max(c.title.0) + 2.0 * c.pad;
                    let h = p.h + top_room(c) + c.pad;
                    sizes.push((w, h));
                    groups.push(group_of(c.parent));
                }
            }
        }

        let mut edges = Vec::new();
        let mut loops = Vec::new();
        let mut placed_edges = Vec::new();
        for (i, e) in g.edges.iter().enumerate() {
            if self.dropped[i] {
                continue;
            }
            let (Some(a), Some(b)) = (self.item_in(e.from, scope), self.item_in(e.to, scope)) else { continue };
            let (Some(&ia), Some(&ib)) = (index.get(&a), index.get(&b)) else { continue };
            if ia == ib {
                // Inside one isolated cluster it is that cluster's; a node to itself is a loop.
                if matches!(a, Item::Node(_)) && e.from == e.to {
                    loops.push(Loop { item: ia, edge: i, label: e.label });
                    placed_edges.push(i);
                }
                continue;
            }
            edges.push(Link { from: ia, to: ib, minlen: e.minlen.max(1), weight: e.weight.max(0), label: e.label, edge: i });
            placed_edges.push(i);
        }

        let clusters: Vec<ClusterSpec> = compound
            .iter()
            .zip(&parent)
            .map(|(&c, &p)| ClusterSpec { parent: p, title: g.clusters[c].title, pad: g.clusters[c].pad, top: top_room(&g.clusters[c]) })
            .collect();
        let spec = Spec { dir, node_sep: g.node_sep, rank_sep: g.rank_sep, edge_sep: g.edge_sep, loop_size: g.loop_size, sizes, groups, clusters, edges, loops };
        let result = arrange(&spec);

        // Results into the layout, in this scope's coordinates.
        let mut placed = Placed { w: result.width, h: result.height, ..Placed::default() };
        for (i, item) in items.iter().enumerate() {
            match *item {
                Item::Node(n) => {
                    self.out.nodes[n] = result.items[i];
                    placed.nodes.push(n);
                }
                Item::Box(d) => {
                    let r = result.items[i];
                    self.out.clusters[d] = r;
                    placed.clusters.push(d);
                    let p = inner.remove(&d).unwrap_or_default();
                    let c = &g.clusters[d];
                    let dx = r.x + (r.w - p.w) / 2.0;
                    let dy = r.y + top_room(c);
                    self.translate(&p, dx, dy);
                    placed.nodes.extend(p.nodes);
                    placed.clusters.extend(p.clusters);
                    placed.edges.extend(p.edges);
                }
            }
        }
        for (k, &c) in compound.iter().enumerate() {
            self.out.clusters[c] = result.clusters[k];
            placed.clusters.push(c);
        }
        for (route, edge) in result.routes.into_iter().zip(spec.edges.iter().map(|l| l.edge).chain(spec.loops.iter().map(|l| l.edge))) {
            self.out.edges[edge] = route;
        }
        placed.edges.extend(placed_edges);
        placed
    }

    fn translate(&mut self, p: &Placed, dx: f32, dy: f32) {
        for &n in &p.nodes {
            self.out.nodes[n].x += dx;
            self.out.nodes[n].y += dy;
        }
        for &c in &p.clusters {
            self.out.clusters[c].x += dx;
            self.out.clusters[c].y += dy;
        }
        for &e in &p.edges {
            let route = &mut self.out.edges[e];
            for q in route.points.iter_mut().chain(route.label.iter_mut()) {
                q.x += dx;
                q.y += dy;
            }
        }
    }
}

/// An edge of a scope, between two of its items.
struct Link {
    from: usize,
    to: usize,
    minlen: usize,
    weight: i32,
    label: Option<(f32, f32)>,
    edge: usize,
}

struct ClusterSpec {
    parent: Option<usize>,
    title: (f32, f32),
    pad: f32,
    /// The room above what it holds.
    top: f32,
}

/// One scope, ready to be laid out: items with their sizes as drawn and the cluster each is in, edges, loops.
struct Spec {
    dir: Dir,
    node_sep: f32,
    rank_sep: f32,
    edge_sep: f32,
    loop_size: f32,
    sizes: Vec<(f32, f32)>,
    groups: Vec<Option<usize>>,
    clusters: Vec<ClusterSpec>,
    edges: Vec<Link>,
    /// Edges from a node to itself: the node, the edge, its label's size.
    loops: Vec<Loop>,
}

/// An edge from an item to itself, and its label's size.
struct Loop {
    item: usize,
    edge: usize,
    label: Option<(f32, f32)>,
}

struct Arranged {
    width: f32,
    height: f32,
    items: Vec<Rect>,
    clusters: Vec<Rect>,
    /// The edges' routes, then the loops'.
    routes: Vec<Route>,
}

#[derive(Clone, Copy, PartialEq, Debug)]
enum Kind {
    Item,
    Dummy,
    Label,
    Border { cluster: usize, left: bool },
}

/// The layered graph of a scope, top to bottom.
struct Layered {
    w: Vec<f32>,
    h: Vec<f32>,
    kind: Vec<Kind>,
    group: Vec<Option<usize>>,
    rank: Vec<usize>,
    up: Vec<Vec<usize>>,
    down: Vec<Vec<usize>>,
    /// Room kept on a node's right for its loops.
    loop_room: Vec<f32>,
    /// Extra room inside a cluster's border, where its title needs it.
    extra: Vec<f32>,
}

impl Layered {
    fn add(&mut self, w: f32, h: f32, kind: Kind, group: Option<usize>, rank: usize) -> usize {
        self.w.push(w);
        self.h.push(h);
        self.kind.push(kind);
        self.group.push(group);
        self.rank.push(rank);
        self.up.push(Vec::new());
        self.down.push(Vec::new());
        self.loop_room.push(0.0);
        self.extra.push(0.0);
        self.w.len() - 1
    }

    fn link(&mut self, a: usize, b: usize) {
        self.down[a].push(b);
        self.up[b].push(a);
    }
}

/// The room on each side of a cluster inside it, top to bottom: before its first rank, after its last, on its left
/// and on its right.
struct Sides {
    start: f32,
    end: f32,
    lo: f32,
    hi: f32,
}

fn sides(c: &ClusterSpec, dir: Dir) -> Sides {
    let (top, other) = (c.top, c.pad);
    match dir {
        Dir::Down => Sides { start: top, end: other, lo: other, hi: other },
        Dir::Up => Sides { start: other, end: top, lo: other, hi: other },
        Dir::Right | Dir::Left => Sides { start: other, end: other, lo: top, hi: other },
    }
}

fn arrange(spec: &Spec) -> Arranged {
    let n = spec.sizes.len();
    let m = spec.clusters.len();
    if n == 0 {
        return Arranged { width: 0.0, height: 0.0, items: Vec::new(), clusters: vec![Rect::default(); m], routes: Vec::new() };
    }
    let across = spec.dir.across();
    let tb = |(w, h): (f32, f32)| if across { (h, w) } else { (w, h) };

    // Cycles broken by depth-first search in the order things were written.
    let reversed = break_cycles(n, &spec.edges);
    let ends = |i: usize| {
        let l = &spec.edges[i];
        if reversed[i] {
            (l.to, l.from)
        } else {
            (l.from, l.to)
        }
    };
    let simplex_edges: Vec<(usize, usize, i32, i32)> = (0..spec.edges.len())
        .map(|i| {
            let (a, b) = ends(i);
            (a, b, 2 * spec.edges[i].minlen as i32, spec.edges[i].weight)
        })
        .collect();
    let ranks = rank(n, &simplex_edges);

    let mut lg = Layered { w: vec![], h: vec![], kind: vec![], group: vec![], rank: vec![], up: vec![], down: vec![], loop_room: vec![], extra: vec![] };
    for i in 0..n {
        let (w, h) = tb(spec.sizes[i]);
        lg.add(w, h, Kind::Item, spec.groups[i], ranks[i] as usize);
    }
    let cparent: Vec<Option<usize>> = spec.clusters.iter().map(|c| c.parent).collect();
    let chain_of = |g: Option<usize>| {
        let mut out = Vec::new();
        let mut k = g;
        while let Some(c) = k {
            out.push(c);
            k = cparent[c];
        }
        out
    };
    // The ranks each cluster spans.
    let mut span: Vec<(usize, usize)> = vec![(usize::MAX, 0); m];
    for i in 0..n {
        for c in chain_of(spec.groups[i]) {
            span[c].0 = span[c].0.min(lg.rank[i]);
            span[c].1 = span[c].1.max(lg.rank[i]);
        }
    }
    for s in &mut span {
        if s.0 == usize::MAX {
            *s = (0, 0);
        }
    }

    // Long edges become chains of dummies; a label stands on the middle rank.
    let mut chains: Vec<Vec<usize>> = Vec::new();
    for (i, edge) in spec.edges.iter().enumerate() {
        let (a, b) = ends(i);
        let (ra, rb) = (lg.rank[a], lg.rank[b]);
        let (ca, cb) = (chain_of(lg.group[a]), chain_of(lg.group[b]));
        let mid = ra + (rb - ra) / 2;
        let mut chain = vec![a];
        for r in ra + 1..rb {
            let in_a = ca.iter().copied().find(|&c| !cb.contains(&c) && span[c].1 >= r);
            let in_b = cb.iter().copied().find(|&c| !ca.contains(&c) && span[c].0 <= r);
            let shared = ca.iter().copied().find(|c| cb.contains(c));
            let group = match (in_a, in_b) {
                (Some(x), Some(y)) => Some(if r - ra <= rb - r { x } else { y }),
                (Some(x), None) => Some(x),
                (None, Some(y)) => Some(y),
                (None, None) => shared,
            };
            let v = match edge.label.filter(|_| r == mid) {
                Some(size) => {
                    let (w, h) = tb(size);
                    lg.add(w, h, Kind::Label, group, r)
                }
                None => lg.add(0.0, 0.0, Kind::Dummy, group, r),
            };
            chain.push(v);
        }
        chain.push(b);
        for pair in chain.windows(2) {
            lg.link(pair[0], pair[1]);
        }
        chains.push(chain);
    }

    // Loops keep room on their node's right, for themselves and their labels.
    let loop_size = spec.loop_size;
    let mut loop_count = vec![0usize; n];
    let mut loop_label = vec![0.0f32; n];
    for &Loop { item, label, .. } in &spec.loops {
        loop_count[item] += 1;
        if let Some(size) = label {
            loop_label[item] = loop_label[item].max(tb(size).0 + 8.0);
        }
    }
    for item in 0..n {
        if loop_count[item] > 0 {
            lg.loop_room[item] = loop_size * loop_count[item] as f32 + loop_label[item] + spec.node_sep * 0.25;
        }
    }

    let max_rank = lg.rank.iter().copied().max().unwrap_or(0);
    let mut layers = initial_order(&lg, max_rank);
    let mut gpos = cluster_positions(&lg, &layers, m, &cparent);
    for (r, layer) in layers.iter_mut().enumerate() {
        let keys: HashMap<usize, f32> = layer.iter().enumerate().map(|(i, v)| (*v, i as f32)).collect();
        *layer = sort_layer(layer, &keys, r, &lg.group, &cparent, &span, &gpos, None);
    }
    order(&lg, &mut layers, &cparent, &span, &mut gpos);

    // Border nodes: the sides of each cluster laid out with the scope, one pair on each of its ranks.
    let mut borders: Vec<HashMap<usize, (usize, usize)>> = vec![HashMap::new(); max_rank + 1];
    for (c, &(r0, r1)) in span.iter().enumerate() {
        let mut previous: Option<(usize, usize)> = None;
        for (r, layer_borders) in borders.iter_mut().enumerate().take(r1 + 1).skip(r0) {
            let left = lg.add(0.0, 0.0, Kind::Border { cluster: c, left: true }, Some(c), r);
            let right = lg.add(0.0, 0.0, Kind::Border { cluster: c, left: false }, Some(c), r);
            if let Some((pl, pr)) = previous {
                lg.link(pl, left);
                lg.link(pr, right);
            }
            previous = Some((left, right));
            layer_borders.insert(c, (left, right));
        }
    }
    for (r, layer) in layers.iter_mut().enumerate() {
        let keys: HashMap<usize, f32> = layer.iter().enumerate().map(|(i, v)| (*v, i as f32)).collect();
        *layer = sort_layer(layer, &keys, r, &lg.group, &cparent, &span, &gpos, Some(&borders[r]));
    }

    let side: Vec<Sides> = spec.clusters.iter().map(|c| sides(c, spec.dir)).collect();
    let (node_sep, edge_sep) = (spec.node_sep, spec.edge_sep);
    let sep = |lg: &Layered, u: usize, v: usize| -> f32 {
        let half = |k: Kind| match k {
            Kind::Dummy | Kind::Label => edge_sep / 2.0,
            _ => node_sep / 2.0,
        };
        let mut s = lg.w[u] / 2.0 + lg.w[v] / 2.0 + lg.loop_room[u];
        match (lg.kind[u], lg.kind[v]) {
            (Kind::Border { cluster, left: true }, _) => s += side[cluster].lo + lg.extra[u],
            (_, Kind::Border { cluster, left: false }) => s += side[cluster].hi + lg.extra[v],
            (a, b) => s += half(a) + half(b),
        }
        s
    };

    // Across the ranks a cluster is as wide as its title, at least.
    if !across {
        let mut deepest: Vec<usize> = (0..m).collect();
        deepest.sort_by_key(|&c| std::cmp::Reverse(chain_of(Some(c)).len()));
        for c in deepest {
            let r = span[c].0;
            let Some(&(left, right)) = borders[r].get(&c) else { continue };
            let layer = &layers[r];
            let (Some(a), Some(b)) = (layer.iter().position(|v| *v == left), layer.iter().position(|v| *v == right)) else { continue };
            let natural: f32 = (a..b).map(|i| sep(&lg, layer[i], layer[i + 1])).sum();
            let needed = spec.clusters[c].title.0 + 2.0 * spec.clusters[c].pad;
            if natural < needed {
                lg.extra[left] = (needed - natural) / 2.0;
                lg.extra[right] = (needed - natural) / 2.0;
            }
        }
    }

    let mut xs = position_x(&lg, &layers, &|u, v| sep(&lg, u, v));
    straighten(&lg, &layers, &chains, &mut xs, &|u, v| sep(&lg, u, v));

    // Ranks top to bottom: the space between two is half the rank separation, more where clusters start and end.
    let thickness: Vec<f32> = layers.iter().map(|l| l.iter().map(|v| lg.h[*v]).fold(0.0, f32::max)).collect();
    let mut start_room = vec![0.0f32; m];
    let mut end_room = vec![0.0f32; m];
    let mut deepest: Vec<usize> = (0..m).collect();
    deepest.sort_by_key(|&c| std::cmp::Reverse(chain_of(Some(c)).len()));
    let mut bump = vec![0.0f32; m];
    let mut ys = Vec::new();
    for pass in 0..2 {
        for v in start_room.iter_mut().chain(end_room.iter_mut()) {
            *v = 0.0;
        }
        for &c in &deepest {
            start_room[c] += side[c].start + bump[c];
            end_room[c] += side[c].end + bump[c];
            if let Some(p) = cparent[c] {
                if span[p].0 == span[c].0 {
                    start_room[p] = start_room[p].max(start_room[c]);
                }
                if span[p].1 == span[c].1 {
                    end_room[p] = end_room[p].max(end_room[c]);
                }
            }
        }
        let mut starts = vec![0.0f32; max_rank + 1];
        let mut ends = vec![0.0f32; max_rank + 1];
        for c in 0..m {
            starts[span[c].0] = starts[span[c].0].max(start_room[c]);
            ends[span[c].1] = ends[span[c].1].max(end_room[c]);
        }
        ys = vec![0.0f32; max_rank + 1];
        let mut y = starts[0] + thickness[0] / 2.0;
        for r in 0..=max_rank {
            if r > 0 {
                y += thickness[r - 1] / 2.0 + spec.rank_sep / 2.0 + ends[r - 1] + starts[r] + thickness[r] / 2.0;
            }
            ys[r] = y;
        }
        if pass == 1 || !across {
            break;
        }
        // Along the ranks a cluster is as long as its title, at least.
        let mut any = false;
        for c in 0..m {
            let extent = ys[span[c].1] + thickness[span[c].1] / 2.0 + end_room[c] - (ys[span[c].0] - thickness[span[c].0] / 2.0 - start_room[c]);
            let needed = spec.clusters[c].title.0 + 2.0 * spec.clusters[c].pad;
            if extent < needed {
                bump[c] = (needed - extent) / 2.0;
                any = true;
            }
        }
        if !any {
            break;
        }
    }

    // Everything in top-to-bottom space, then turned to the direction.
    let total = lg.w.len();
    let pos: Vec<Point> = (0..total).map(|v| Point::new(xs[v], ys[lg.rank[v]])).collect();
    let mut item_rects: Vec<Rect> = (0..n).map(|i| Rect::centered(pos[i], lg.w[i], lg.h[i])).collect();
    let mut cluster_rects = vec![Rect::default(); m];
    for (c, rect) in cluster_rects.iter_mut().enumerate() {
        let (r0, r1) = span[c];
        let Some(&(left, right)) = borders[r0].get(&c) else { continue };
        let top = ys[r0] - thickness[r0] / 2.0 - start_room[c];
        let bottom = ys[r1] + thickness[r1] / 2.0 + end_room[c];
        *rect = Rect::new(xs[left], top, xs[right] - xs[left], bottom - top);
    }
    // A step of an edge that would cut through a node in the rank it leaves or enters crosses the edge of that
    // rank's band upright instead: where the bend stands, or within the width of the node it ends at.
    let blocked = |a: Point, b: Point, r: usize, own: usize| {
        layers[r].iter().any(|&v| {
            let near = Rect::centered(pos[v], lg.w[v] + 6.0, lg.h[v] + 6.0);
            v != own && lg.kind[v] == Kind::Item && segment_hits(a, b, near)
        })
    };
    let port = |v: usize, from: Point, y: f32| -> f32 {
        let p = pos[v];
        if lg.kind[v] != Kind::Item {
            return p.x;
        }
        let t = if (from.y - p.y).abs() > 1e-3 { (y - p.y) / (from.y - p.y) } else { 0.0 };
        let reach = (lg.w[v] / 2.0 - (lg.w[v] * 0.2).min(12.0)).max(0.0);
        (p.x + (from.x - p.x) * t).clamp(p.x - reach, p.x + reach)
    };
    let mut routes: Vec<Route> = Vec::new();
    for (i, chain) in chains.iter().enumerate() {
        let mut points: Vec<Point> = vec![pos[chain[0]]];
        for pair in chain.windows(2) {
            let (u, w) = (pair[0], pair[1]);
            let (a, b) = (pos[u], pos[w]);
            let (ru, rw) = (lg.rank[u], lg.rank[w]);
            // A node is left and reached upright through its own side: from a point just inside it.
            let within = |v: usize| (lg.h[v] / 4.0).min(4.0);
            if blocked(a, b, ru, u) {
                let bottom = ys[ru] + thickness[ru] / 2.0;
                let x = port(u, b, bottom);
                let y = if lg.kind[u] == Kind::Item { a.y + lg.h[u] / 2.0 - within(u) } else { bottom };
                points.push(Point::new(x, y));
                points.push(Point::new(x, bottom + (ys[rw] - bottom).max(0.0) * 0.6));
            }
            if blocked(a, b, rw, w) {
                let top = ys[rw] - thickness[rw] / 2.0;
                let x = port(w, a, top);
                points.push(Point::new(x, top - (top - ys[ru]).max(0.0) * 0.6));
                let y = if lg.kind[w] == Kind::Item { b.y - lg.h[w] / 2.0 + within(w) } else { top };
                points.push(Point::new(x, y));
            }
            points.push(b);
        }
        let label = chain.iter().find(|v| lg.kind[**v] == Kind::Label).map(|v| pos[*v]);
        if reversed[i] {
            points.reverse();
        }
        routes.push(Route { points, label });
    }
    // The labels of a node's loops stand one above the other beside them.
    let mut label_stack = vec![0.0f32; n];
    for &Loop { item, label, .. } in &spec.loops {
        label_stack[item] += label.map_or(0.0, |size| tb(size).1 + 4.0);
    }
    let mut label_top: Vec<f32> = (0..n).map(|item| -label_stack[item] / 2.0).collect();
    let mut seen_loops = vec![0usize; n];
    for &Loop { item, label, .. } in &spec.loops {
        let r = item_rects[item];
        let c = r.center();
        let size = loop_size * (seen_loops[item] + 1) as f32;
        seen_loops[item] += 1;
        let (hw, hh) = (r.w / 2.0, r.h / 2.0);
        let points = vec![
            Point::new(c.x + hw * 0.5, c.y),
            Point::new(c.x + hw + size, c.y - hh * 0.6 - size * 0.25),
            Point::new(c.x + hw + size, c.y + hh * 0.6 + size * 0.25),
            Point::new(c.x + hw * 0.5, c.y),
        ];
        let label = label.map(|size_drawn| {
            let (w, h) = tb(size_drawn);
            let y = c.y + label_top[item] + (h + 4.0) / 2.0;
            label_top[item] += h + 4.0;
            Point::new(c.x + hw + loop_size * loop_count[item] as f32 + w / 2.0 + 4.0, y)
        });
        routes.push(Route { points, label });
    }

    // Bounds, so that everything starts at 0.
    let mut bounds: Option<Rect> = None;
    let mut grow = |r: Rect| bounds = Some(bounds.map_or(r, |b| b.union(&r)));
    for v in 0..total {
        if lg.kind[v] != Kind::Dummy {
            grow(Rect::new(xs[v] - lg.w[v] / 2.0, pos[v].y - lg.h[v] / 2.0, lg.w[v] + lg.loop_room[v], lg.h[v]));
        }
    }
    for r in &cluster_rects {
        if r.w > 0.0 || r.h > 0.0 {
            grow(*r);
        }
    }
    for route in &routes {
        for p in &route.points {
            grow(Rect::new(p.x, p.y, 0.0, 0.0));
        }
    }
    let b = bounds.unwrap_or_default();
    let (width, height) = (b.w, b.h);
    let place = |p: Point| -> Point {
        let (x, y) = (p.x - b.x, p.y - b.y);
        match spec.dir {
            Dir::Down => Point::new(x, y),
            Dir::Up => Point::new(x, height - y),
            Dir::Right => Point::new(y, x),
            Dir::Left => Point::new(height - y, x),
        }
    };
    let place_rect = |r: Rect| -> Rect {
        let (a, c) = (place(Point::new(r.x, r.y)), place(Point::new(r.right(), r.bottom())));
        Rect::new(a.x.min(c.x), a.y.min(c.y), (a.x - c.x).abs(), (a.y - c.y).abs())
    };
    for r in item_rects.iter_mut().chain(cluster_rects.iter_mut()) {
        *r = place_rect(*r);
    }
    for route in &mut routes {
        for p in route.points.iter_mut().chain(route.label.iter_mut()) {
            *p = place(*p);
        }
    }
    let (width, height) = if across { (height, width) } else { (width, height) };
    Arranged { width, height, items: item_rects, clusters: cluster_rects, routes }
}

/// Takes out the detours the positions leave in long edges: the bends of a chain move towards the band between its
/// two ends, as far as their neighbours in the layer let them, so that an edge only bulges where something is in its
/// way.
fn straighten(lg: &Layered, layers: &[Vec<usize>], chains: &[Vec<usize>], xs: &mut [f32], sep: &dyn Fn(usize, usize) -> f32) {
    let mut slot = vec![0usize; lg.w.len()];
    for layer in layers {
        for (i, &v) in layer.iter().enumerate() {
            slot[v] = i;
        }
    }
    // Moves a bend towards `target` as far as its neighbours in the layer let it; whether it moved.
    let shift = |xs: &mut [f32], v: usize, target: f32| -> bool {
        if (target - xs[v]).abs() < 0.5 {
            return false;
        }
        let layer = &layers[lg.rank[v]];
        let i = slot[v];
        let lo = if i > 0 { xs[layer[i - 1]] + sep(layer[i - 1], v) } else { f32::NEG_INFINITY };
        let hi = if i + 1 < layer.len() { xs[layer[i + 1]] - sep(v, layer[i + 1]) } else { f32::INFINITY };
        let x = target.max(lo.min(xs[v])).min(hi.max(xs[v]));
        let moved = (x - xs[v]).abs() >= 0.5;
        if moved {
            xs[v] = x;
        }
        moved
    };
    for _ in 0..8 {
        let mut moved = false;
        for chain in chains.iter().filter(|c| c.len() > 2) {
            let (a, b) = (xs[chain[0]], xs[chain[chain.len() - 1]]);
            for &v in &chain[1..chain.len() - 1] {
                moved |= shift(xs, v, xs[v].clamp(a.min(b), a.max(b)));
            }
        }
        if !moved {
            break;
        }
    }
    // Then each bend halfway between the ones before and after it, so that bends a node pushes aside draw their
    // neighbours along and the edge curves round the node instead of zigzagging.
    for _ in 0..16 {
        let mut moved = false;
        for chain in chains.iter().filter(|c| c.len() > 2) {
            for k in 1..chain.len() - 1 {
                moved |= shift(xs, chain[k], (xs[chain[k - 1]] + xs[chain[k + 1]]) / 2.0);
            }
        }
        if !moved {
            break;
        }
    }
}

/// Which edges are turned round so that none makes a cycle: those depth-first search finds going back.
fn break_cycles(n: usize, edges: &[Link]) -> Vec<bool> {
    let mut out_edges: Vec<Vec<usize>> = vec![Vec::new(); n];
    for (i, e) in edges.iter().enumerate() {
        out_edges[e.from].push(i);
    }
    let mut reversed = vec![false; edges.len()];
    // 0: not seen, 1: on the path, 2: done.
    let mut state = vec![0u8; n];
    for start in 0..n {
        if state[start] != 0 {
            continue;
        }
        let mut stack: Vec<(usize, usize)> = vec![(start, 0)];
        state[start] = 1;
        while let Some(&mut (v, ref mut next)) = stack.last_mut() {
            if *next < out_edges[v].len() {
                let e = out_edges[v][*next];
                *next += 1;
                let w = edges[e].to;
                match state[w] {
                    0 => {
                        state[w] = 1;
                        stack.push((w, 0));
                    }
                    1 => reversed[e] = true,
                    _ => {}
                }
            } else {
                state[v] = 2;
                stack.pop();
            }
        }
    }
    reversed
}

/// Ranks for the nodes of a graph without cycles, every edge at least its minimum length long and the weighted
/// lengths as short as they can be (network simplex). Each connected part starts at rank 0.
fn rank(n: usize, edges: &[(usize, usize, i32, i32)]) -> Vec<i32> {
    // Parallel edges as one; a root joined to every node keeps the tree connected and costs nothing.
    let mut merged: HashMap<(usize, usize), (i32, i32)> = HashMap::new();
    let mut order: Vec<(usize, usize)> = Vec::new();
    for &(a, b, minlen, weight) in edges {
        if a == b {
            continue;
        }
        match merged.get_mut(&(a, b)) {
            Some(e) => {
                e.0 = e.0.max(minlen);
                e.1 += weight;
            }
            None => {
                merged.insert((a, b), (minlen, weight));
                order.push((a, b));
            }
        }
    }
    let root = n;
    let mut es: Vec<(usize, usize, i32, i32)> = order.iter().map(|k| (k.0, k.1, merged[k].0, merged[k].1)).collect();
    es.extend((0..n).map(|v| (root, v, 0, 0)));
    let mut simplex = Simplex::new(n + 1, es);
    simplex.solve();
    // Each connected part from 0.
    let mut part: Vec<usize> = (0..n).collect();
    fn find(part: &mut [usize], v: usize) -> usize {
        let mut r = v;
        while part[r] != r {
            r = part[r];
        }
        let mut x = v;
        while part[x] != r {
            let next = part[x];
            part[x] = r;
            x = next;
        }
        r
    }
    for &(a, b) in &order {
        let (ra, rb) = (find(&mut part, a), find(&mut part, b));
        if ra != rb {
            part[ra] = rb;
        }
    }
    let mut lowest: HashMap<usize, i32> = HashMap::new();
    for (v, &r) in simplex.rank.iter().enumerate().take(n) {
        let p = find(&mut part, v);
        lowest.entry(p).and_modify(|l| *l = (*l).min(r)).or_insert(r);
    }
    (0..n).map(|v| simplex.rank[v] - lowest[&find(&mut part, v)]).collect()
}

struct Simplex {
    n: usize,
    edges: Vec<(usize, usize, i32, i32)>,
    adj: Vec<Vec<usize>>,
    rank: Vec<i32>,
    tree: Vec<bool>,
    parent: Vec<Option<(usize, usize)>>,
    low: Vec<usize>,
    lim: Vec<usize>,
    cut: Vec<i32>,
}

impl Simplex {
    fn new(n: usize, edges: Vec<(usize, usize, i32, i32)>) -> Simplex {
        let mut adj = vec![Vec::new(); n];
        for (i, e) in edges.iter().enumerate() {
            adj[e.0].push(i);
            adj[e.1].push(i);
        }
        let count = edges.len();
        Simplex {
            n,
            edges,
            adj,
            rank: vec![0; n],
            tree: vec![false; count],
            parent: vec![None; n],
            low: vec![0; n],
            lim: vec![0; n],
            cut: vec![0; n],
        }
    }

    fn slack(&self, e: usize) -> i32 {
        let (a, b, minlen, _) = self.edges[e];
        self.rank[b] - self.rank[a] - minlen
    }

    fn solve(&mut self) {
        self.longest_path();
        self.feasible_tree();
        self.low_lim();
        self.cut_values();
        let mut guard = 0;
        while let Some(leaving) = (0..self.n).find(|&v| self.parent[v].is_some() && self.cut[v] < 0) {
            guard += 1;
            if guard > 50 * self.n + 100 {
                break;
            }
            let Some((_, e)) = self.parent[leaving] else { break };
            let Some(entering) = self.entering(e) else { break };
            self.tree[e] = false;
            self.tree[entering] = true;
            self.low_lim();
            self.cut_values();
            self.update_ranks();
        }
    }

    /// Every node as high as its edges allow, the sources at 0.
    fn longest_path(&mut self) {
        let mut indegree = vec![0usize; self.n];
        for e in &self.edges {
            indegree[e.1] += 1;
        }
        let mut queue: Vec<usize> = (0..self.n).filter(|&v| indegree[v] == 0).collect();
        let mut i = 0;
        while i < queue.len() {
            let v = queue[i];
            i += 1;
            for k in 0..self.adj[v].len() {
                let e = self.adj[v][k];
                let (a, b, minlen, _) = self.edges[e];
                if a != v {
                    continue;
                }
                self.rank[b] = self.rank[b].max(self.rank[a] + minlen);
                indegree[b] -= 1;
                if indegree[b] == 0 {
                    queue.push(b);
                }
            }
        }
    }

    /// A spanning tree of edges with no slack, ranks shifted until there is one.
    fn feasible_tree(&mut self) {
        let mut in_tree = vec![false; self.n];
        in_tree[0] = true;
        let mut members = vec![0usize];
        loop {
            let mut stack = members.clone();
            while let Some(v) = stack.pop() {
                for k in 0..self.adj[v].len() {
                    let e = self.adj[v][k];
                    let (a, b, _, _) = self.edges[e];
                    let w = if a == v { b } else { a };
                    if !in_tree[w] && self.slack(e) == 0 {
                        in_tree[w] = true;
                        self.tree[e] = true;
                        members.push(w);
                        stack.push(w);
                    }
                }
            }
            if members.len() >= self.n {
                break;
            }
            let best = (0..self.edges.len()).filter(|&e| in_tree[self.edges[e].0] != in_tree[self.edges[e].1]).min_by_key(|&e| self.slack(e));
            let Some(e) = best else { break };
            let delta = if in_tree[self.edges[e].0] { self.slack(e) } else { -self.slack(e) };
            for &v in &members {
                self.rank[v] += delta;
            }
        }
    }

    /// Post-order numbers of the tree from node 0: `lim` a node's own, `low` the lowest in its subtree.
    fn low_lim(&mut self) {
        let mut tree_adj: Vec<Vec<usize>> = vec![Vec::new(); self.n];
        for (e, edge) in self.edges.iter().enumerate() {
            if self.tree[e] {
                tree_adj[edge.0].push(e);
                tree_adj[edge.1].push(e);
            }
        }
        self.parent = vec![None; self.n];
        let mut visited = vec![false; self.n];
        let mut next = 1;
        let mut stack: Vec<(usize, usize, usize)> = vec![(0, 0, next)];
        visited[0] = true;
        while let Some(&mut (v, ref mut k, low)) = stack.last_mut() {
            if *k < tree_adj[v].len() {
                let e = tree_adj[v][*k];
                *k += 1;
                let (a, b, _, _) = self.edges[e];
                let w = if a == v { b } else { a };
                if !visited[w] {
                    visited[w] = true;
                    self.parent[w] = Some((v, e));
                    stack.push((w, 0, next));
                }
            } else {
                self.low[v] = low;
                self.lim[v] = next;
                next += 1;
                stack.pop();
            }
        }
    }

    fn cut_values(&mut self) {
        let mut post: Vec<usize> = (0..self.n).filter(|&v| self.parent[v].is_some()).collect();
        post.sort_by_key(|&v| self.lim[v]);
        for v in post {
            let Some((p, pe)) = self.parent[v] else { continue };
            let child_is_tail = self.edges[pe].0 == v;
            let mut cut = self.edges[pe].3;
            for &e in &self.adj[v] {
                if e == pe {
                    continue;
                }
                let (a, b, _, weight) = self.edges[e];
                let out = a == v;
                let other = if out { b } else { a };
                if other == p {
                    continue;
                }
                let points_to_head = out == child_is_tail;
                cut += if points_to_head { weight } else { -weight };
                if self.tree[e] && self.parent[other].is_some_and(|(q, qe)| q == v && qe == e) {
                    cut += if points_to_head { -self.cut[other] } else { self.cut[other] };
                }
            }
            self.cut[v] = cut;
        }
    }

    /// The non-tree edge with the least slack from the head side of the leaving edge to its tail side.
    fn entering(&self, e: usize) -> Option<usize> {
        let (tail, head, _, _) = self.edges[e];
        let (sub, flip) = if self.lim[tail] > self.lim[head] { (head, true) } else { (tail, false) };
        let below = |v: usize| self.low[sub] <= self.lim[v] && self.lim[v] <= self.lim[sub];
        (0..self.edges.len())
            .filter(|&f| f != e && !self.tree[f])
            .filter(|&f| flip == below(self.edges[f].0) && flip != below(self.edges[f].1))
            .min_by_key(|&f| self.slack(f))
    }

    fn update_ranks(&mut self) {
        let mut order: Vec<usize> = (0..self.n).collect();
        // Parents before children: a parent's lim is greater than its subtree's.
        order.sort_by_key(|&v| std::cmp::Reverse(self.lim[v]));
        for v in order {
            let Some((p, e)) = self.parent[v] else { continue };
            let (a, _, minlen, _) = self.edges[e];
            self.rank[v] = if a == v { self.rank[p] - minlen } else { self.rank[p] + minlen };
        }
    }
}

/// Layers filled depth first from the top, so that what is connected starts out near each other.
fn initial_order(lg: &Layered, max_rank: usize) -> Vec<Vec<usize>> {
    let total = lg.w.len();
    let mut layers = vec![Vec::new(); max_rank + 1];
    let mut visited = vec![false; total];
    let mut starts: Vec<usize> = (0..total).collect();
    starts.sort_by_key(|&v| lg.rank[v]);
    for s in starts {
        if visited[s] {
            continue;
        }
        let mut stack = vec![s];
        while let Some(v) = stack.pop() {
            if visited[v] {
                continue;
            }
            visited[v] = true;
            layers[lg.rank[v]].push(v);
            for &w in lg.down[v].iter().rev() {
                if !visited[w] {
                    stack.push(w);
                }
            }
        }
    }
    layers
}

/// Each cluster's mean position over all its layers, which keeps clusters side by side in the same order on every
/// layer they share.
fn cluster_positions(lg: &Layered, layers: &[Vec<usize>], m: usize, cparent: &[Option<usize>]) -> Vec<f32> {
    let mut sum = vec![0.0f32; m];
    let mut count = vec![0usize; m];
    for layer in layers {
        for (i, &v) in layer.iter().enumerate() {
            let mut k = lg.group[v];
            while let Some(c) = k {
                sum[c] += i as f32;
                count[c] += 1;
                k = cparent[c];
            }
        }
    }
    (0..m).map(|c| if count[c] > 0 { sum[c] / count[c] as f32 } else { 0.0 }).collect()
}

/// A layer sorted by `keys`, with every cluster's members together and sibling clusters in the order of their
/// overall positions; with `borders`, each cluster's block between its two border nodes.
#[allow(clippy::too_many_arguments)]
fn sort_layer(
    layer: &[usize],
    keys: &HashMap<usize, f32>,
    r: usize,
    group: &[Option<usize>],
    cparent: &[Option<usize>],
    span: &[(usize, usize)],
    gpos: &[f32],
    borders: Option<&HashMap<usize, (usize, usize)>>,
) -> Vec<usize> {
    let m = cparent.len();
    if m == 0 {
        let mut out = layer.to_vec();
        out.sort_by(|a, b| keys[a].total_cmp(&keys[b]));
        return out;
    }
    #[derive(Clone, Copy)]
    enum Child {
        V(usize),
        C(usize),
    }
    let mut kids: Vec<Vec<Child>> = vec![Vec::new(); m + 1];
    for c in 0..m {
        if span[c].0 <= r && r <= span[c].1 {
            kids[cparent[c].unwrap_or(m)].push(Child::C(c));
        }
    }
    let mut sum = vec![0.0f32; m];
    let mut count = vec![0usize; m];
    for &v in layer {
        kids[group[v].unwrap_or(m)].push(Child::V(v));
        let mut k = group[v];
        while let Some(c) = k {
            sum[c] += keys[&v];
            count[c] += 1;
            k = cparent[c];
        }
    }
    let key = |child: &Child| match *child {
        Child::V(v) => keys[&v],
        Child::C(c) if count[c] > 0 => sum[c] / count[c] as f32,
        Child::C(c) => gpos[c],
    };
    for list in &mut kids {
        list.sort_by(|a, b| key(a).total_cmp(&key(b)));
        let slots: Vec<usize> = (0..list.len()).filter(|&i| matches!(list[i], Child::C(_))).collect();
        let mut clusters: Vec<usize> = slots.iter().filter_map(|&i| if let Child::C(c) = list[i] { Some(c) } else { None }).collect();
        clusters.sort_by(|a, b| gpos[*a].total_cmp(&gpos[*b]).then(a.cmp(b)));
        for (slot, c) in slots.into_iter().zip(clusters) {
            list[slot] = Child::C(c);
        }
    }
    let mut out = Vec::with_capacity(layer.len());
    let mut stack: Vec<(usize, usize)> = vec![(m, 0)];
    while let Some((list, i)) = stack.pop() {
        if i >= kids[list].len() {
            if list < m {
                if let Some((_, right)) = borders.and_then(|b| b.get(&list)) {
                    out.push(*right);
                }
            }
            continue;
        }
        stack.push((list, i + 1));
        match kids[list][i] {
            Child::V(v) => out.push(v),
            Child::C(c) => {
                if let Some((left, _)) = borders.and_then(|b| b.get(&c)) {
                    out.push(*left);
                }
                stack.push((c, 0));
            }
        }
    }
    out
}

/// Crossings reduced: barycentre sweeps down and up, each followed by swapping neighbours that cross less the
/// other way round; the best order seen is kept.
fn order(lg: &Layered, layers: &mut [Vec<usize>], cparent: &[Option<usize>], span: &[(usize, usize)], gpos: &mut Vec<f32>) {
    let total = lg.w.len();
    let mut pos = vec![0usize; total];
    let index = |layers: &[Vec<usize>], pos: &mut Vec<usize>| {
        for layer in layers {
            for (i, &v) in layer.iter().enumerate() {
                pos[v] = i;
            }
        }
    };
    index(layers, &mut pos);
    let mut best = layers.to_vec();
    let mut best_count = crossings(lg, layers, &pos);
    let mut since_best = 0;
    for sweep in 0..24 {
        if best_count == 0 || since_best >= 4 {
            break;
        }
        let downward = sweep % 2 == 0;
        let rows: Vec<usize> = if downward { (1..layers.len()).collect() } else { (0..layers.len().saturating_sub(1)).rev().collect() };
        for r in rows {
            let mut keys: HashMap<usize, f32> = HashMap::new();
            for (i, &v) in layers[r].iter().enumerate() {
                let neighbours = if downward { &lg.up[v] } else { &lg.down[v] };
                let key = if neighbours.is_empty() {
                    i as f32
                } else {
                    neighbours.iter().map(|u| pos[*u] as f32).sum::<f32>() / neighbours.len() as f32
                };
                keys.insert(v, key);
            }
            layers[r] = sort_layer(&layers[r], &keys, r, &lg.group, cparent, span, gpos, None);
            for (i, &v) in layers[r].iter().enumerate() {
                pos[v] = i;
            }
        }
        transpose(lg, layers, &mut pos);
        *gpos = cluster_positions(lg, layers, cparent.len(), cparent);
        let count = crossings(lg, layers, &pos);
        if count < best_count {
            best_count = count;
            best = layers.to_vec();
            since_best = 0;
        } else {
            since_best += 1;
        }
    }
    layers.clone_from_slice(&best);
    *gpos = cluster_positions(lg, layers, cparent.len(), cparent);
}

/// Swaps neighbours of the same cluster where that crosses fewer edges, until no swap helps.
fn transpose(lg: &Layered, layers: &mut [Vec<usize>], pos: &mut [usize]) {
    let pair_crossings = |pos: &[usize], u: usize, v: usize| -> usize {
        let mut count = 0;
        for adjacent in [&lg.up, &lg.down] {
            for &a in &adjacent[u] {
                for &b in &adjacent[v] {
                    if pos[a] > pos[b] {
                        count += 1;
                    }
                }
            }
        }
        count
    };
    for _ in 0..8 {
        let mut improved = false;
        for layer in layers.iter_mut() {
            for i in 0..layer.len().saturating_sub(1) {
                let (u, v) = (layer[i], layer[i + 1]);
                if lg.group[u] != lg.group[v] {
                    continue;
                }
                if pair_crossings(pos, v, u) < pair_crossings(pos, u, v) {
                    layer.swap(i, i + 1);
                    pos[u] = i + 1;
                    pos[v] = i;
                    improved = true;
                }
            }
        }
        if !improved {
            break;
        }
    }
}

/// How many pairs of edges cross between each two neighbouring layers (counted with an accumulator tree).
fn crossings(lg: &Layered, layers: &[Vec<usize>], pos: &[usize]) -> usize {
    let mut total = 0;
    for r in 0..layers.len().saturating_sub(1) {
        let south = layers[r + 1].len();
        if south == 0 {
            continue;
        }
        let mut ends: Vec<(usize, usize)> = Vec::new();
        for &u in &layers[r] {
            for &v in &lg.down[u] {
                ends.push((pos[u], pos[v]));
            }
        }
        ends.sort_unstable();
        let mut first = 1;
        while first < south {
            first <<= 1;
        }
        let mut tree = vec![0usize; 2 * first - 1];
        let first = first - 1;
        for (_, s) in ends {
            let mut index = s + first;
            tree[index] += 1;
            let mut weight = 0;
            while index > 0 {
                if index % 2 == 1 {
                    weight += tree[index + 1];
                }
                index = (index - 1) / 2;
                tree[index] += 1;
            }
            total += weight;
        }
    }
    total
}

/// Horizontal coordinates (Brandes–Köpf): four alignments of nodes with their median neighbours, each compacted,
/// balanced by the median of the four where that keeps every separation, by their mean where it does not.
fn position_x(lg: &Layered, layers: &[Vec<usize>], sep: &dyn Fn(usize, usize) -> f32) -> Vec<f32> {
    let total = lg.w.len();
    let mut pos = vec![0usize; total];
    for layer in layers {
        for (i, &v) in layer.iter().enumerate() {
            pos[v] = i;
        }
    }
    let inner = |v: usize| lg.kind[v] != Kind::Item;
    let key = |a: usize, b: usize| if a < b { (a, b) } else { (b, a) };
    let mut conflicts: HashSet<(usize, usize)> = HashSet::new();
    for r in 0..layers.len().saturating_sub(1) {
        let (prev, layer) = (&layers[r], &layers[r + 1]);
        // Segments that cross an inner segment (between two dummies) give way to it.
        let mut k0 = 0;
        let mut scan = 0;
        for (i, &v) in layer.iter().enumerate() {
            let w = if inner(v) { lg.up[v].iter().copied().find(|&u| inner(u)) } else { None };
            if w.is_some() || i + 1 == layer.len() {
                let k1 = w.map_or(prev.len(), |w| pos[w]);
                for &s in &layer[scan..=i] {
                    for &u in &lg.up[s] {
                        if (pos[u] < k0 || k1 < pos[u]) && !(inner(u) && inner(s)) {
                            conflicts.insert(key(u, s));
                        }
                    }
                }
                scan = i + 1;
                k0 = k1;
            }
        }
        // Nothing crosses the side of a cluster without giving way to it.
        for &b in layer {
            if !matches!(lg.kind[b], Kind::Border { .. }) {
                continue;
            }
            let Some(&a) = lg.up[b].first() else { continue };
            for &x in layer {
                if x == b {
                    continue;
                }
                for &u in &lg.up[x] {
                    if (pos[u] < pos[a] && pos[x] > pos[b]) || (pos[u] > pos[a] && pos[x] < pos[b]) {
                        conflicts.insert(key(u, x));
                    }
                }
            }
        }
    }

    let mut results: Vec<Vec<f32>> = Vec::new();
    for (downward, rightward) in [(false, false), (false, true), (true, false), (true, true)] {
        let mut order: Vec<Vec<usize>> = if downward { layers.iter().rev().cloned().collect() } else { layers.to_vec() };
        if rightward {
            for layer in &mut order {
                layer.reverse();
            }
        }
        let mut vpos = vec![0usize; total];
        for layer in &order {
            for (i, &v) in layer.iter().enumerate() {
                vpos[v] = i;
            }
        }
        let mut root: Vec<usize> = (0..total).collect();
        let mut align: Vec<usize> = (0..total).collect();
        for layer in &order {
            let mut previous: i64 = -1;
            for &v in layer {
                let mut ws: Vec<usize> = if downward { lg.down[v].clone() } else { lg.up[v].clone() };
                if ws.is_empty() {
                    continue;
                }
                ws.sort_by_key(|w| vpos[*w]);
                let mid = (ws.len() - 1) as f32 / 2.0;
                for &w in &ws[mid.floor() as usize..=mid.ceil() as usize] {
                    if align[v] == v && previous < vpos[w] as i64 && !conflicts.contains(&key(v, w)) {
                        align[w] = v;
                        root[v] = root[w];
                        align[v] = root[v];
                        previous = vpos[w] as i64;
                    }
                }
            }
        }
        // Blocks placed as far left as separations allow, then pulled right into room left unused.
        let mut succ: HashMap<usize, Vec<(usize, f32)>> = HashMap::new();
        let mut pred: HashMap<usize, Vec<(usize, f32)>> = HashMap::new();
        let mut separation: HashMap<(usize, usize), f32> = HashMap::new();
        for layer in &order {
            for pair in layer.windows(2) {
                let (u, v) = (pair[0], pair[1]);
                let s = if rightward { sep(v, u) } else { sep(u, v) };
                let entry = separation.entry((root[u], root[v])).or_insert(f32::MIN);
                *entry = entry.max(s);
            }
        }
        let mut indegree: HashMap<usize, usize> = HashMap::new();
        let mut keys: Vec<(usize, usize)> = separation.keys().copied().collect();
        keys.sort_unstable();
        for (a, b) in keys {
            let s = separation[&(a, b)];
            succ.entry(a).or_default().push((b, s));
            pred.entry(b).or_default().push((a, s));
            *indegree.entry(b).or_default() += 1;
        }
        let roots: Vec<usize> = (0..total).filter(|&v| root[v] == v).collect();
        let mut queue: Vec<usize> = roots.iter().copied().filter(|r| indegree.get(r).copied().unwrap_or(0) == 0).collect();
        let mut topo = Vec::with_capacity(roots.len());
        let mut i = 0;
        while i < queue.len() {
            let b = queue[i];
            i += 1;
            topo.push(b);
            for &(c, _) in succ.get(&b).map(|v| v.as_slice()).unwrap_or(&[]) {
                let d = indegree.get_mut(&c).expect("in-degree");
                *d -= 1;
                if *d == 0 {
                    queue.push(c);
                }
            }
        }
        let mut xs = vec![0.0f32; total];
        for &b in &topo {
            xs[b] = pred.get(&b).map_or(0.0, |ps| ps.iter().map(|&(a, s)| xs[a] + s).fold(0.0, f32::max));
        }
        for &b in topo.iter().rev() {
            let keep = matches!(lg.kind[b], Kind::Border { left, .. } if left == rightward);
            if let Some(ss) = succ.get(&b) {
                let least = ss.iter().map(|&(c, s)| xs[c] - s).fold(f32::INFINITY, f32::min);
                if least.is_finite() && !keep {
                    xs[b] = xs[b].max(least);
                }
            }
        }
        let mut x: Vec<f32> = (0..total).map(|v| xs[root[v]]).collect();
        if rightward {
            for value in &mut x {
                *value = -*value;
            }
        }
        results.push(x);
    }

    // Aligned to the narrowest of the four, then balanced.
    let width = |x: &[f32]| {
        let lo = (0..total).map(|v| x[v] - lg.w[v] / 2.0).fold(f32::INFINITY, f32::min);
        let hi = (0..total).map(|v| x[v] + lg.w[v] / 2.0).fold(f32::NEG_INFINITY, f32::max);
        hi - lo
    };
    let narrowest = (0..4).min_by(|&a, &b| width(&results[a]).total_cmp(&width(&results[b]))).unwrap_or(0);
    let lo = |x: &[f32]| x.iter().copied().fold(f32::INFINITY, f32::min);
    let hi = |x: &[f32]| x.iter().copied().fold(f32::NEG_INFINITY, f32::max);
    let (target_lo, target_hi) = (lo(&results[narrowest]), hi(&results[narrowest]));
    for (k, x) in results.iter_mut().enumerate() {
        let delta = if k % 2 == 0 { target_lo - lo(x) } else { target_hi - hi(x) };
        for value in x.iter_mut() {
            *value += delta;
        }
    }
    let balanced: Vec<f32> = (0..total)
        .map(|v| {
            let mut four = [results[0][v], results[1][v], results[2][v], results[3][v]];
            four.sort_by(f32::total_cmp);
            (four[1] + four[2]) / 2.0
        })
        .collect();
    let feasible = layers.iter().all(|layer| layer.windows(2).all(|p| balanced[p[1]] - balanced[p[0]] >= sep(p[0], p[1]) - 0.01));
    if feasible {
        return balanced;
    }
    (0..total).map(|v| (results[0][v] + results[1][v] + results[2][v] + results[3][v]) / 4.0).collect()
}
