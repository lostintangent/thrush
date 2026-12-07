import Foundation
import Testing
@testable import ThrushApp
@testable import ThrushAppBench

@MainActor struct MotionCheckTests {
    let bounds = CGRect(x: 0, y: 0, width: 801, height: 600)

    @Test func canvasesThatTileTheWindowAreNeitherApartNorOverlapping() {
        let tiled = MotionCheck.cover([CGRect(x: 0, y: 0, width: 400, height: 600), CGRect(x: 401, y: 0, width: 400, height: 299),
                                       CGRect(x: 401, y: 300, width: 400, height: 300)], in: bounds)
        #expect(tiled.apart == 1)
        #expect(tiled.overlap == 0)
    }

    @Test func aCanvasThatLeavesBeforeItsNeighborArrivesShowsAsApart() {
        let parted = MotionCheck.cover([CGRect(x: 0, y: 0, width: 520, height: 600)], in: bounds)
        #expect(parted.apart == 281)
        let doubled = MotionCheck.cover([CGRect(x: 0, y: 0, width: 420, height: 600), CGRect(x: 401, y: 0, width: 400, height: 600)],
                                        in: bounds)
        #expect(doubled.overlap == 19)
        #expect(doubled.apart == 0)
    }

    @Test func anEdgeThatPassesItsPlaceOrBacksAwayFromItOvershoots() {
        func track(_ values: [Double]) -> MotionCheck.Track { values.enumerated().map { (Double($0.offset) / 60, ["edge": $0.element]) } }
        #expect(MotionCheck.overshoot(track([800, 600, 430, 401, 400, 400])) == 0)
        #expect(MotionCheck.overshoot(track([800, 600, 396, 399, 400])) == 4)
        #expect(MotionCheck.overshoot(track([800, 803, 600, 400])) == 3)
        #expect(MotionCheck.overshoot(track([400, 400, 402, 400])) == 2)
    }

    @Test func settlingRunsFromTheLastStillFrameToTheFirstWithEverythingInPlace() {
        // The play waits half a second before anything moves, which isn't the motion's time.
        func track(_ values: [Double], after wait: Double = 0.5, every frame: Double = 1 / 64) -> MotionCheck.Track {
            [(0, ["x": values[0]])] + values.enumerated().map { (wait + Double($0.offset) * frame, ["x": $0.element]) }
        }
        #expect(MotionCheck.settling(track([0, 120, 159.2, 159.8, 160, 160])) == 3.0 / 64)
        #expect(MotionCheck.settling(track([160, 160, 160])) == 0)
        #expect(MotionCheck.settling(track([0, 160, 160])) == 1.0 / 64)
        #expect(MotionCheck.settling(track([0, 120, 159.8, 160], every: 0.125)) == nil)
    }

    @Test func aSpringThatJumpsOrDragsBreaksItsRule() {
        #expect(MotionCheck.Rule.settle.allowed.contains(0.45))
        #expect(!MotionCheck.Rule.settle.allowed.contains(1.0 / 64))
        #expect(!MotionCheck.Rule.settle.allowed.contains(0.72))
    }

    @Test func withReduceMotionAFrameOnTheWayCounts() {
        let jumped: MotionCheck.Track = [(0, ["x": 0]), (0.1, ["x": 160]), (0.2, ["x": 160])]
        let eased: MotionCheck.Track = [(0, ["x": 0]), (0.05, ["x": 40]), (0.1, ["x": 120]), (0.15, ["x": 160])]
        #expect(MotionCheck.between(jumped) == 0)
        #expect(MotionCheck.between(eased) == 2)
    }

    @Test func gridsThatStartBelowTheStripAreNotCanvasesParting() {
        let low = MotionCheck.Sample(time: 0, canvases: [ObjectIdentifier(NSObject.self): CGRect(x: 0, y: 14, width: 801, height: 586)],
                                     bounds: bounds)
        let measured = MotionCheck.measure("Resize window", [low], reducesMotion: false)
        #expect(measured.first { $0.rule == .underStrip }?.value == 14)
        #expect(measured.first { $0.rule == .apart }?.value == 0)
    }

    @Test func aClosingSplitIsHeldToCanvasesThatNeverPart() {
        let left = ObjectIdentifier(NSObject.self), right = ObjectIdentifier(NSString.self)
        var samples = [MotionCheck.Sample(time: 0, canvases: [left: CGRect(x: 0, y: 0, width: 400, height: 600),
                                                             right: CGRect(x: 401, y: 0, width: 400, height: 600)], bounds: bounds)]
        // The closing canvas fades at once, and its neighbor takes three frames to cross where it was.
        for (index, width) in [400.0, 600, 760, 801].enumerated() {
            samples.append(MotionCheck.Sample(time: Double(index + 1) / 60, canvases: [left: CGRect(x: 0, y: 0, width: width, height: 600)],
                                              bounds: bounds))
        }
        let measured = MotionCheck.measure("Close split", samples, reducesMotion: false)
        #expect(measured.first { $0.rule == .apart }?.value == 401)
        #expect(measured.first { $0.rule == .overshoot }?.value == 0)
        #expect(MotionCheck.measure("Close split", samples, reducesMotion: true).first { $0.rule == .between }?.value == 2)
    }

    @Test func theQuickTerminalsSheetShowsOnceItHasOpacityAndSettlesWhereItRests() {
        let rest = CGRect(x: 8, y: 885, width: 2864, height: 729)
        func sheet(_ time: Double, _ offset: Double, _ opacity: Double) -> MotionCheck.Sample {
            MotionCheck.Sample(time: time, bounds: bounds, sheet: (rest.offsetBy(dx: 0, dy: offset), opacity))
        }
        // The hotkey orders the sheet in clear, a height above where it rests, and its first step shows it.
        let samples = [MotionCheck.Sample(time: 0, bounds: bounds), sheet(0.25, 729, 0)]
            + [600.0, 300, 80, 6, 0.3, 0].enumerated().map { sheet(0.25 + Double($0.offset + 1) / 64, $0.element, 1) }
        let measured = MotionCheck.measure("Summon", samples, inputs: [0.2], reducesMotion: false)
        #expect(measured.first { $0.rule == .responds }?.value == 2)
        #expect(measured.first { $0.rule == .settle }?.value == 5.0 / 64)
    }

    @Test func aChangeCountsFramesFromTheInputBeforeIt() {
        let track: MotionCheck.Track = [(0, ["x": 0]), (0.02, ["x": 0]), (0.04, ["x": 0]), (0.06, ["x": 40])]
        // A press that changes nothing, then the release the change follows two frames later.
        #expect(MotionCheck.response(track, inputs: [0.01, 0.03]) == 2)
        #expect(MotionCheck.response(track, inputs: [0.05]) == 1)
        #expect(MotionCheck.response([(0, ["x": 0]), (0.02, ["x": 0, "y": 0])], inputs: [0.01]) == 1)
        #expect(MotionCheck.response([(0, ["x": 0]), (0.02, ["x": 0])], inputs: [0.01]) == nil)
    }
}
