import Foundation
import XCTest
@testable import DeviaToCore

private struct MockLiveClient: GTTLiveArrivalsFetching {
    let responses: [String: StopArrivalsResponse]

    func fetchStopArrivals(stopCode: String, stopId: String?) async throws -> StopArrivalsResponse {
        if let r = responses[stopCode] { return r }
        return StopArrivalsResponse(stopCode: stopCode, stopId: stopId, lines: [])
    }
}

final class TransferConnectionVerifierTests: XCTestCase {
    private func at(_ hour: Int, _ minute: Int) -> Date {
        var comps = Calendar.current.dateComponents([.year, .month, .day], from: Date())
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return Calendar.current.date(from: comps)!
    }

    func testPreventsImpossibleTransferLike72To10AtXVIIIDicembre() async {
        // Real scenario from user report:
        // Now = 16:52. Bus 72 departs at 16:57, rides 12 min -> arrives XVIII Dicembre at 17:09.
        // Tram 10 has a departure at 16:59 (IMPOSSIBLE!) and another at 17:14 (+5 min -> COMFORTABLE).
        let now = at(16, 52)
        let stop72 = TransitStop(id: "S72", code: "1001", name: "C.so Regina 191", coordinate: GeoCoordinate(latitude: 45.080, longitude: 7.665))
        let stopXVIII = TransitStop(id: "SXVIII", code: "1002", name: "XVIII Dicembre", coordinate: GeoCoordinate(latitude: 45.072, longitude: 7.667))
        let stopPoli = TransitStop(id: "SPOLI", code: "1003", name: "Politecnico", coordinate: GeoCoordinate(latitude: 45.062, longitude: 7.662))

        let line72 = TransitLine(routeId: "72U", shortName: "72")
        let line10 = TransitLine(routeId: "10U", shortName: "10", routeType: 0)

        let leg1 = TripLeg(
            type: .transit,
            fromName: stop72.name,
            toName: stopXVIII.name,
            fromStop: stop72,
            toStop: stopXVIII,
            line: line72,
            headsign: "Bertola",
            points: [stop72.coordinate, stopXVIII.coordinate],
            distanceMeters: 2500,
            durationSeconds: 12 * 60,
            scheduledDeparture: at(16, 57),
            scheduledArrival: at(17, 09),
            departureTimeLabel: "16:57",
            stopCount: 5
        )
        let leg2 = TripLeg(
            type: .transit,
            fromName: stopXVIII.name,
            toName: stopPoli.name,
            fromStop: stopXVIII,
            toStop: stopPoli,
            line: line10,
            headsign: "Settembrini",
            points: [stopXVIII.coordinate, stopPoli.coordinate],
            distanceMeters: 1500,
            durationSeconds: 8 * 60,
            scheduledDeparture: at(16, 59), // impossible!
            scheduledArrival: at(17, 07),
            departureTimeLabel: "16:59",
            stopCount: 4
        )
        let option = TripOption(
            id: "opt-72-10",
            legs: [leg1, leg2],
            totalDurationSeconds: 15 * 60,
            totalWalkMeters: 0,
            transfers: 1,
            scoreMinutes: 20,
            departureTime: now,
            arrivalTime: at(17, 07)
        )

        let mock = MockLiveClient(responses: [
            "1001": StopArrivalsResponse(stopCode: "1001", lines: [
                LineArrivals(linea: "72", direzione: "BERTOLA", passaggi: [StopArrival(orario: "16:57", isRealtime: true)]),
            ]),
            "1002": StopArrivalsResponse(stopCode: "1002", lines: [
                LineArrivals(linea: "10", direzione: "SETTEMBRINI", passaggi: [
                    StopArrival(orario: "16:59", isRealtime: true),
                    StopArrival(orario: "17:14", isRealtime: true),
                ]),
            ]),
        ])

        let (verified, _) = await TransferConnectionVerifier().verify(option: option, liveClient: mock, now: now)
        let second = verified.transitLegs[1]
        XCTAssertEqual(second.departureTimeLabel, "17:14", "Must skip impossible 16:59 tram and latch onto 17:14!")
        XCTAssertEqual(second.transferCheck?.marginMinutes, 5)
        XCTAssertTrue(second.transferCheck?.isRealtime ?? false)
        // Because planned was 16:59 and matched is 17:14 (+15 min), status is marked .missed/rescheduled!
        XCTAssertEqual(second.transferCheck?.status, .missed)
        XCTAssertGreaterThan(verified.totalMinutes, 25)
    }

    func testMetroM1TransferStaysScheduledOnly() async {
        let now = at(16, 00)
        let stopBus = TransitStop(id: "SB", code: "2001", name: "Start", coordinate: .turinCenter)
        let stopMetro = TransitStop(id: "SM", code: "M10", name: "Porta Nuova", coordinate: .turinCenter)
        let stopEnd = TransitStop(id: "SE", code: "M11", name: "Lingotto", coordinate: .turinCenter)

        let leg1 = TripLeg(
            type: .transit,
            fromName: stopBus.name,
            toName: stopMetro.name,
            fromStop: stopBus,
            toStop: stopMetro,
            line: TransitLine(routeId: "4", shortName: "4"),
            points: [],
            distanceMeters: 1000,
            durationSeconds: 300,
            scheduledDeparture: at(16, 02),
            scheduledArrival: at(16, 07)
        )
        let leg2 = TripLeg(
            type: .transit,
            fromName: stopMetro.name,
            toName: stopEnd.name,
            fromStop: stopMetro,
            toStop: stopEnd,
            line: TransitLine(routeId: "M1", shortName: "M1", routeType: 1),
            points: [],
            distanceMeters: 3000,
            durationSeconds: 600,
            scheduledDeparture: at(16, 11),
            scheduledArrival: at(16, 21),
            departureTimeLabel: "16:11",
            isMetroStatic: true
        )
        let opt = TripOption(id: "opt-m1", legs: [leg1, leg2], totalDurationSeconds: 1260, totalWalkMeters: 0, transfers: 1, scoreMinutes: 25, departureTime: now)
        let mock = MockLiveClient(responses: [
            "2001": StopArrivalsResponse(stopCode: "2001", lines: [
                LineArrivals(linea: "4", direzione: "FALCHERA", passaggi: [StopArrival(orario: "16:02", isRealtime: true)]),
            ]),
        ])

        let (verified, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: now)
        let metroLeg = verified.transitLegs[1]
        XCTAssertEqual(metroLeg.transferCheck?.status, .scheduledOnly)
        XCTAssertFalse(metroLeg.transferCheck?.isRealtime ?? true)
        XCTAssertFalse(metroLeg.isRealtime)
    }

    func testNoUpcomingFirstDepartureRespectsIncludeScheduledTripsFlag() async {
        let now = at(16, 00)
        let stop = TransitStop(id: "S67", code: "3001", name: "Don Bosco", coordinate: .turinCenter)
        let opt = TripOption(
            id: "opt-67",
            legs: [
                TripLeg(type: .transit, fromName: "Don Bosco", toName: "Arbarello", fromStop: stop, line: TransitLine(routeId: "67", shortName: "67"), points: [], distanceMeters: 1200, durationSeconds: 420),
            ],
            totalDurationSeconds: 420,
            totalWalkMeters: 0,
            transfers: 0,
            scoreMinutes: 10,
            departureTime: now
        )
        let mock = MockLiveClient(responses: ["3001": StopArrivalsResponse(stopCode: "3001", lines: [])])

        // With includeScheduledTrips = true (default): kept visible with light +8 min tie-breaker.
        let (verifiedScheduled, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: now, includeScheduledTrips: true)
        XCTAssertTrue(verifiedScheduled.hasNoUpcomingFirstDeparture)
        XCTAssertEqual(verifiedScheduled.scoreMinutes, 18, accuracy: 0.1)

        // With includeScheduledTrips = false: full +40 min penalty applied.
        let (verifiedStrict, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: now, includeScheduledTrips: false)
        XCTAssertTrue(verifiedStrict.hasNoUpcomingFirstDeparture)
        XCTAssertGreaterThanOrEqual(verifiedStrict.scoreMinutes, 50)
    }

    func testRouteNormalizationAndLiveJSONParsing() {
        XCTAssertEqual(RouteKeyNormalizer.normalize("3U"), "3")
        XCTAssertEqual(RouteKeyNormalizer.normalize("72U"), "72")
        XCTAssertEqual(RouteKeyNormalizer.normalize("M1"), "M1")
        XCTAssertEqual(RouteKeyNormalizer.normalize("10N"), "10N")
        XCTAssertTrue(RouteKeyNormalizer.matches("72U", "72"))
        XCTAssertFalse(RouteKeyNormalizer.matches("72", "72B"))

        let json = """
        [
          {
            "Linea": "4",
            "Direzione": "FALCHERA CAP",
            "Avviso": false,
            "PassaggiRT": ["16:55", "17:02"],
            "PassaggiPR": ["16:55", "17:10"]
          }
        ]
        """
        let parsed = GTTLiveClient.parseStopArrivalsJSON(Data(json.utf8), stopCode: "40")
        XCTAssertEqual(parsed.lines.count, 1)
        XCTAssertEqual(parsed.lines[0].passaggi.count, 3)
        XCTAssertTrue(parsed.lines[0].passaggi[0].isRealtime)
        XCTAssertFalse(parsed.lines[0].passaggi[2].isRealtime)
    }
}
