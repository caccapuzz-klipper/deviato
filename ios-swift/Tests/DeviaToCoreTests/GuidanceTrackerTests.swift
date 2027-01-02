import Foundation
import XCTest
@testable import DeviaToCore

final class GuidanceTrackerTests: XCTestCase {
    private func makeSampleOption() -> (TripOption, [TransitStop], [TransitStop]) {
        let stopBoard1 = TransitStop(id: "S1", code: "101", name: "Porta Susa", coordinate: GeoCoordinate(latitude: 45.0720, longitude: 7.6650))
        let stopMid1a = TransitStop(id: "S1A", code: "102", name: "Statuto Nord", coordinate: GeoCoordinate(latitude: 45.0740, longitude: 7.6630))
        let stopMid1b = TransitStop(id: "S1B", code: "103", name: "Piazza Statuto", coordinate: GeoCoordinate(latitude: 45.0755, longitude: 7.6615))
        let stopAlight1 = TransitStop(id: "S2", code: "104", name: "XVIII Dicembre", coordinate: GeoCoordinate(latitude: 45.0770, longitude: 7.6600))
        let stopBoard2 = TransitStop(id: "S3", code: "201", name: "XVIII Dicembre Tram", coordinate: GeoCoordinate(latitude: 45.0775, longitude: 7.6598))
        let stopDest = TransitStop(id: "S4", code: "202", name: "Politecnico", coordinate: GeoCoordinate(latitude: 45.0623, longitude: 7.6624))

        let walk0 = TripLeg(
            id: "walk-0",
            type: .walk,
            fromName: "Origine",
            toName: stopBoard1.name,
            toStop: stopBoard1,
            points: [GeoCoordinate(latitude: 45.0710, longitude: 7.6660), stopBoard1.coordinate],
            distanceMeters: 160,
            durationSeconds: 120
        )
        let depTime = Date().addingTimeInterval(-60)
        let transit1 = TripLeg(
            id: "transit-1",
            type: .transit,
            fromName: stopBoard1.name,
            toName: stopAlight1.name,
            fromStop: stopBoard1,
            toStop: stopAlight1,
            line: TransitLine(routeId: "72U", shortName: "72", routeType: 3),
            directionId: 0,
            headsign: "Nord",
            points: [stopBoard1.coordinate, stopAlight1.coordinate],
            distanceMeters: 700,
            durationSeconds: 300,
            scheduledDeparture: depTime,
            scheduledArrival: depTime.addingTimeInterval(300),
            departureTimeLabel: "10:00",
            stopCount: 3
        )
        let transit2 = TripLeg(
            id: "transit-2",
            type: .transit,
            fromName: stopBoard2.name,
            toName: stopDest.name,
            fromStop: stopBoard2,
            toStop: stopDest,
            line: TransitLine(routeId: "10U", shortName: "10", routeType: 0),
            directionId: 0,
            headsign: "Caio Mario",
            points: [stopBoard2.coordinate, stopDest.coordinate],
            distanceMeters: 1650,
            durationSeconds: 420,
            stopCount: 4
        )

        let option = TripOption(
            id: "guidance-test",
            legs: [walk0, transit1, transit2],
            totalDurationSeconds: 900,
            totalWalkMeters: 160,
            transfers: 1,
            scoreMinutes: 20,
            departureTime: depTime,
            arrivalTime: depTime.addingTimeInterval(900)
        )
        return (option, [stopBoard1, stopMid1a, stopMid1b, stopAlight1], [stopBoard2, stopDest])
    }

    func testAutoAdvancesWalkToTransitCountsStopsAndFiresOneStopBeforeAlert() {
        let (option, stops1, stops2) = makeSampleOption()
        var tracker = GuidanceTracker(option: option, stopsByLegId: [
            "transit-1": stops1,
            "transit-2": stops2,
        ])
        let t0 = Date()

        // Step 0 (walk): mid-walk 90m away -> stays on step 0.
        let sWalkMid = tracker.process(GuidanceLocationFix(
            coordinate: GeoCoordinate(latitude: 45.0714, longitude: 7.6656),
            horizontalAccuracy: 10,
            timestamp: t0
        ))
        XCTAssertEqual(sWalkMid.stepIndex, 0)
        XCTAssertGreaterThan(sWalkMid.remainingWalkMeters ?? 0, 50)

        // Step 0 -> arrives within 45m of stopBoard1 -> auto-advances to transit-1!
        let sWalkArrived = tracker.process(GuidanceLocationFix(
            coordinate: GeoCoordinate(latitude: 45.0721, longitude: 7.6650),
            horizontalAccuracy: 8,
            timestamp: t0.addingTimeInterval(60)
        ))
        XCTAssertEqual(sWalkArrived.stepIndex, 1)
        XCTAssertEqual(sWalkArrived.remainingStops, 3)

        // Moves to stopMid1a -> 2 stops remaining, next = Piazza Statuto.
        let sMid1 = tracker.process(GuidanceLocationFix(
            coordinate: stops1[1].coordinate,
            horizontalAccuracy: 10,
            timestamp: t0.addingTimeInterval(120)
        ))
        XCTAssertEqual(sMid1.remainingStops, 2)
        XCTAssertEqual(sMid1.nextStopName, "Piazza Statuto")
        XCTAssertNil(sMid1.approachingAlightAlert)

        // Reaches stopMid1b (1 stop before alight!) -> fires transfer alert ONCE!
        let sOneBefore = tracker.process(GuidanceLocationFix(
            coordinate: stops1[2].coordinate,
            horizontalAccuracy: 10,
            timestamp: t0.addingTimeInterval(180)
        ))
        XCTAssertEqual(sOneBefore.remainingStops, 1)
        XCTAssertEqual(sOneBefore.approachingAlightAlert?.stopName, "XVIII Dicembre")
        XCTAssertEqual(sOneBefore.approachingAlightAlert?.nextLineName, "10")
        XCTAssertEqual(sOneBefore.approachingAlightAlert?.nextPalinaCode, "201")
        XCTAssertFalse(sOneBefore.approachingAlightAlert?.isFinalDestination ?? true)

        // Duplicate fix at same stop does NOT spam alert again.
        let sDuplicate = tracker.process(GuidanceLocationFix(
            coordinate: stops1[2].coordinate,
            horizontalAccuracy: 10,
            timestamp: t0.addingTimeInterval(190)
        ))
        XCTAssertNil(sDuplicate.approachingAlightAlert)

        // Arrives at stopAlight1 -> auto-advances to transit-2!
        let sAlighted = tracker.process(GuidanceLocationFix(
            coordinate: stops1[3].coordinate,
            horizontalAccuracy: 8,
            timestamp: t0.addingTimeInterval(240)
        ))
        XCTAssertEqual(sAlighted.stepIndex, 2)

        // Approaching final destination Politecnico -> fires final destination alert.
        let sNearDest = tracker.process(GuidanceLocationFix(
            coordinate: GeoCoordinate(latitude: 45.0630, longitude: 7.6624),
            horizontalAccuracy: 10,
            timestamp: t0.addingTimeInterval(400)
        ))
        XCTAssertEqual(sNearDest.approachingAlightAlert?.isFinalDestination, true)
        XCTAssertEqual(sNearDest.approachingAlightAlert?.stopName, "Politecnico")
    }

    func testIgnoresDegradedTunnelAccuracyAndDetectsOffRouteAndMissedBus() {
        let (option, stops1, _) = makeSampleOption()
        var tracker = GuidanceTracker(option: option, stopsByLegId: ["transit-1": stops1])
        let base = Date()

        // Poor accuracy (tunnel / Metro M1: 120m) must NOT advance step or trigger off-route!
        let degraded = tracker.process(GuidanceLocationFix(
            coordinate: GeoCoordinate(latitude: 45.0500, longitude: 7.6900),
            horizontalAccuracy: 120,
            timestamp: base
        ))
        XCTAssertEqual(degraded.stepIndex, 0)
        XCTAssertTrue(degraded.isGPSDegraded)
        XCTAssertFalse(degraded.needsReroute)

        // 2 consecutive off-route (> 180m) accurate fixes trigger reroute!
        let farAway = GeoCoordinate(latitude: 45.0750, longitude: 7.6720) // ~580m off walk leg
        let off1 = tracker.process(GuidanceLocationFix(coordinate: farAway, horizontalAccuracy: 12, timestamp: base.addingTimeInterval(10)))
        XCTAssertFalse(off1.needsReroute)
        let off2 = tracker.process(GuidanceLocationFix(coordinate: farAway, horizontalAccuracy: 12, timestamp: base.addingTimeInterval(20)))
        XCTAssertTrue(off2.needsReroute)

        // Missed bus detection when waiting > 5 min after scheduled departure at boarding stop.
        var transitTracker = GuidanceTracker(option: option, initialStepIndex: 1, stopsByLegId: ["transit-1": stops1])
        let missedDepTime = option.legs[1].scheduledDeparture!.addingTimeInterval(6 * 60)
        let missed = transitTracker.process(GuidanceLocationFix(
            coordinate: stops1[0].coordinate,
            horizontalAccuracy: 10,
            timestamp: missedDepTime
        ))
        XCTAssertTrue(missed.needsReroute)
        XCTAssertTrue(missed.rerouteReason?.contains("persa") ?? false)
    }
}
