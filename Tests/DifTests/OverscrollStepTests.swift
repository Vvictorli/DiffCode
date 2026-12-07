import XCTest
@testable import DifKit

/// Holding past an end of the diff, fed with made-up scroll events over a 1000-point document in a 400-point view.
final class OverscrollStepTests: XCTestCase {
    private typealias Step = OverscrollStep
    private let maxOffset: CGFloat = 600

    private var step = Step()
    private var offset: CGFloat = 0
    private var time: TimeInterval = 100
    private var neighbours: Set<Step.Edge> = [.top, .bottom]
    private var asked: [Step.Edge] = []
    private var forwarded = 0
    /// Just past the time an end is held for, clear of rounding.
    private let full = OverscrollStep.duration + 0.001

    /// One event, 16 ms after the last; the scroll view moves the view by `deltaY` (rubber band included) when it is
    /// given the event.
    @discardableResult
    private func send(_ phase: Step.Phase, _ deltaY: CGFloat, momentum: Bool = false, rubberBand: Bool = true,
                      max: CGFloat? = nil) -> Step.Outcome {
        time += 0.016
        let limit = max ?? maxOffset
        let event = Step.Event(phase: phase, isMomentum: momentum, deltaY: deltaY, time: time)
        let before = Step.Geometry(offset: offset, maxOffset: limit)
        return step.handle(event, before: before, scroll: {
            forwarded += 1
            let moved = offset - deltaY
            offset = rubberBand ? moved : Swift.min(Swift.max(0, moved), limit)
            return Step.Geometry(offset: offset, maxOffset: limit)
        }, neighbour: { edge in
            asked.append(edge)
            return neighbours.contains(edge) ? "beyond.txt" : nil
        })
    }

    @discardableResult
    private func wheel(_ deltaY: CGFloat, max: CGFloat? = nil) -> Step.Outcome {
        send(.none, deltaY, rubberBand: false, max: max)
    }

    /// Time passing with no event.
    @discardableResult
    private func wait(_ seconds: TimeInterval, max: CGFloat? = nil) -> Step.Outcome {
        time += seconds
        return step.tick(at: time, geometry: Step.Geometry(offset: offset, maxOffset: max ?? maxOffset))
    }

    /// Turns the wheel every 50 ms for `seconds`; the outcome of the last notch.
    private func turn(_ deltaY: CGFloat, for seconds: TimeInterval, max: CGFloat? = nil) -> Step.Outcome {
        var outcome = Step.Outcome()
        let end = time + seconds
        while time < end, outcome.trigger == nil {
            time += 0.05 - 0.016
            outcome = wheel(deltaY, max: max)
        }
        return outcome
    }

    func testMomentumFromTheMiddleBouncesAtTheEndWithoutMoving() {
        offset = 300
        send(.began, -50)
        send(.changed, -100)
        send(.ended, 0)
        // The flick carries the view past the end, and stays there a long while.
        for _ in 0..<60 {
            let outcome = send(.none, -30, momentum: true)
            XCTAssertNil(outcome.trigger)
            XCTAssertNil(outcome.hint)
        }
        XCTAssertNil(wait(1).trigger)
    }

    func testHoldingAStretchedEndMovesOnce() {
        offset = maxOffset - 100
        send(.began, -40)
        // Still dragging from the middle: carrying on past the end holds it.
        var outcome = send(.changed, -80)
        XCTAssertNil(outcome.trigger)
        XCTAssertEqual(outcome.hint?.edge, .bottom)
        XCTAssertEqual(outcome.hint?.progress, 0)
        XCTAssertEqual(outcome.hint?.neighbour, "beyond.txt")
        // The fingers rest: no events, only time.
        outcome = wait(Step.duration / 2)
        XCTAssertNil(outcome.trigger)
        XCTAssertEqual(outcome.hint?.progress ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(outcome.hint?.shown, 1)
        XCTAssertEqual(wait(full / 2).trigger, .bottom)
        XCTAssertNil(wait(1).trigger, "only once")
        XCTAssertEqual(asked, [.bottom], "the file beyond is asked for once per hold")
    }

    func testHowFarItIsPulledDoesNotMatter() {
        offset = maxOffset
        send(.began, -10)
        let outcome = send(.changed, -400)
        XCTAssertNil(outcome.trigger)
        XCTAssertLessThan(outcome.hint?.progress ?? 1, 0.05)

        // A slight stretch does not hold the end at all.
        step = Step()
        offset = maxOffset
        send(.began, -2)
        XCTAssertNil(send(.changed, -2).hint)
        XCTAssertNil(wait(1).trigger)
    }

    func testTheBarComesOutBeforeTheTimeIsUp() {
        offset = maxOffset
        send(.began, -10)
        let half = wait(Step.reveal / 2)
        XCTAssertEqual(half.hint?.shown ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(wait(Step.reveal).hint?.shown, 1)
    }

    func testLettingGoEarlyMovesNothing() {
        offset = maxOffset
        send(.began, -10)
        send(.changed, -40)
        XCTAssertNotNil(wait(Step.duration / 2).hint)
        // Let go: the rubber band springs back, nothing moves.
        let released = send(.ended, 0)
        XCTAssertNil(released.trigger)
        XCTAssertNil(send(.none, 20, momentum: true).trigger)
        let later = wait(1)
        XCTAssertNil(later.trigger)
        XCTAssertNil(later.hint)
    }

    func testABarLetGoWaitsThenGoesBackTheWayItCameFading() {
        offset = maxOffset
        send(.began, -10)
        wait(0.3)
        let released = send(.ended, 0)
        let held = released.hint?.progress ?? 0
        XCTAssertEqual(held, 0.316 / Step.duration, accuracy: 0.001)
        XCTAssertEqual(released.hint?.opacity, 1)
        // It stays as it is for a moment.
        let paused = wait(Step.pause - 0.01)
        XCTAssertEqual(paused.hint?.progress ?? 0, held, accuracy: 0.001)
        XCTAssertEqual(paused.hint?.opacity, 1)
        // Then goes back as fast as it came: half the time it was held, half way back and half faded.
        let halfBack = wait(0.01 + 0.158)
        XCTAssertEqual(halfBack.hint?.progress ?? 0, held / 2, accuracy: 0.001)
        XCTAssertEqual(halfBack.hint?.opacity ?? 0, 0.5, accuracy: 0.001)
        XCTAssertEqual(halfBack.hint?.neighbour, "beyond.txt")
        XCTAssertNil(halfBack.trigger)
        XCTAssertNotNil(wait(0.15).hint)
        XCTAssertNil(wait(0.01).hint, "gone once it is all the way back")
    }

    func testHoldingAgainTakesUpABarGoingBack() {
        offset = maxOffset
        send(.began, -10)
        wait(0.4)
        send(.ended, 0)
        offset = maxOffset
        let goingBack = wait(Step.pause + 0.2).hint?.progress ?? 0
        XCTAssertEqual(goingBack, 0.216 / Step.duration, accuracy: 0.001)
        let again = send(.began, -10)
        XCTAssertEqual(again.hint?.progress ?? 0, 0.2 / Step.duration, accuracy: 0.001)
        XCTAssertEqual(again.hint?.opacity, 1)
        XCTAssertNil(wait(0.39).trigger)
        XCTAssertEqual(wait(0.02).trigger, .bottom)
        XCTAssertEqual(asked, [.bottom], "the same hold, as far as the file beyond goes")
    }

    func testTheOtherEndDoesNotTakeUpABarGoingBack() {
        offset = 0
        send(.began, -10, max: 0)
        wait(0.4, max: 0)
        send(.ended, 0, max: 0)
        offset = 0
        XCTAssertEqual(send(.began, 10, max: 0).hint?.edge, .top)
        XCTAssertEqual(wait(0.001, max: 0).hint?.progress ?? 1, 0, accuracy: 0.01)
    }

    func testAnEndThatSprangBackWithoutSayingSoIsLetGo() {
        offset = maxOffset
        send(.began, -10)
        send(.changed, -40)
        // The gesture's end never arrived, but the view is back at rest.
        offset = maxOffset
        XCTAssertNil(wait(0.3).trigger)
        XCTAssertNil(wait(Step.duration).trigger, "let go, and going back")
        XCTAssertNil(wait(1).hint)
    }

    func testAfterMovingTheRestOfTheGestureIsSwallowedUntilTheNextBegins() {
        offset = maxOffset
        send(.began, -10)
        XCTAssertEqual(wait(full).trigger, .bottom)
        offset = 0  // The next file came in at its top.
        let swallowed = forwarded
        XCTAssertFalse(send(.changed, -60).forward)
        XCTAssertNil(send(.changed, -60).trigger)
        XCTAssertTrue(send(.ended, 0).forward, "the scroll view still hears the gesture end")
        XCTAssertFalse(send(.none, -40, momentum: true).forward)
        XCTAssertEqual(offset, 0)
        XCTAssertEqual(forwarded, swallowed + 1)
        // Touching the trackpad stops the momentum and starts a new gesture.
        XCTAssertTrue(send(.mayBegin, 0).forward)
        XCTAssertTrue(send(.began, -10).forward)
        XCTAssertEqual(offset, 10)
    }

    func testTurningTheWheelOnAtTheEndMoves() {
        offset = maxOffset
        let first = wheel(-1)
        XCTAssertNil(first.trigger)
        XCTAssertEqual(first.hint?.edge, .bottom)
        XCTAssertEqual(first.hint?.progress, 0)
        let half = turn(-1, for: Step.duration / 2)
        XCTAssertNil(half.trigger)
        XCTAssertEqual(half.hint?.progress ?? 0, 0.5, accuracy: 0.1)
        XCTAssertEqual(turn(-1, for: Step.duration).trigger, .bottom)
        // Turning on right away does not carry on into the next file.
        offset = 0
        XCTAssertFalse(wheel(-1).forward)
        XCTAssertEqual(offset, 0)
        // Once the wheel rests it scrolls the new document.
        time += Step.wheelGap
        XCTAssertTrue(wheel(-1).forward)
        XCTAssertEqual(offset, 1)
    }

    func testHowFastTheWheelTurnsDoesNotMatter() {
        offset = maxOffset
        // A smooth wheel's burst: many big steps at once.
        for _ in 0..<10 { XCTAssertNil(wheel(-80).trigger) }
        // Between notches the time moves the bar on.
        XCTAssertEqual(wait(0.1).hint?.edge, .bottom)
    }

    func testWheelReachingTheEndDoesNotCountTheNotchThatGotThere() {
        offset = maxOffset - 5
        XCTAssertNil(wheel(-10).hint)
        XCTAssertEqual(offset, maxOffset)
        XCTAssertNotNil(wheel(-1).hint)
    }

    func testARestingWheelLetsGo() {
        offset = maxOffset
        _ = turn(-1, for: Step.duration / 2)
        let turning = wait(Step.wheelStall / 2).hint
        XCTAssertEqual(turning?.opacity, 1, "not yet")
        // The time stops counting once the wheel is no longer turning, and the bar stays for a moment.
        let stalled = wait(Step.wheelStall / 2 + Step.pause - 0.01).hint
        XCTAssertEqual(stalled?.opacity, 1)
        let held = stalled?.progress ?? 0
        XCTAssertGreaterThan(held, turning?.progress ?? 1)
        // Then it goes back.
        let goingBack = wait(0.1)
        XCTAssertNil(goingBack.trigger)
        XCTAssertLessThan(goingBack.hint?.progress ?? 1, held)
        XCTAssertLessThan(goingBack.hint?.opacity ?? 1, 1)
        XCTAssertNil(wait(1).hint, "the bar goes")
        // The time starts again.
        XCTAssertEqual(wheel(-1).hint?.progress, 0)
        // A pause between notches does too, even before a tick notices.
        time += 2
        XCTAssertEqual(wheel(-1).hint?.progress, 0)
    }

    func testASlowWheelStallsButKeepsWhatItTurned() {
        offset = maxOffset
        wheel(-1)
        // Notches further apart than the wheel counts as turning, but not so far as to let go.
        var last: CGFloat = 0
        for _ in 0..<3 {
            time += 0.2 - 0.016
            let progress = wheel(-1).hint?.progress ?? 0
            XCTAssertEqual(progress - last, Step.wheelStall / Step.duration, accuracy: 0.001)
            last = progress
        }
    }

    func testAWheelThatStoppedNeverMoves() {
        offset = maxOffset
        wheel(-1)
        for _ in 0..<20 { XCTAssertNil(wait(0.1).trigger) }
    }

    func testContentShorterThanTheViewGoesTheWayItIsPulled() {
        offset = 0
        send(.began, 10, max: 0)
        XCTAssertEqual(send(.changed, 30, max: 0).hint?.edge, .top)
        XCTAssertEqual(wait(full, max: 0).trigger, .top)

        step = Step()
        offset = 0
        XCTAssertEqual(wheel(-1, max: 0).hint?.edge, .bottom)
        _ = turn(-1, for: Step.duration / 2, max: 0)
        let back = wheel(1, max: 0)
        XCTAssertEqual(back.hint?.edge, .top, "turning back starts over at the other end")
        XCTAssertEqual(back.hint?.progress, 0)
        XCTAssertEqual(turn(1, for: Step.duration * 2, max: 0).trigger, .top)
    }

    func testTheTopWorksLikeTheBottom() {
        offset = 50
        send(.began, 40)
        XCTAssertEqual(send(.changed, 40).hint?.edge, .top)
        XCTAssertEqual(wait(full).trigger, .top)
        XCTAssertEqual(Step.Edge.top.delta, -1)
        XCTAssertEqual(Step.Edge.bottom.delta, 1)

        step = Step()
        offset = 0
        XCTAssertEqual(turn(1, for: Step.duration * 2).trigger, .top)
    }

    func testFallingBackThenPullingTheOtherEnd() {
        offset = 0
        send(.began, -10, max: 0)
        XCTAssertEqual(send(.changed, -20, max: 0).hint?.edge, .bottom)
        wait(Step.duration / 2, max: 0)
        // Back to rest: no end is stretched, and the bar is let go.
        let atRest = send(.changed, 30, max: 0)
        XCTAssertEqual(atRest.hint?.edge, .bottom)
        XCTAssertNil(atRest.trigger)
        XCTAssertEqual(offset, 0)
        // On past rest the other end stretches, timed from nothing.
        let otherEnd = send(.changed, 30, max: 0)
        XCTAssertEqual(otherEnd.hint?.edge, .top)
        XCTAssertEqual(otherEnd.hint?.progress, 0)
        XCTAssertEqual(wait(full, max: 0).trigger, .top)
        XCTAssertEqual(asked, [.bottom, .top])
    }

    func testTheTrackpadRightAfterAWheelMoveIsNotSwallowed() {
        offset = maxOffset
        XCTAssertEqual(turn(-1, for: Step.duration * 2).trigger, .bottom)
        offset = 0
        // Well within the wheel's rest.
        XCTAssertTrue(send(.began, -10).forward)
        XCTAssertEqual(offset, 10)
        send(.ended, 0)
        let notch = wheel(-1)
        XCTAssertTrue(notch.forward)
        XCTAssertNil(notch.hint)
        XCTAssertEqual(offset, 11)
    }

    func testANewDocumentIsTimedFromNothing() {
        offset = maxOffset
        _ = turn(-1, for: Step.duration / 2)
        step.resetHold()
        XCTAssertNil(wait(0.01).hint)
        // A short file came in: the next notch is only the first at its end.
        offset = 0
        let notch = wheel(-1, max: 0)
        XCTAssertNil(notch.trigger)
        XCTAssertEqual(notch.hint?.progress, 0)
        XCTAssertEqual(asked, [.bottom, .bottom], "the file beyond is asked for again")
    }

    func testANewDocumentKeepsSwallowingWhatMoved() {
        offset = maxOffset
        send(.began, -10)
        XCTAssertEqual(wait(full).trigger, .bottom)
        step.resetHold()
        offset = 0
        XCTAssertFalse(send(.changed, -60).forward)
        XCTAssertTrue(send(.ended, 0).forward)
        XCTAssertFalse(send(.none, -40, momentum: true).forward)
        XCTAssertEqual(offset, 0)

        step = Step()
        offset = maxOffset
        XCTAssertEqual(turn(-1, for: Step.duration * 2).trigger, .bottom)
        step.resetHold()
        offset = 0
        XCTAssertFalse(wheel(-1).forward)
        XCTAssertEqual(offset, 0)
    }

    func testWithoutAFileBeyondNothingShowsAndNothingMoves() {
        neighbours = [.top]
        offset = maxOffset
        send(.began, -10)
        XCTAssertNil(send(.changed, -10).hint)
        let outcome = wait(Step.duration * 3)
        XCTAssertNil(outcome.trigger)
        XCTAssertNil(outcome.hint)
        XCTAssertTrue(send(.changed, -10).forward, "nothing is swallowed")
        XCTAssertNil(send(.ended, 0).hint, "and nothing goes back")
        XCTAssertEqual(asked, [.bottom], "asked once, not at every event")

        step = Step()
        offset = maxOffset
        let turned = turn(-1, for: Step.duration * 3)
        XCTAssertNil(turned.trigger)
        XCTAssertNil(turned.hint)
        XCTAssertNil(wait(Step.wheelGap).hint)
    }
}
