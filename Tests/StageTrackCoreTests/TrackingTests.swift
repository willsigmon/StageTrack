import Foundation
import XCTest
@testable import StageTrackCore

private func person(_ x: Double, _ y: Double = 0.5, width: Double = 0.12,
                    height: Double = 0.28, confidence: Double = 1) -> Person {
    Person(box: CGRect(x: x - width / 2, y: y - height / 2, width: width, height: height), confidence: confidence)
}

private var settings: TrackingSettings {
    var s = TrackingSettings()
    s.headroom = 0
    return s
}

final class TrackingTests: XCTestCase {
    func testObservationFollowsTheLockedHeadAndClearsDuringAHold() {
        var tracker = TrackingController()
        let other = person(0.32)
        var speaker = person(0.72)
        speaker.anchor = .face
        let zone = StageZone.pt12xStage
        XCTAssertTrue(tracker.lock(at: speaker.center, people: [other, speaker], zone: zone))
        XCTAssertEqual(tracker.observation, speaker)
        speaker.anchor = .body
        _ = tracker.update(people: [other, speaker], at: 1, settings: settings, zone: zone)
        XCTAssertEqual(tracker.observation, speaker)
        let hold = tracker.update(people: [other], at: 1.2, settings: settings, zone: zone)
        XCTAssertEqual(hold.phase, .holding)
        XCTAssertNotNil(hold.target)
        XCTAssertNil(tracker.observation)
        _ = tracker.update(people: [speaker], at: 1.3, settings: settings, zone: zone)
        XCTAssertEqual(tracker.observation, speaker)
        tracker.releaseLock()
        XCTAssertNil(tracker.observation)
    }

    func testStationaryNoiseGeneratesNoCommands() {
        var tracker = TrackingController()
        for i in 0..<300 {
            let jitter = sin(Double(i)) * 0.049
            let out = tracker.update(people: [person(0.5 + jitter, 0.5 - jitter)],
                                     at: Double(i) / 60, settings: settings, zone: StageZone())
            XCTAssertNil(out.command)
            XCTAssertEqual(out.velocity, .stopped)
            XCTAssertEqual(out.phase, .following)
        }
    }

    func testHysteresisRemainsMovingInsideOuterBandAndDoesNotChatterOnExit() {
        var servo = AxisServo()
        func step(_ error: Double) -> Int {
            servo.step(error: error, radius: 0.10, dt: 0.1, limit: 12, sensitivity: 1, exponent: 1)
        }
        XCTAssertEqual(step(0.09), 0)
        XCTAssertGreaterThan(step(0.11), 0)
        XCTAssertGreaterThan(step(0.09), 0)
        XCTAssertEqual(step(0.07), 0)
        for _ in 0..<10 { XCTAssertEqual(step(0.09), 0) }
    }

    func testSpeedScalesWithErrorSensitivityAndProfileButNeverExceedsLimits() {
        func settled(_ x: Double, _ sensitivity: Double, profile: CameraGeneration = .autoGeneric) -> Velocity {
            var s = settings
            s.maxPan = 18
            s.maxTilt = 4
            s.sensitivity = sensitivity
            var tracker = TrackingController()
            var velocity = Velocity.stopped
            for i in 0...50 {
                velocity = tracker.update(people: [person(x, 0.25)], at: Double(i) / 30, settings: s,
                                          zone: StageZone(), profile: profile).velocity
                XCTAssertLessThanOrEqual(abs(velocity.pan), s.maxPan)
                XCTAssertLessThanOrEqual(abs(velocity.tilt), s.maxTilt)
            }
            return velocity
        }
        XCTAssertGreaterThan(settled(0.85, 1).pan, settled(0.65, 1).pan)
        XCTAssertGreaterThan(settled(0.72, 1.6).pan, settled(0.72, 0.7).pan)
        XCTAssertLessThan(settled(0.72, 1, profile: .ptzOpticsG2).pan, settled(0.72, 1).pan)
        XCTAssertLessThan(settled(0.72, 1, profile: .pt12xSdiWhG2).pan,
                          settled(0.72, 1, profile: .ptzOpticsG2).pan)
        XCTAssertEqual(settled(0.87, 2.4), Velocity(pan: 18, tilt: 4))
        XCTAssertLessThan(settled(0.2, 1).pan, 0)
    }

    func testDerivativeDampsApproachAndRampsLimitAccelerationAndDeceleration() {
        var stationary = AxisServo()
        var approaching = AxisServo()
        var previous = 0
        for _ in 0..<40 {
            // A 0.05 step is small enough to expose the derivative term
            // without the independent braking limit masking it.
            let speed = approaching.step(error: 0.30, radius: 0.05, dt: 1 / 30, limit: 20,
                                         sensitivity: 1, exponent: 1)
            XCTAssertLessThanOrEqual(speed - previous, 2)
            previous = speed
            _ = stationary.step(error: 0.25, radius: 0.05, dt: 1 / 30, limit: 20,
                                sensitivity: 1, exponent: 1)
        }
        let base = stationary.step(error: 0.25, radius: 0.05, dt: 0.1, limit: 20, sensitivity: 1, exponent: 1)
        let damped = approaching.step(error: 0.25, radius: 0.05, dt: 0.1, limit: 20, sensitivity: 1, exponent: 1)
        XCTAssertLessThan(damped, base)
        let braking = approaching.step(error: 0, radius: 0.05, dt: 0.033, limit: 20, sensitivity: 1, exponent: 1)
        XCTAssertGreaterThan(braking, 0)
        XCTAssertLessThanOrEqual(damped - braking, 2)
    }

    func testExponentialSmoothingAffectsPositionAndSizeIndependentlyOfFrameRate() throws {
        func filtered(_ fps: Int) throws -> CGRect {
            var s = settings
            s.smoothing = 0.8
            var tracker = TrackingController()
            var out = tracker.update(people: [person(0.5)], at: 0, settings: s, zone: StageZone())
            for i in 1...(fps / 10) {
                out = tracker.update(people: [person(0.6, 0.45, width: 0.16, height: 0.36)],
                                     at: Double(i) / Double(fps), settings: s, zone: StageZone())
            }
            return try XCTUnwrap(out.target)
        }
        let box = try filtered(30)
        XCTAssertEqual(box.midX, 0.5 + 0.1 * (1 - pow(0.8, 3)), accuracy: 0.0001)
        XCTAssertGreaterThan(box.height, 0.28)
        XCTAssertLessThan(box.height, 0.36)
        XCTAssertEqual(try filtered(60).midX, box.midX, accuracy: 0.0001)
        XCTAssertEqual(try filtered(20).width, box.width, accuracy: 0.0001)
    }

    func testStageAndConfidenceRejectBystandersForAutoSelectionAndClicks() {
        var tracker = TrackingController()
        let zone = StageZone(left: 0.2, right: 0.8, top: 0.1, bottom: 0.7)
        let crowd = [person(0.14), person(0.88), person(0.51, 0.82), person(0.6, 0.69, height: 0.5),
                     person(0.5, confidence: 0.2), person(0.5, 0.05)]
        let out = tracker.update(people: crowd, at: 0, settings: settings, zone: zone)
        XCTAssertEqual(out.phase, .searching)
        XCTAssertNil(out.command)
        for passer in crowd {
            XCTAssertFalse(tracker.lock(at: passer.center, people: crowd, zone: zone))
        }
        let speaker = person(0.7, 0.37)
        let selected = tracker.update(people: crowd + [speaker], at: 1, settings: settings, zone: zone)
        XCTAssertEqual(selected.target, speaker.box)
        XCTAssertGreaterThan(selected.velocity.pan, 0)
        XCTAssertGreaterThan(selected.velocity.tilt, 0)
    }

    func testClickLockResistsDistractorAndStaysLostUntilExplicitRelease() {
        var tracker = TrackingController()
        let side = person(0.76)
        let other = person(0.47)
        XCTAssertTrue(tracker.lock(at: side.center, people: [other, side], zone: StageZone()))
        XCTAssertFalse(tracker.lock(at: .zero, people: [other], zone: StageZone()))
        let following = tracker.update(people: [other, side], at: 0, settings: settings, zone: StageZone())
        XCTAssertGreaterThan(following.velocity.pan, 0)
        let hold = tracker.update(people: [other], at: 0.1, settings: settings, zone: StageZone())
        XCTAssertEqual(hold.phase, .holding)
        XCTAssertEqual(hold.command, .stop)
        let lost = tracker.update(people: [other], at: 3, settings: settings, zone: StageZone())
        XCTAssertEqual(lost.phase, .lockLost)
        XCTAssertNil(lost.command)
        XCTAssertEqual(tracker.update(people: [other], at: 4, settings: settings, zone: StageZone()).phase, .lockLost)
        tracker.releaseLock()
        XCTAssertEqual(tracker.update(people: [other], at: 5, settings: settings, zone: StageZone()).target, other.box)
    }

    func testLockedSpeakerCrossingAnotherPersonMaintainsDirection() {
        var tracker = TrackingController()
        var tuning = settings
        tuning.smoothing = 0
        let speaker = person(0.32)
        XCTAssertTrue(tracker.lock(at: speaker.center, people: [speaker], zone: StageZone()))
        for step in 0...12 {
            let position = 0.32 + 0.03 * Double(step)
            let crowd = [person(1 - position), person(position)]
            let out = tracker.update(people: crowd, at: Double(step) * 0.05, settings: tuning, zone: StageZone())
            if step == 6 {
                // At the ambiguous crossing, stopping briefly is preferable
                // to changing subjects based on detection array order.
                XCTAssertEqual(out.phase, .holding)
                XCTAssertEqual(out.velocity, .stopped)
            } else {
                XCTAssertEqual(out.phase, .following)
                XCTAssertEqual(out.target?.midX ?? -1, position, accuracy: 0.0001, "Frame \(step)")
            }
        }
        XCTAssertTrue(tracker.isLocked)
    }

    func testLockTimeoutBeatsFirstDetectionAfterAnExpiredHold() {
        var tracker = TrackingController()
        let chosen = person(0.7)
        var s = settings
        s.lostHold = 0.5
        XCTAssertTrue(tracker.lock(at: chosen.center, people: [chosen], zone: StageZone()))
        _ = tracker.update(people: [chosen], at: 0, settings: s, zone: StageZone())
        _ = tracker.update(people: [], at: 0.1, settings: s, zone: StageZone())
        let result = tracker.update(people: [chosen], at: 0.61, settings: s, zone: StageZone())
        XCTAssertEqual(result.phase, .lockLost)
        XCTAssertNil(result.command)
        XCTAssertEqual(result.velocity, .stopped)
    }

    func testHeadroomAndVisionCoordinateConversion() {
        let person = Person(visionBox: CGRect(x: 0.44, y: 0.58, width: 0.12, height: 0.20), confidence: 1)
        XCTAssertEqual(person.box.midY, 0.32, accuracy: 0.0001)
        var tracker = TrackingController()
        XCTAssertGreaterThan(tracker.update(people: [person], at: 0, settings: settings,
                                            zone: StageZone()).velocity.tilt, 0)
        tracker.reset()
        var s = settings
        s.headroom = 0.18
        XCTAssertEqual(tracker.update(people: [person], at: 1, settings: s, zone: StageZone()).velocity, .stopped)
        s.deadzoneY = 0.6
        s.headroom = 0.25
        XCTAssertEqual(s.validated.deadzone.minY, 0, accuracy: 1e-8)
        s.headroom = -0.25
        XCTAssertEqual(s.validated.deadzone.maxY, 1, accuracy: 1e-8)
    }

    func testPT12XBrakeReleasesSoonerThanTheGenericServo() {
        let brake = CameraGeneration.pt12xSdiWhG2.defaults.brakeFraction
        XCTAssertGreaterThan(brake, 0.72)
        var gentle = AxisServo()
        var generic = AxisServo()
        func gentleStep(_ error: Double) -> Int {
            gentle.step(error: error, radius: 0.10, dt: 0.1, limit: 12,
                        sensitivity: 1, exponent: 1, brakeFraction: brake)
        }
        func genericStep(_ error: Double) -> Int {
            generic.step(error: error, radius: 0.10, dt: 0.1, limit: 12, sensitivity: 1, exponent: 1)
        }
        XCTAssertEqual(gentleStep(0.09), 0)
        XCTAssertGreaterThan(gentleStep(0.11), 0)
        XCTAssertGreaterThan(gentleStep(0.09), 0)
        XCTAssertEqual(gentleStep(0.08), 0)
        XCTAssertEqual(gentleStep(0.09), 0)
        XCTAssertGreaterThan(genericStep(0.11), 0)
        XCTAssertGreaterThan(genericStep(0.09), 0)
        XCTAssertGreaterThan(genericStep(0.08), 0)
    }

    func testPT12XStageWalkIgnoresSwayAndTheFrontRow() {
        let tuning = TrackingSettings.pt12xStageWalk
        let zone = StageZone.pt12xStage
        let profile = CameraGeneration.pt12xSdiWhG2
        var tracker = TrackingController()
        for i in 0..<180 {
            let sway = sin(Double(i) / 8) * 0.04
            let out = tracker.update(people: [person(0.5 + sway, 0.46)],
                                     at: Double(i) / 30, settings: tuning, zone: zone, profile: profile)
            XCTAssertNil(out.command)
            XCTAssertEqual(out.velocity, .stopped)
            XCTAssertEqual(out.phase, .following)
        }
        let frontRow = person(0.5, 0.92, width: 0.2, height: 0.24)
        XCTAssertFalse(zone.includes(frontRow))
        let held = tracker.update(people: [frontRow], at: 8, settings: tuning, zone: zone, profile: profile)
        XCTAssertEqual(held.phase, .holding)
        XCTAssertEqual(held.velocity, .stopped)
        var walk = TrackingController()
        var fastest = 0
        for i in 0..<40 {
            let out = walk.update(people: [person(0.78, 0.46)], at: Double(i) / 20,
                                  settings: tuning, zone: zone, profile: profile)
            fastest = max(fastest, out.velocity.pan)
            XCTAssertLessThanOrEqual(abs(out.velocity.pan), tuning.maxPan)
            XCTAssertLessThanOrEqual(abs(out.velocity.tilt), tuning.maxTilt)
        }
        XCTAssertGreaterThan(fastest, 0)
        XCTAssertLessThanOrEqual(fastest, 6)
    }

    func testWideFallbackAssignmentDoesNotEnableRecall() {
        var tuning = TrackingSettings()
        XCTAssertFalse(tuning.fallbackEnabled)
        XCTAssertEqual(tuning.fallbackPreset, 1)
        tuning.useAsWideFallback(4)
        XCTAssertEqual(tuning.fallbackPreset, 4)
        XCTAssertFalse(tuning.fallbackEnabled)
        tuning.fallbackEnabled = true
        tuning.useAsWideFallback(8)
        XCTAssertEqual(tuning.fallbackPreset, 8)
        XCTAssertTrue(tuning.fallbackEnabled)
        tuning.useAsWideFallback(200)
        XCTAssertEqual(tuning.fallbackPreset, 89)
        tuning.useAsWideFallback(-3)
        XCTAssertEqual(tuning.fallbackPreset, 0)
        XCTAssertTrue(tuning.fallbackEnabled)
    }

    func testBriefOcclusionStopsAndReacquiresWithoutWhipThenRecallsOnlyOnce() {
        var tracker = TrackingController()
        var s = settings
        s.lostHold = 1.5
        s.fallbackEnabled = true
        s.fallbackPreset = 7
        func step(_ time: Double, _ visible: Bool = false) -> TrackingOutput {
            tracker.update(people: visible ? [person(0.79)] : [], at: time, settings: s, zone: StageZone())
        }
        XCTAssertNil(step(0).command)
        XCTAssertNil(step(3).command) // No speaker acquired yet: never recall.
        XCTAssertTrue(step(4, true).velocity.pan > 0)
        XCTAssertEqual(step(4.1).command, .stop)
        XCTAssertNil(step(5.5).command)
        XCTAssertEqual(step(5.55, true).phase, .following)
        XCTAssertEqual(step(5.7).command, .stop)
        XCTAssertNil(step(7.19).command)
        XCTAssertEqual(step(7.21).command, .preset(.recall, 7))
        XCTAssertEqual(step(7.5, true).phase, .fallback)
        XCTAssertNil(step(12).command)
        XCTAssertNil(step(25).command)
        XCTAssertEqual(step(26, true).phase, .following)
    }

    func testGateLimitsAndDeduplicatesPacketsAndDoesNotLoseThrottledStop() {
        var gate = VelocityGate()
        var sent = 0
        for i in 0..<1000 {
            let command = gate.offer(Velocity(pan: 1 + i % 7, tilt: 2), at: Double(i) / 1000, rate: 20)
            if command != nil { sent += 1 }
        }
        XCTAssertEqual(sent, 20)
        for i in 1...20 {
            let alreadySent = gate.last
            XCTAssertNil(gate.offer(alreadySent, at: Double(i), rate: 20))
        }
        var tracker = TrackingController()
        _ = tracker.update(people: [person(0.75)], at: 0, settings: settings, zone: StageZone())
        XCTAssertNil(tracker.update(people: [], at: 0.01, settings: settings, zone: StageZone()).command)
        XCTAssertEqual(tracker.update(people: [], at: 0.06, settings: settings, zone: StageZone()).command, .stop)
        XCTAssertNil(tracker.update(people: [], at: 0.12, settings: settings, zone: StageZone()).command)
    }

    @MainActor
    func testClosedLoopSettlesDespiteDelayedFramesJitterAndOcclusion() async throws {
        // Model 150 ms of capture/transport delay at 20 fps. The person
        // does not move, but the detected center jitters by up to 0.6%.
        for profile in CameraGeneration.allCases {
            let camera = MockCameraController()
            var tracker = TrackingController()
            let origin = person(0.81, 0.70)
            var pipeline = Array(repeating: origin.box, count: 3)
            var previousPan = 0
            var reversals = 0
            let tuning = TrackingSettings()
            for frame in 0..<260 {
                let t = Double(frame) / 20
                let delayed = pipeline.removeFirst()
                let jittered = delayed.offsetBy(dx: sin(t * 19) * 0.006, dy: cos(t * 17) * 0.006)
                let observations = (13...17).contains(frame) ? [] : [Person(box: jittered)]
                let result = tracker.update(people: observations, at: t, settings: tuning, zone: StageZone(),
                                            profile: profile)
                if let command = result.command { try camera.send(command) }
                if previousPan * result.velocity.pan < 0 { reversals += 1 }
                if result.velocity.pan != 0 { previousPan = result.velocity.pan }
                if frame == 16 { XCTAssertEqual(camera.velocity, .stopped) }
                if frame > 220 { XCTAssertEqual(camera.velocity, .stopped) }
                camera.advance(seconds: 0.05)
                pipeline.append(camera.pose.project(origin.box))
            }
            let center = Person(box: camera.pose.project(origin.box)).center
            XCTAssertTrue(tuning.deadzone.contains(center), "\(profile) stopped at \(center)")
            XCTAssertEqual(reversals, 0)
            XCTAssertEqual(camera.lastCommand, .stop)
        }
    }

    @MainActor
    func testTenMinuteVirtualWalkWithAudienceOcclusionsAndDelayedFeedback() async throws {
        let camera = MockCameraController()
        var tracker = TrackingController()
        var tuning = TrackingSettings()
        tuning.fallbackEnabled = true
        let zone = StageZone()
        let initial = person(0.68, 0.44)
        let audience = person(0.49, 0.94, width: 0.28, height: 0.3)
        var history = Array(repeating: initial.box, count: 3)
        var lastSend = -Double.infinity
        var prior = Velocity.stopped
        var maxError = 0.0
        var holds = 0
        XCTAssertTrue(tracker.lock(at: initial.center, people: [initial, audience], zone: zone))
        // 12,000 frames, then ten seconds stationary. No wall-clock delay.
        for i in 0..<12_200 {
            let time = Double(i) / 20
            let t = min(time, 600)
            let center = 0.5 + 0.24 * sin(0.36 * t + 0.85)
            let speaker = person(center, 0.44 + 0.025 * sin(0.6 * t))
            let delayed = history.removeFirst()
            let measured = Person(box: delayed.offsetBy(dx: sin(12 * time) * 0.004, dy: cos(18 * time) * 0.005))
            let occluded = i < 12_000 && (105..<111).contains(i % 211)
            let output = tracker.update(people: occluded ? [audience] : [audience, measured], at: time,
                                        settings: tuning, zone: zone)
            if occluded { holds += 1 }
            guard output.phase == (occluded ? .holding : .following) else {
                return XCTFail("Lost or switched the speaker at virtual time \(time)s: \(output.phase)")
            }
            if let command = output.command {
                guard case .drive(let velocity) = command else { return XCTFail("Unexpected fallback") }
                XCTAssertGreaterThanOrEqual(time - lastSend + 1e-8, 1 / tuning.commandHz)
                XCTAssertNotEqual(velocity, prior)
                XCTAssertLessThanOrEqual(abs(velocity.pan), tuning.maxPan)
                XCTAssertLessThanOrEqual(abs(velocity.tilt), tuning.maxTilt)
                try camera.send(command)
                prior = velocity
                lastSend = time
            }
            camera.advance(seconds: 0.05)
            let box = camera.pose.project(speaker.box)
            if i > 80 { maxError = max(maxError, abs(box.midX - 0.5)) }
            history.append(box)
        }
        XCTAssertGreaterThan(holds, 300)
        XCTAssertLessThan(maxError, 0.20)
        XCTAssertEqual(camera.lastCommand, .stop)
        XCTAssertEqual(camera.velocity, .stopped)
        print("Virtual 10-minute walk: \(camera.commandCount) packets, \(holds) obscured frames, maximum steady-state horizontal error \(maxError)")
    }

    @MainActor
    func testClosedLoopConvergesFromAllQuadrantsAndStaysStopped() async throws {
        for origin in [person(0.80, 0.69), person(0.22, 0.28), person(0.77, 0.31), person(0.21, 0.71)] {
            let mock = MockCameraController()
            var tracker = TrackingController()
            var stops = 0
            for i in 0..<240 {
                let observed = Person(box: mock.pose.project(origin.box))
                let out = tracker.update(people: [observed], at: Double(i) / 30, settings: settings, zone: StageZone())
                if let command = out.command {
                    if command == .stop { stops += 1 }
                    try mock.send(command)
                }
                mock.advance(seconds: 1 / 30)
                if i > 200 { XCTAssertEqual(mock.velocity, .stopped) }
            }
            let final = Person(box: mock.pose.project(origin.box))
            XCTAssertTrue(settings.deadzone.contains(final.center), "Final center: \(final.center)")
            XCTAssertEqual(mock.lastCommand, .stop)
            XCTAssertEqual(stops, 1)
        }
    }

    func testFaceToBodyFallbackDoesNotJumpAndHeadroomCannotClipTheHead() throws {
        var tracker = TrackingController()
        var tuning = settings
        tuning.smoothing = 0
        tuning.headroom = 0
        let face = Person(box: CGRect(x: 0.46, y: 0.20, width: 0.08, height: 0.12), anchor: .face)
        let bodyHead = Person(box: CGRect(x: 0.44, y: 0.22, width: 0.12, height: 0.16), anchor: .body)
        let first = tracker.update(people: [face], at: 0, settings: tuning, zone: StageZone())
        XCTAssertEqual(try XCTUnwrap(first.target).midY, face.box.midY, accuracy: 0.0001)
        let blended = tracker.update(people: [bodyHead], at: 1.0 / 30, settings: tuning, zone: StageZone())
        let midY = try XCTUnwrap(blended.target).midY
        XCTAssertGreaterThan(midY, face.box.midY)
        XCTAssertLessThan(midY, face.box.midY + 0.03)
        XCTAssertLessThan(abs(midY - bodyHead.box.midY), abs(face.box.midY - bodyHead.box.midY))

        var lifted = TrackingSettings()
        lifted.headroom = 0.25
        lifted.deadzoneY = 0.12
        let tall = CGRect(x: 0.3, y: 0, width: 0.2, height: 0.50)
        let aim = lifted.validated.verticalAim(forTarget: tall)
        XCTAssertEqual(aim - tall.height / 2, TrackingSettings.topClearance, accuracy: 0.0001)
        let normal = Person(visionBox: CGRect(x: 0.44, y: 0.58, width: 0.12, height: 0.20), confidence: 1)
        var untouched = TrackingSettings()
        untouched.headroom = 0.18
        XCTAssertEqual(untouched.validated.verticalAim(forTarget: normal.box), untouched.validated.deadzone.midY, accuracy: 0.0001)
    }
}
