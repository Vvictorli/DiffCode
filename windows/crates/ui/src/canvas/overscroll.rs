//! Turning the wheel on past either end of the diff for a moment moves to the next or previous file (PR #50).
//!
//! The Mac's version also follows a trackpad's rubber band; Windows and Linux hand over wheel turns only, so this is
//! its wheel half. How far or how fast the wheel turns does not matter, only for how long it keeps turning at the end.
//! Stop early and the bar waits a moment, then goes back the way it came, fading; turning on at that end again takes
//! it up from where it got back to. Pure logic, fed with the wheel's turns and the time, in seconds.

/// How long the wheel turns on at an end before moving to the file beyond it.
pub const DURATION: f64 = 0.6;
/// How long the bar takes to come out far enough to read the file's name.
pub const REVEAL: f64 = 0.12;
/// A wheel quiet this long is no longer turning: the time stops counting.
pub const WHEEL_STALL: f64 = 0.15;
/// How long the bar stays as it is once the wheel stops, before it goes back.
pub const PAUSE: f64 = 0.1;
/// A wheel quiet this long has let go of the end.
pub const WHEEL_GAP: f64 = WHEEL_STALL + PAUSE;

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
pub enum Edge {
    Top,
    Bottom,
}

impl Edge {
    /// The file step this end leads to.
    pub fn delta(self) -> i32 {
        match self {
            Edge::Top => -1,
            Edge::Bottom => 1,
        }
    }
}

#[derive(Clone, Debug, PartialEq)]
pub struct Hint {
    pub edge: Edge,
    /// 0 to 1: how much of the bar is out.
    pub shown: f32,
    /// 0 to 1: how far towards moving.
    pub progress: f32,
    /// 1 while the wheel turns at the end; falls to 0 as a bar that was let go goes back.
    pub opacity: f32,
    /// The file beyond the end.
    pub neighbour: String,
}

#[derive(Clone, Debug, PartialEq)]
pub struct Outcome {
    /// Whether the turn goes on to scroll the view.
    pub forward: bool,
    pub hint: Option<Hint>,
    /// The end held long enough: move to the file beyond it.
    pub trigger: Option<Edge>,
}

impl Outcome {
    fn new(hint: Option<Hint>) -> Self {
        Outcome { forward: true, hint, trigger: None }
    }
}

#[derive(Clone, Debug)]
struct Hold {
    edge: Edge,
    /// The file beyond the end (asked once per hold); with none the end is held for nothing, and shows nothing.
    neighbour: Option<String>,
    /// How long the end has been held, counted up to `counted_to`.
    elapsed: f64,
    counted_to: f64,
    /// When the wheel last turned.
    last_turn: f64,
}

impl Hold {
    /// The wheel only holds the end while it turns.
    fn count(&mut self, time: f64) {
        let until = time.min(self.last_turn + WHEEL_STALL);
        self.elapsed += (until - self.counted_to).max(0.0);
        self.counted_to = self.counted_to.max(until);
    }
}

/// A bar that was let go: it waits, then goes back in as long as it took to come.
#[derive(Clone, Debug)]
struct Retreat {
    edge: Edge,
    neighbour: String,
    /// How long the end had been held.
    elapsed: f64,
    since: f64,
}

impl Retreat {
    /// What is left of `elapsed` at `time`.
    fn remaining(&self, time: f64) -> f64 {
        self.elapsed - (time - self.since - PAUSE).max(0.0)
    }
}

#[derive(Clone, Debug, Default)]
pub struct OverscrollStep {
    hold: Option<Hold>,
    retreat: Option<Retreat>,
    last_wheel: Option<f64>,
    /// Moved already: further turning is swallowed until the wheel rests.
    consumed: bool,
}

impl OverscrollStep {
    /// A turn of the wheel by `dy` (positive scrolls towards the bottom), with the view at the top and at the bottom
    /// before it as `at_top` and `at_bottom`. `neighbour` names the file beyond an end, None when there is none.
    pub fn wheel(&mut self, dx: f32, dy: f32, at_top: bool, at_bottom: bool, time: f64, neighbour: impl FnOnce(Edge) -> Option<String>) -> Outcome {
        if self.last_wheel.is_some_and(|last| time - last >= WHEEL_GAP) {
            self.consumed = false;
            self.let_go(time);
        }
        self.last_wheel = Some(time);
        if self.consumed {
            return Outcome { forward: false, hint: None, trigger: None };
        }
        let vertical = dy != 0.0 && dy.abs() >= dx.abs();
        // Content shorter than the view is at both ends at once: the direction decides which is pushed.
        let edge = if dy > 0.0 { Edge::Bottom } else { Edge::Top };
        let at_edge = match edge {
            Edge::Top => at_top,
            Edge::Bottom => at_bottom,
        };
        if !vertical || !at_edge {
            self.let_go(time);
            return Outcome::new(self.retreat_hint(time));
        }
        match &mut self.hold {
            Some(held) if held.edge == edge => {
                // What passed since the last turn counts by that turn, before this one takes its place.
                held.count(time);
                held.last_turn = time;
                held.counted_to = time;
            }
            _ => {
                self.let_go(time);
                self.take(edge, time, neighbour);
            }
        }
        self.resolve(time)
    }

    /// Time passing with no turn: a wheel that stopped sends nothing.
    pub fn tick(&mut self, time: f64) -> Outcome {
        let Some(held) = &self.hold else { return Outcome::new(self.retreat_hint(time)) };
        if time - held.last_turn >= WHEEL_GAP {
            self.let_go(time);
            return Outcome::new(self.retreat_hint(time));
        }
        self.resolve(time)
    }

    /// Whether the time moves anything on: a held end, or a bar going back.
    pub fn is_active(&self) -> bool {
        self.hold.is_some() || self.retreat.is_some()
    }

    /// Another document came in: the end held at the old one counts no more. What was moved already stays swallowed,
    /// so the wheel that moved does not carry on into the new one.
    pub fn reset_hold(&mut self) {
        self.hold = None;
        self.retreat = None;
    }

    /// Starts holding `edge`, from where a bar going back at that end has got to.
    fn take(&mut self, edge: Edge, time: f64, neighbour: impl FnOnce(Edge) -> Option<String>) {
        let going_back = self.retreat.take().filter(|r| r.edge == edge);
        let elapsed = going_back.as_ref().map_or(0.0, |r| r.remaining(time).max(0.0));
        let beyond = match going_back {
            Some(r) => Some(r.neighbour),
            None => neighbour(edge),
        };
        self.hold = Some(Hold { edge, neighbour: beyond, elapsed, counted_to: time, last_turn: time });
    }

    /// The end is held no more: its bar starts to go back.
    fn let_go(&mut self, time: f64) {
        let Some(mut held) = self.hold.take() else { return };
        held.count(time);
        let Some(beyond) = held.neighbour.filter(|_| held.elapsed > 0.0) else { return };
        // Let go when it last counted, however late that is noticed.
        self.retreat = Some(Retreat { edge: held.edge, neighbour: beyond, elapsed: held.elapsed, since: time.min(held.counted_to) });
    }

    fn retreat_hint(&mut self, time: f64) -> Option<Hint> {
        let going = self.retreat.as_ref()?;
        let remaining = going.remaining(time);
        if remaining <= 0.0 {
            self.retreat = None;
            return None;
        }
        Some(hint(going.edge, remaining, (remaining / going.elapsed) as f32, going.neighbour.clone()))
    }

    fn resolve(&mut self, time: f64) -> Outcome {
        let Some(held) = &mut self.hold else { return Outcome::new(None) };
        held.count(time);
        // The last file's end only stops.
        let Some(beyond) = held.neighbour.clone() else { return Outcome::new(None) };
        if held.elapsed >= DURATION {
            let edge = held.edge;
            self.hold = None;
            self.consumed = true;
            return Outcome { forward: true, hint: None, trigger: Some(edge) };
        }
        Outcome::new(Some(hint(held.edge, held.elapsed, 1.0, beyond)))
    }
}

fn hint(edge: Edge, elapsed: f64, opacity: f32, neighbour: String) -> Hint {
    Hint { edge, shown: (elapsed / REVEAL).min(1.0) as f32, progress: (elapsed / DURATION).min(1.0) as f32, opacity, neighbour }
}

#[cfg(test)]
mod tests {
    use super::*;

    fn next(edge: Edge) -> Option<String> {
        Some(if edge == Edge::Bottom { "b.rs".into() } else { "a.rs".into() })
    }

    /// Turns the wheel down at the bottom every 50 ms from `from` to `to`, and gives what the last turn did.
    fn turn(step: &mut OverscrollStep, from: f64, to: f64) -> Outcome {
        let mut time = from;
        let mut last = step.wheel(0.0, 40.0, false, true, time, next);
        while time + 0.05 <= to + 1e-9 {
            time += 0.05;
            last = step.wheel(0.0, 40.0, false, true, time, next);
            if last.trigger.is_some() {
                break;
            }
        }
        last
    }

    #[test]
    fn turning_on_at_the_bottom_moves_to_the_next_file_once() {
        let mut step = OverscrollStep::default();
        let first = step.wheel(0.0, 40.0, false, true, 0.0, next);
        assert!(first.forward && first.trigger.is_none());
        assert_eq!(first.hint.as_ref().map(|h| (h.edge, h.neighbour.as_str())), Some((Edge::Bottom, "b.rs")));
        let early = turn(&mut step, 0.05, 0.3);
        assert!(early.trigger.is_none());
        assert!(early.hint.unwrap().progress > 0.4);
        let moved = turn(&mut step, 0.35, 1.0);
        assert_eq!(moved.trigger, Some(Edge::Bottom));
        // The same wheel goes on turning: swallowed, so the next file does not scroll away at once.
        assert!(!step.wheel(0.0, 40.0, true, false, 0.7, next).forward);
        // At rest, the wheel scrolls again.
        assert!(step.wheel(0.0, 40.0, true, false, 1.2, next).forward);
    }

    #[test]
    fn scrolling_into_the_end_counts_only_once_there() {
        let mut step = OverscrollStep::default();
        let away = step.wheel(0.0, 40.0, false, false, 0.0, next);
        assert!(away.forward && away.hint.is_none() && away.trigger.is_none());
        // Up at the top leads to the previous file.
        let up = step.wheel(0.0, -40.0, true, false, 0.05, next);
        assert_eq!(up.hint.unwrap().neighbour, "a.rs");
    }

    #[test]
    fn a_wheel_that_stops_lets_the_bar_go_back_and_takes_it_up_again() {
        let mut step = OverscrollStep::default();
        turn(&mut step, 0.0, 0.3);
        // Quiet: the time stops counting, then the bar waits and goes back.
        let waiting = step.tick(0.4);
        assert!(waiting.hint.is_some());
        let going = step.tick(0.6).hint.expect("going back");
        assert!(going.opacity < 1.0);
        // Turning again picks up from what was left, so it takes less than the full time.
        let again = turn(&mut step, 0.62, 1.2);
        assert_eq!(again.trigger, Some(Edge::Bottom));
        // Long after, nothing is left to show.
        let mut quiet = OverscrollStep::default();
        turn(&mut quiet, 0.0, 0.2);
        assert!(quiet.tick(2.0).hint.is_none());
        assert!(!quiet.is_active());
    }

    #[test]
    fn the_last_file_and_sideways_turns_move_nothing() {
        let mut step = OverscrollStep::default();
        for i in 0..30 {
            let out = step.wheel(0.0, 40.0, false, true, i as f64 * 0.05, |_| None);
            assert!(out.forward && out.hint.is_none() && out.trigger.is_none());
        }
        let mut sideways = OverscrollStep::default();
        for i in 0..30 {
            let out = sideways.wheel(40.0, 5.0, false, true, i as f64 * 0.05, next);
            assert!(out.hint.is_none() && out.trigger.is_none());
        }
    }

    #[test]
    fn a_new_document_starts_counting_again() {
        let mut step = OverscrollStep::default();
        turn(&mut step, 0.0, 0.4);
        step.reset_hold();
        assert!(!step.is_active());
        let fresh = step.wheel(0.0, 40.0, false, true, 0.45, next).hint.unwrap();
        assert!(fresh.progress < 0.1);
    }
}
