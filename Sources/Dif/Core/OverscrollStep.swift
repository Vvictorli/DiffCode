import CoreGraphics
import Foundation

/// Holding the diff past either end for a moment moves to the next or previous file.
///
/// Pure logic, fed with scroll events reduced to what it needs and with the time. A trackpad holds an end by keeping
/// its rubber band stretched with the fingers down; a mouse wheel (no phases, no rubber band) by turning on at the end.
/// How far or how fast either goes does not matter, only for how long. Let go early, the bar waits a moment and then
/// goes back the way it came, fading; holding the end again takes it up from where it got back to.
struct OverscrollStep {
    /// How long an end is held before moving to the file beyond it.
    static let duration: TimeInterval = 0.6
    /// How long the bar takes to come out far enough to read the file's name.
    static let reveal: TimeInterval = 0.12
    /// A wheel quiet this long is no longer turning: the time stops counting.
    static let wheelStall: TimeInterval = 0.15
    /// How long the bar stays as it is once the end is let go, before it goes back.
    static let pause: TimeInterval = 0.1
    /// A wheel quiet this long has let go of the end.
    static let wheelGap: TimeInterval = wheelStall + pause
    /// Rubber-band stretch, in points, from which a trackpad holds an end.
    static let minStretch: CGFloat = 6

    enum Edge: Equatable {
        case top, bottom
        /// The file step this end leads to.
        var delta: Int { self == .top ? -1 : 1 }
    }

    enum Phase: Equatable {
        /// A wheel's event: no gesture around it.
        case none
        case mayBegin, began, changed, stationary, ended, cancelled
    }

    struct Event {
        var phase: Phase
        /// Part of the momentum after the fingers let go.
        var isMomentum = false
        var deltaX: CGFloat = 0
        /// Positive scrolls towards the top of the document.
        var deltaY: CGFloat
        var time: TimeInterval

        /// A mouse wheel's notch: no gesture around it, and not the momentum after one.
        var isWheel: Bool { phase == .none && !isMomentum }
    }

    /// Where the view is scrolled: past 0 or past `maxOffset` is rubber-band stretch.
    struct Geometry {
        var offset: CGFloat
        var maxOffset: CGFloat

        func stretch(at edge: Edge) -> CGFloat {
            edge == .top ? max(0, -offset) : max(0, offset - maxOffset)
        }

        /// The end stretched far enough to hold.
        var heldEdge: Edge? {
            if stretch(at: .top) >= OverscrollStep.minStretch { return .top }
            if stretch(at: .bottom) >= OverscrollStep.minStretch { return .bottom }
            return nil
        }

        /// Within half a point of the end, as scrolling leaves it.
        func isAt(_ edge: Edge) -> Bool {
            edge == .top ? offset <= 0.5 : offset >= maxOffset - 0.5
        }
    }

    struct Hint: Equatable {
        var edge: Edge
        /// 0 to 1: how much of the bar is out.
        var shown: CGFloat
        /// 0 to 1: how far towards moving.
        var progress: CGFloat
        /// 1 while the end is held; falls to 0 as a bar that was let go goes back.
        var opacity: CGFloat = 1
        /// The file beyond the end.
        var neighbour: String
    }

    struct Outcome {
        /// Whether the event goes on to the scroll view.
        var forward = true
        var hint: Hint?
        /// The end held long enough: move to the file beyond it.
        var trigger: Edge?
    }

    private struct Hold {
        var edge: Edge
        /// The file beyond the end (asked once per hold); with none the end is held for nothing, and shows nothing.
        var neighbour: String?
        var isWheel: Bool
        /// How long the end has been held, counted up to `countedTo`.
        var elapsed: TimeInterval
        var countedTo: TimeInterval
        /// When the wheel last turned.
        var lastTurn: TimeInterval

        /// A wheel only holds the end while it turns; fingers hold it until they leave.
        mutating func count(to time: TimeInterval) {
            let until = isWheel ? min(time, lastTurn + OverscrollStep.wheelStall) : time
            elapsed += max(0, until - countedTo)
            countedTo = max(countedTo, until)
        }
    }

    /// A bar that was let go: it waits, then goes back in as long as it took to come.
    private struct Retreat {
        var edge: Edge
        var neighbour: String
        /// How long the end had been held.
        var elapsed: TimeInterval
        var since: TimeInterval

        /// What is left of `elapsed` at `time`.
        func remaining(at time: TimeInterval) -> TimeInterval {
            elapsed - max(0, time - since - OverscrollStep.pause)
        }
    }

    private var hold: Hold?
    private var retreat: Retreat?
    /// Moved already: the rest of this gesture, its momentum included, is swallowed until the next one begins.
    private var consumed = false
    private var lastWheelTime: TimeInterval?
    /// Moved by the wheel: further turning is swallowed until the wheel rests.
    private var wheelConsumed = false

    /// `before` is the geometry as the event arrives; `scroll` applies it and returns the geometry after.
    /// `neighbour` names the file beyond an end, nil when there is none.
    mutating func handle(_ event: Event, before: Geometry, scroll: () -> Geometry,
                         neighbour: (Edge) -> String?) -> Outcome {
        if event.isWheel { return handleWheel(event, before: before, scroll: scroll, neighbour: neighbour) }
        lastWheelTime = nil
        wheelConsumed = false
        if hold?.isWheel == true { letGo(at: event.time) }
        if event.phase == .began || event.phase == .mayBegin {
            consumed = false
            letGo(at: event.time)
        }
        let closesGesture = event.phase == .ended || event.phase == .cancelled
        if consumed {
            // The scroll view still hears the gesture end (it carries no movement) so it closes its live scroll.
            if closesGesture { _ = scroll() }
            return Outcome(forward: closesGesture)
        }
        let after = scroll()
        let fingersLeft = event.isMomentum || closesGesture
        if fingersLeft {
            // Let go, or momentum running into an end: it bounces, and never moves to another file.
            letGo(at: event.time)
            return Outcome(hint: retreatHint(at: event.time))
        }
        if let held = hold, after.stretch(at: held.edge) > 0 { return resolve(at: event.time) }
        letGo(at: event.time)
        guard let edge = after.heldEdge else { return Outcome(hint: retreatHint(at: event.time)) }
        take(edge, isWheel: false, at: event.time, neighbour: neighbour)
        return resolve(at: event.time)
    }

    /// Time passing with no event: fingers resting on a stretched end send none, and a wheel that stopped sends none.
    mutating func tick(at time: TimeInterval, geometry: Geometry) -> Outcome {
        guard let held = hold else { return Outcome(hint: retreatHint(at: time)) }
        let wheelRested = held.isWheel && time - held.lastTurn >= Self.wheelGap
        let sprungBack = !held.isWheel && geometry.stretch(at: held.edge) <= 0
        if wheelRested || sprungBack {
            letGo(at: time)
            return Outcome(hint: retreatHint(at: time))
        }
        return resolve(at: time)
    }

    /// Another document came in: the end held at the old one counts no more.
    /// What was moved already stays swallowed, so the gesture or wheel that moved does not carry on into the new one.
    mutating func resetHold() {
        hold = nil
        retreat = nil
    }

    /// Starts holding `edge`, from where a bar going back at that end has got to.
    private mutating func take(_ edge: Edge, isWheel: Bool, at time: TimeInterval, neighbour: (Edge) -> String?) {
        let goingBack = retreat.flatMap { $0.edge == edge ? $0 : nil }
        let elapsed = max(0, goingBack?.remaining(at: time) ?? 0)
        let beyond = goingBack?.neighbour ?? neighbour(edge)
        hold = Hold(edge: edge, neighbour: beyond, isWheel: isWheel, elapsed: elapsed, countedTo: time, lastTurn: time)
        retreat = nil
    }

    /// The end is held no more: its bar starts to go back.
    private mutating func letGo(at time: TimeInterval) {
        guard var held = hold else { return }
        held.count(to: time)
        hold = nil
        guard held.elapsed > 0, let beyond = held.neighbour else { return }
        // A wheel let go when it last counted, however late that is noticed.
        let since = held.isWheel ? min(time, held.countedTo) : time
        retreat = Retreat(edge: held.edge, neighbour: beyond, elapsed: held.elapsed, since: since)
    }

    private mutating func retreatHint(at time: TimeInterval) -> Hint? {
        guard let going = retreat else { return nil }
        let remaining = going.remaining(at: time)
        guard remaining > 0 else {
            retreat = nil
            return nil
        }
        return hint(going.edge, elapsed: remaining, opacity: remaining / going.elapsed, neighbour: going.neighbour)
    }

    private func hint(_ edge: Edge, elapsed: TimeInterval, opacity: CGFloat = 1, neighbour: String) -> Hint {
        Hint(edge: edge, shown: min(1, elapsed / Self.reveal), progress: min(1, elapsed / Self.duration),
             opacity: opacity, neighbour: neighbour)
    }

    private mutating func resolve(at time: TimeInterval) -> Outcome {
        guard var held = hold else { return Outcome() }
        held.count(to: time)
        hold = held
        // The last file's end only rubber-bands.
        guard let beyond = held.neighbour else { return Outcome() }
        let heldLongEnough = held.elapsed >= Self.duration
        if heldLongEnough {
            hold = nil
            if held.isWheel { wheelConsumed = true } else { consumed = true }
            return Outcome(trigger: held.edge)
        }
        return Outcome(hint: hint(held.edge, elapsed: held.elapsed, neighbour: beyond))
    }

    private mutating func handleWheel(_ event: Event, before: Geometry, scroll: () -> Geometry,
                                      neighbour: (Edge) -> String?) -> Outcome {
        consumed = false
        if hold?.isWheel == false { letGo(at: event.time) }
        if let last = lastWheelTime, event.time - last >= Self.wheelGap {
            wheelConsumed = false
            letGo(at: event.time)
        }
        lastWheelTime = event.time
        if wheelConsumed { return Outcome(forward: false) }
        _ = scroll()
        let isVertical = event.deltaY != 0 && abs(event.deltaY) >= abs(event.deltaX)
        // Content shorter than the view is at both ends at once: the direction decides which is pushed.
        let edge: Edge = event.deltaY < 0 ? .bottom : .top
        guard isVertical, before.isAt(edge) else {
            letGo(at: event.time)
            return Outcome(hint: retreatHint(at: event.time))
        }
        if hold?.edge == edge {
            // What passed since the last notch counts by that notch, before this one takes its place.
            hold?.count(to: event.time)
            hold?.lastTurn = event.time
            hold?.countedTo = event.time
        } else {
            letGo(at: event.time)
            take(edge, isWheel: true, at: event.time, neighbour: neighbour)
        }
        return resolve(at: event.time)
    }
}
