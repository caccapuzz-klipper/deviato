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
        let cal = TimeFormatterUtil.turinCalendar
        var comps = cal.dateComponents([.year, .month, .day], from: Date())
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return cal.date(from: comps)!
    }

    func testPreventsImpossibleTransferLike72To10AtXVIIIDicembre() async {
        // Now = 16:52. Bus 72 departs at 16:57, rides 12 min -> arrives XVIII Dicembre at 17:09.
        // Tram 10 has a departure at 16:59 (IMPOSSIBLE!) and another at 17:14 (+5 min -> COMFORTABLE).
        let now = at(16, 52)
        let stop72 = TransitStop(id: "S72", code: "1001", name: "Corso Francia", coordinate: GeoCoordinate(latitude: 45.076, longitude: 7.658))
        let stopXVIII = TransitStop(id: "SXVIII", code: "1002", name: "XVIII Dicembre", coordinate: GeoCoordinate(latitude: 45.072, longitude: 7.667))
        let stopEnd = TransitStop(id: "SPN", code: "1003", name: "Porta Nuova", coordinate: GeoCoordinate(latitude: 45.062, longitude: 7.678))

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
            toName: stopEnd.name,
            fromStop: stopXVIII,
            toStop: stopEnd,
            line: line10,
            headsign: "Settembrini",
            points: [stopXVIII.coordinate, stopEnd.coordinate],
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
        let stop = TransitStop(id: "S67", code: "3001", name: "Piazza Statuto", coordinate: .turinCenter)
        let opt = TripOption(
            id: "opt-67",
            legs: [
                TripLeg(type: .transit, fromName: "Piazza Statuto", toName: "Arbarello", fromStop: stop, line: TransitLine(routeId: "67", shortName: "67"), points: [], distanceMeters: 1200, durationSeconds: 420),
            ],
            totalDurationSeconds: 420,
            totalWalkMeters: 0,
            transfers: 0,
            scoreMinutes: 10,
            departureTime: now
        )
        let mock = MockLiveClient(responses: ["3001": StopArrivalsResponse(stopCode: "3001", lines: [])])

        // With includeScheduledTrips = true (default): strongly penalized (+25 min) so live routes win.
        let (verifiedScheduled, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: now, includeScheduledTrips: true)
        XCTAssertTrue(verifiedScheduled.hasNoUpcomingFirstDeparture)
        XCTAssertEqual(verifiedScheduled.scoreMinutes, 35, accuracy: 0.1)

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
            "PassaggiPR": ["16:55", "17:20"]
          }
        ]
        """
        let parsed = GTTLiveClient.parseStopArrivalsJSON(Data(json.utf8), stopCode: "40", now: at(16, 50), calendar: TimeFormatterUtil.turinCalendar)
        XCTAssertEqual(parsed.lines.count, 1)
        XCTAssertEqual(parsed.lines[0].passaggi.count, 3)
        XCTAssertTrue(parsed.lines[0].passaggi[0].isRealtime)
        XCTAssertFalse(parsed.lines[0].passaggi[2].isRealtime)
    }

    func testOneToOneRTPRMatchingEliminatesAlternatingGhostsAndPastPRAndFixesMidnightRollover() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 3600)!

        // 1) Backward midnight rollover: at 00:05, "23:58" is -7 min (past), NOT +23h53m.
        let afterMidnight = cal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 0, minute: 5))!
        let pastPreMidnight = StopArrival(orario: "23:58", isRealtime: false)
        XCTAssertEqual(pastPreMidnight.minutesFrom(afterMidnight, calendar: cal), -7)

        // 2) Palina 39 L67 scenario at 23:49:50:
        //    RT = [23:51, 00:24], PR = [23:49 (past!), 23:54, 00:28]
        //    23:49 must be dropped as past PR; 23:51 consumes 23:54; 00:24 consumes 00:28.
        let nightNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 23, minute: 49, second: 50))!
        let nightJSON = """
        [
          {
            "Linea": "67",
            "Direzione": "MONCALIERI",
            "PassaggiRT": ["23:51", "00:24"],
            "PassaggiPR": ["23:49", "23:54", "00:28"]
          }
        ]
        """
        let nightParsed = GTTLiveClient.parseStopArrivalsJSON(Data(nightJSON.utf8), stopCode: "39", now: nightNow, calendar: cal)
        XCTAssertEqual(nightParsed.lines.first?.passaggi.map(\.orario), ["23:51", "00:24"])
        XCTAssertEqual(nightParsed.lines.first?.passaggi.map(\.isRealtime), [true, true])

        // 3) Daytime bunching (Palina 40 L68 at 19:41):
        //    RT = [19:44, 19:47, 19:53, 19:59, 20:09]
        //    PR = [19:38 (past!), 19:53, 20:07, 20:19, 20:31]
        //    20:09 consumes 20:07 (delta 2m), 19:53 consumes 19:53, while genuine future 20:19 & 20:31 are preserved!
        let dayNow = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 19, minute: 41))!
        let dayJSON = """
        [
          {
            "Linea": "68",
            "Direzione": "CAFFARO",
            "PassaggiRT": ["19:44", "19:47", "19:53", "19:59", "20:09"],
            "PassaggiPR": ["19:38", "19:53", "20:07", "20:19", "20:31"]
          }
        ]
        """
        let dayParsed = GTTLiveClient.parseStopArrivalsJSON(Data(dayJSON.utf8), stopCode: "40", now: dayNow, calendar: cal)
        XCTAssertEqual(
            dayParsed.lines.first?.passaggi.map(\.orario),
            ["19:44", "19:47", "19:53", "19:59", "20:09", "20:19", "20:31"]
        )
        XCTAssertEqual(
            dayParsed.lines.first?.passaggi.map(\.isRealtime),
            [true, true, true, true, true, false, false]
        )
    }

    func testVerifierUpdatesScoreMinutesWhenLiveWaitIncreasesDuration() async {
        let now = at(16, 00)
        let stopA = TransitStop(id: "SA", code: "4001", name: "Fermata A", coordinate: .turinCenter)
        let stopB = TransitStop(id: "SB", code: "4002", name: "Fermata B", coordinate: .turinCenter)

        // Estimated 10 min total (0 min wait + 10 min ride), score 10.
        // Live says bus passes in 35 min (16:35) -> total becomes 45 min, score MUST jump accordingly.
        let leg = TripLeg(
            type: .transit,
            fromName: stopA.name,
            toName: stopB.name,
            fromStop: stopA,
            toStop: stopB,
            line: TransitLine(routeId: "55U", shortName: "55"),
            points: [],
            distanceMeters: 2000,
            durationSeconds: 600,
            scheduledDeparture: at(16, 00),
            scheduledArrival: at(16, 10)
        )
        let opt = TripOption(
            id: "opt-55",
            legs: [leg],
            totalDurationSeconds: 600,
            totalWalkMeters: 0,
            transfers: 0,
            scoreMinutes: 10.0,
            departureTime: now,
            arrivalTime: at(16, 10)
        )
        let mock = MockLiveClient(responses: [
            "4001": StopArrivalsResponse(stopCode: "4001", lines: [
                LineArrivals(linea: "55", direzione: "CENTRO", passaggi: [StopArrival(orario: "16:35", isRealtime: true)]),
            ]),
        ])

        let (verified, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: now)
        XCTAssertEqual(verified.totalDurationSeconds, 45 * 60)
        XCTAssertGreaterThanOrEqual(verified.scoreMinutes, 44.0)
    }

    func testPhase2CursorNeverMovesBackwardsWhenLeg1IsDelayedAndLeg2HasNoLiveMatch() async {
        let now = at(16, 00)
        let s1 = TransitStop(id: "S1", code: "5001", name: "Origine", coordinate: .turinCenter)
        let s2 = TransitStop(id: "S2", code: "5002", name: "Cambio", coordinate: .turinCenter)
        let s3 = TransitStop(id: "S3", code: "5003", name: "Dest", coordinate: .turinCenter)

        let leg1 = TripLeg(
            type: .transit,
            fromName: s1.name,
            toName: s2.name,
            fromStop: s1,
            toStop: s2,
            line: TransitLine(routeId: "4U", shortName: "4"),
            points: [],
            distanceMeters: 2000,
            durationSeconds: 600,
            scheduledDeparture: at(16, 02),
            scheduledArrival: at(16, 12)
        )
        // Leg 2 originally scheduled 16:15 -> 16:25, but leg 1 actually leaves at 16:30 -> arrives 16:40!
        let leg2 = TripLeg(
            type: .transit,
            fromName: s2.name,
            toName: s3.name,
            fromStop: s2,
            toStop: s3,
            line: TransitLine(routeId: "68U", shortName: "68"),
            points: [],
            distanceMeters: 2000,
            durationSeconds: 600,
            scheduledDeparture: at(16, 15),
            scheduledArrival: at(16, 25)
        )
        let opt = TripOption(
            id: "opt-fwd",
            legs: [leg1, leg2],
            totalDurationSeconds: 1500,
            totalWalkMeters: 0,
            transfers: 1,
            scoreMinutes: 29,
            departureTime: now,
            arrivalTime: at(16, 25)
        )
        let mock = MockLiveClient(responses: [
            "5001": StopArrivalsResponse(stopCode: "5001", lines: [
                LineArrivals(linea: "4", direzione: "DROSSO", passaggi: [StopArrival(orario: "16:30", isRealtime: true)]),
            ]),
            "5002": StopArrivalsResponse(stopCode: "5002", lines: []),
        ])

        let (verified, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: now)
        // Leg 1 arrives at 16:40, leg 2 has 10 min duration -> arrival must be >= 16:50 (50 min after 16:00).
        XCTAssertGreaterThanOrEqual(verified.totalDurationSeconds, 50 * 60)
        XCTAssertGreaterThanOrEqual(verified.arrivalTime ?? .distantPast, at(16, 50))
    }

    func testStopArrivalParsesLetterSuffixAndSortsAcrossMidnightChronologically() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 3600)!
        let ref = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 23, minute: 50))!

        let suffixed = StopArrival(orario: "18:12D", isRealtime: false)
        let refAfternoon = cal.date(from: DateComponents(year: 2026, month: 12, day: 29, hour: 17, minute: 40))!
        let parsedDate = suffixed.date(relativeTo: refAfternoon, calendar: cal)
        XCTAssertNotNil(parsedDate)
        XCTAssertEqual(cal.component(.hour, from: parsedDate!), 18)
        XCTAssertEqual(cal.component(.minute, from: parsedDate!), 12)

        let json = """
        [
          {
            "Linea": "4",
            "Direzione": "FALCHERA",
            "Passaggi": "00:05;23:55;00:15D;"
          }
        ]
        """
        let response = GTTLiveClient.parseStopArrivalsJSON(Data(json.utf8), stopCode: "40", now: ref, calendar: cal)
        let times = response.lines.first?.passaggi.map(\.orario) ?? []
        XCTAssertEqual(times, ["23:55", "00:05", "00:15D"])
    }

    func testVerifierPopulatesMixedLiveAndScheduledUpcomingDeparturesAcrossTwoTransfers() async {
        let now = at(16, 00)
        let s1 = TransitStop(id: "S1", code: "6001", name: "Stop 1", coordinate: .turinCenter)
        let s2 = TransitStop(id: "S2", code: "6002", name: "Stop 2", coordinate: .turinCenter)
        let s3 = TransitStop(id: "S3", code: "6003", name: "Stop 3", coordinate: .turinCenter)
        let s4 = TransitStop(id: "S4", code: "6004", name: "Stop 4", coordinate: .turinCenter)

        let leg1 = TripLeg(
            type: .transit,
            fromName: s1.name,
            toName: s2.name,
            fromStop: s1,
            toStop: s2,
            line: TransitLine(routeId: "15U", shortName: "15", routeType: 0),
            points: [],
            distanceMeters: 1500,
            durationSeconds: 300,
            scheduledDeparture: at(16, 04),
            scheduledArrival: at(16, 09),
            upcomingDepartures: [
                UpcomingDeparture(timeLabel: "16:04", departureDate: at(16, 04), isRealtime: false, isSelected: true),
                UpcomingDeparture(timeLabel: "16:40", departureDate: at(16, 40), isRealtime: false, isSelected: false),
            ]
        )
        let leg2 = TripLeg(
            type: .transit,
            fromName: s2.name,
            toName: s3.name,
            fromStop: s2,
            toStop: s3,
            line: TransitLine(routeId: "4U", shortName: "4", routeType: 0),
            points: [],
            distanceMeters: 2000,
            durationSeconds: 420,
            scheduledDeparture: at(16, 13),
            scheduledArrival: at(16, 20)
        )
        let leg3 = TripLeg(
            type: .transit,
            fromName: s3.name,
            toName: s4.name,
            fromStop: s3,
            toStop: s4,
            line: TransitLine(routeId: "68U", shortName: "68"),
            points: [],
            distanceMeters: 1500,
            durationSeconds: 360,
            scheduledDeparture: at(16, 25),
            scheduledArrival: at(16, 31)
        )
        let opt = TripOption(
            id: "opt-2xfer-live",
            legs: [leg1, leg2, leg3],
            totalDurationSeconds: 1860,
            totalWalkMeters: 0,
            transfers: 2,
            scoreMinutes: 39,
            departureTime: now,
            arrivalTime: at(16, 31)
        )

        let mock = MockLiveClient(responses: [
            "6001": StopArrivalsResponse(stopCode: "6001", lines: [
                LineArrivals(linea: "15", direzione: "CORBINO", passaggi: [
                    StopArrival(orario: "16:05", isRealtime: true),
                    StopArrival(orario: "16:17", isRealtime: true),
                    StopArrival(orario: "16:28", isRealtime: false),
                ]),
            ]),
            "6002": StopArrivalsResponse(stopCode: "6002", lines: [
                LineArrivals(linea: "4", direzione: "DROSSO", passaggi: [
                    StopArrival(orario: "16:14", isRealtime: true),
                    StopArrival(orario: "16:24", isRealtime: false),
                ]),
            ]),
            "6003": StopArrivalsResponse(stopCode: "6003", lines: [
                LineArrivals(linea: "68", direzione: "CAFFARO", passaggi: [
                    StopArrival(orario: "16:26", isRealtime: true),
                    StopArrival(orario: "16:38", isRealtime: false),
                ]),
            ]),
        ])

        let (verified, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: now)
        let tLegs = verified.transitLegs
        XCTAssertEqual(tLegs.count, 3)

        // Leg 1: 16:05 (RT) replaces 16:04 GTFS slot via 1-to-1 fuzzy merge, keeping 16:40 genuine scheduled
        XCTAssertEqual(tLegs[0].upcomingDepartures.map(\.timeLabel), ["16:05", "16:17", "16:28", "16:40"])
        XCTAssertEqual(tLegs[0].upcomingDepartures.map(\.isRealtime), [true, true, false, false])
        XCTAssertTrue(tLegs[0].upcomingDepartures[0].isSelected) // 16:05 selected

        // Leg 2 (1st transfer)
        XCTAssertEqual(tLegs[1].upcomingDepartures.map(\.timeLabel), ["16:14", "16:24"])
        XCTAssertEqual(tLegs[1].upcomingDepartures.map(\.isRealtime), [true, false])
        XCTAssertTrue(tLegs[1].upcomingDepartures[0].isSelected)

        // Leg 3 (2nd transfer)
        XCTAssertEqual(tLegs[2].upcomingDepartures.map(\.timeLabel), ["16:26", "16:38"])
        XCTAssertEqual(tLegs[2].upcomingDepartures.map(\.isRealtime), [true, false])
        XCTAssertTrue(tLegs[2].upcomingDepartures[0].isSelected)
    }

    func testPhase2NoLiveMatchUpdatesLegScheduledDepartureAfterLeg1ArrivalAndExcludesWaitFromRideMinutes() async {
        // Leg 1 departs at 16:20 (live, 20 min wait), rides 10 min -> arrives at 16:30.
        // Leg 2 was originally scheduled 16:05 -> 16:13 (8 min ride), and has no live arrivals at transfer stop.
        // Verifier must update Leg 2 scheduledDeparture to >= 16:32 (16:30 + 2 min buffer) and keep rideMinutes == 8.
        let now = at(16, 00)
        let s1 = TransitStop(id: "S1", code: "7001", name: "Start", coordinate: .turinCenter)
        let s2 = TransitStop(id: "S2", code: "7002", name: "Transfer", coordinate: .turinCenter)
        let s3 = TransitStop(id: "S3", code: "7003", name: "End", coordinate: .turinCenter)

        let leg1 = TripLeg(
            type: .transit,
            fromName: s1.name,
            toName: s2.name,
            fromStop: s1,
            toStop: s2,
            line: TransitLine(routeId: "4U", shortName: "4"),
            points: [],
            distanceMeters: 2000,
            durationSeconds: 600,
            scheduledDeparture: at(16, 02),
            scheduledArrival: at(16, 12)
        )
        let leg2 = TripLeg(
            type: .transit,
            fromName: s2.name,
            toName: s3.name,
            fromStop: s2,
            toStop: s3,
            line: TransitLine(routeId: "15U", shortName: "15"),
            points: [],
            distanceMeters: 1600,
            durationSeconds: 480,
            scheduledDeparture: at(16, 05),
            scheduledArrival: at(16, 13)
        )
        let opt = TripOption(
            id: "opt-sync",
            legs: [leg1, leg2],
            totalDurationSeconds: 1080,
            totalWalkMeters: 0,
            transfers: 1,
            scoreMinutes: 20,
            departureTime: now,
            arrivalTime: at(16, 13)
        )
        let mock = MockLiveClient(responses: [
            "7001": StopArrivalsResponse(stopCode: "7001", lines: [
                LineArrivals(linea: "4", direzione: "DROSSO", passaggi: [StopArrival(orario: "16:20", isRealtime: true)]),
            ]),
            "7002": StopArrivalsResponse(stopCode: "7002", lines: []),
        ])

        let (verified, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: now)
        let v1 = verified.transitLegs[0]
        let v2 = verified.transitLegs[1]

        // Leg 1 has 20 min wait + 10 min ride -> durationMinutes == 30, rideMinutes == 10!
        XCTAssertEqual(v1.durationMinutes, 30)
        XCTAssertEqual(v1.rideMinutes, 10)

        // Leg 2 scheduledDeparture must be >= 16:32 (not stale 16:05!)
        XCTAssertGreaterThanOrEqual(v2.scheduledDeparture ?? .distantPast, at(16, 32))
        XCTAssertGreaterThanOrEqual(v2.scheduledArrival ?? .distantPast, at(16, 40))
        XCTAssertEqual(v2.rideMinutes, 8)

        // Direction compatibility also checks short direction (`direzioneBreve`)
        XCTAssertTrue(RouteKeyNormalizer.isDirectionCompatible(
            arrivalDirection: "GRUGLIASCO, STAZIONE",
            arrivalShortDirection: "NAPOLI CAP",
            expectedHeadsign: "Napoli"
        ))
    }

    func testVerifierCatchesEarlierLiveBusWhenRaptorTightenedDepartureTime() async {
        // User queries at 16:00 with a 2-min walk (120s) to the stop.
        // RAPTOR matched a scheduled 16:12 bus and tightened departureTime to 16:10.
        // A live bus actually arrives at 16:04 (reachable by leaving at 16:02!).
        let now = at(16, 00)
        let stopA = TransitStop(id: "SA", code: "8001", name: "Via Po", coordinate: .turinCenter)
        let stopB = TransitStop(id: "SB", code: "8002", name: "Piazza Vittorio", coordinate: .turinCenter)

        let walkLeg = TripLeg(
            type: .walk,
            fromName: "Origine",
            toName: stopA.name,
            toStop: stopA,
            points: [.turinCenter, stopA.coordinate],
            distanceMeters: 150,
            durationSeconds: 120
        )
        let transitLeg = TripLeg(
            type: .transit,
            fromName: stopA.name,
            toName: stopB.name,
            fromStop: stopA,
            toStop: stopB,
            line: TransitLine(routeId: "15U", shortName: "15", routeType: 0),
            points: [],
            distanceMeters: 1500,
            durationSeconds: 600,
            scheduledDeparture: at(16, 12),
            scheduledArrival: at(16, 22),
            departureTimeLabel: "16:12"
        )
        let opt = TripOption(
            id: "opt-tightened",
            legs: [walkLeg, transitLeg],
            totalDurationSeconds: 720,
            totalWalkMeters: 150,
            transfers: 0,
            scoreMinutes: 14,
            departureTime: at(16, 10),
            arrivalTime: at(16, 22)
        )
        let mock = MockLiveClient(responses: [
            "8001": StopArrivalsResponse(stopCode: "8001", lines: [
                LineArrivals(linea: "15", direzione: "SASSI", passaggi: [
                    StopArrival(orario: "16:04", isRealtime: true),
                    StopArrival(orario: "16:12", isRealtime: false),
                ]),
            ]),
        ])

        let (verified, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: now)
        XCTAssertEqual(verified.transitLegs.first?.departureTimeLabel, "16:04")
        XCTAssertTrue(verified.transitLegs.first?.isRealtime ?? false)
        XCTAssertEqual(verified.departureTime, at(16, 02))
        XCTAssertEqual(verified.arrivalTime, at(16, 14))
        // Earlier live bus removes wait-from-query penalty so score improves!
        XCTAssertLessThan(verified.scoreMinutes, opt.scoreMinutes)
    }

    func testVerifierUsesTurinCalendarRegardlessOfDeviceTimezone() async {
        // Explicit Europe/Rome 15:00 instant (14:00 UTC in winter): GTT palina returns "15:06".
        var romeCal = Calendar(identifier: .gregorian)
        romeCal.timeZone = TimeZone(identifier: "Europe/Rome")!
        let refRome = romeCal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 15, minute: 0))!
        let expectedDep = romeCal.date(from: DateComponents(year: 2026, month: 12, day: 30, hour: 15, minute: 6))!

        let stopA = TransitStop(id: "SA", code: "40", name: "Porta Nuova", coordinate: .turinCenter)
        let stopB = TransitStop(id: "SB", code: "41", name: "Piazza Castello", coordinate: .turinCenter)
        let leg = TripLeg(
            type: .transit,
            fromName: stopA.name,
            toName: stopB.name,
            fromStop: stopA,
            toStop: stopB,
            line: TransitLine(routeId: "4U", shortName: "4", routeType: 0),
            points: [],
            distanceMeters: 1200,
            durationSeconds: 600,
            scheduledDeparture: expectedDep,
            scheduledArrival: expectedDep.addingTimeInterval(600),
            departureTimeLabel: "15:06"
        )
        let opt = TripOption(
            id: "tz-check",
            legs: [leg],
            totalDurationSeconds: 960,
            totalWalkMeters: 0,
            transfers: 0,
            scoreMinutes: 16,
            departureTime: refRome,
            arrivalTime: expectedDep.addingTimeInterval(600)
        )
        let mock = MockLiveClient(responses: [
            "40": StopArrivalsResponse(stopCode: "40", lines: [
                LineArrivals(linea: "4", direzione: "FALCHERA", passaggi: [
                    StopArrival(orario: "15:06", isRealtime: true),
                ]),
            ]),
        ])

        // Default calendar on verify() must be Europe/Rome, matching "15:06" even on UTC runners.
        let (verified, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: refRome)
        XCTAssertEqual(verified.transitLegs.first?.departureTimeLabel, "15:06")
        XCTAssertTrue(verified.transitLegs.first?.isRealtime ?? false)
        XCTAssertEqual(verified.transitLegs.first?.scheduledDeparture, expectedDep)
    }

    func testVerifierPicksEarlierLiveCorridorAlternativeLike72SlashIn4MinInsteadOf72In19Min() async {
        // Now = 11:44, walk = 2 min (120s) -> reaches stop at 11:46.
        // RAPTOR grouped corridor [72, 72/] with representative `72` departing at 12:04.
        // Live palina feed has `72/` departing in 5 min at 11:49 and `72` departing in 20 min at 12:04.
        let now = at(11, 44)
        let stopA = TransitStop(id: "SA", code: "4010", name: "Piazza Repubblica", coordinate: .turinCenter)
        let stopB = TransitStop(id: "SB", code: "4011", name: "Piazza Statuto", coordinate: .turinCenter)
        let line72 = TransitLine(routeId: "72U", shortName: "72")
        let line72Slash = TransitLine(routeId: "72BU", shortName: "72/")

        let walkLeg = TripLeg(
            type: .walk,
            fromName: "Origine",
            toName: stopA.name,
            toStop: stopA,
            points: [.turinCenter, stopA.coordinate],
            distanceMeters: 140,
            durationSeconds: 120
        )
        let transitLeg = TripLeg(
            type: .transit,
            fromName: stopA.name,
            toName: stopB.name,
            fromStop: stopA,
            toStop: stopB,
            line: line72,
            alternativeLines: [line72, line72Slash],
            headsign: "Porta Susa, Corso Bolzano",
            points: [stopA.coordinate, stopB.coordinate],
            distanceMeters: 1800,
            durationSeconds: 360,
            scheduledDeparture: at(12, 04),
            scheduledArrival: at(12, 10),
            departureTimeLabel: "12:04"
        )
        let opt = TripOption(
            id: "opt-corridor-72",
            legs: [walkLeg, transitLeg],
            totalDurationSeconds: 480,
            totalWalkMeters: 140,
            transfers: 0,
            scoreMinutes: 20,
            departureTime: at(12, 02),
            arrivalTime: at(12, 10)
        )
        let mock = MockLiveClient(responses: [
            "4010": StopArrivalsResponse(stopCode: "4010", lines: [
                LineArrivals(linea: "72/", direzione: "PORTA SUSA, CORSO BOLZANO", passaggi: [
                    StopArrival(orario: "11:49", isRealtime: true),
                ]),
                LineArrivals(linea: "72", direzione: "PORTA SUSA, CORSO BOLZANO", passaggi: [
                    StopArrival(orario: "12:04", isRealtime: true),
                ]),
            ]),
        ])

        let (verified, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: now)
        let firstTransit = verified.transitLegs.first
        XCTAssertEqual(firstTransit?.departureTimeLabel, "11:49")
        XCTAssertEqual(firstTransit?.line?.shortName, "72/")
        XCTAssertTrue(firstTransit?.isRealtime ?? false)
        XCTAssertEqual(verified.departureTime, at(11, 47))
        XCTAssertEqual(verified.arrivalTime, at(11, 55))
    }

    func testVerifierPreservesWaitPenaltyAndFiltersEarlierGhostScheduledDepartures() async {
        // Now = 11:44, walk = 2 min (120s).
        // RAPTOR scheduled departure was 11:50 (departureTime 11:48), with existing scheduled entries [11:50, 11:52, 11:55, 12:04].
        // Live palina only returns `12:04` (earlier buses already passed or unscheduled).
        // Verifier keeps startTime at 11:48 (so extra wait time penalizes totalDurationSeconds & scoreMinutes) AND omits earlier ghost 11:50/11:52/11:55 from upcomingDepartures.
        let now = at(11, 44)
        let stopA = TransitStop(id: "SA", code: "4020", name: "Corso Tassoni", coordinate: .turinCenter)
        let stopB = TransitStop(id: "SB", code: "4021", name: "Statuto Nord", coordinate: .turinCenter)
        let line72 = TransitLine(routeId: "72U", shortName: "72")

        let walkLeg = TripLeg(
            type: .walk,
            fromName: "Origine",
            toName: stopA.name,
            toStop: stopA,
            points: [.turinCenter, stopA.coordinate],
            distanceMeters: 140,
            durationSeconds: 120
        )
        let existingUpcoming = [
            UpcomingDeparture(timeLabel: "11:50", departureDate: at(11, 50), isRealtime: false, isSelected: true),
            UpcomingDeparture(timeLabel: "11:52", departureDate: at(11, 52), isRealtime: false, isSelected: false),
            UpcomingDeparture(timeLabel: "11:55", departureDate: at(11, 55), isRealtime: false, isSelected: false),
            UpcomingDeparture(timeLabel: "12:04", departureDate: at(12, 04), isRealtime: false, isSelected: false),
            UpcomingDeparture(timeLabel: "12:12", departureDate: at(12, 12), isRealtime: false, isSelected: false),
        ]
        let transitLeg = TripLeg(
            type: .transit,
            fromName: stopA.name,
            toName: stopB.name,
            fromStop: stopA,
            toStop: stopB,
            line: line72,
            headsign: "Porta Susa",
            points: [stopA.coordinate, stopB.coordinate],
            distanceMeters: 1500,
            durationSeconds: 480,
            waitSeconds: 0,
            scheduledDeparture: at(11, 50),
            scheduledArrival: at(11, 56),
            departureTimeLabel: "11:50",
            upcomingDepartures: existingUpcoming
        )
        let opt = TripOption(
            id: "opt-forward-wait",
            legs: [walkLeg, transitLeg],
            totalDurationSeconds: 480,
            totalWalkMeters: 140,
            transfers: 0,
            scoreMinutes: 12,
            departureTime: at(11, 48),
            arrivalTime: at(11, 56)
        )
        let mock = MockLiveClient(responses: [
            "4020": StopArrivalsResponse(stopCode: "4020", lines: [
                LineArrivals(linea: "72", direzione: "PORTA SUSA", passaggi: [
                    StopArrival(orario: "12:04", isRealtime: true),
                    StopArrival(orario: "12:15", isRealtime: false),
                ]),
            ]),
        ])

        let (verified, _) = await TransferConnectionVerifier().verify(option: opt, liveClient: mock, now: now)
        XCTAssertEqual(verified.departureTime, at(11, 48))
        XCTAssertEqual(verified.arrivalTime, at(12, 10))
        XCTAssertEqual(verified.totalDurationSeconds, 22 * 60)
        XCTAssertGreaterThan(verified.scoreMinutes, opt.scoreMinutes)
        XCTAssertEqual(verified.transitLegs.first?.departureTimeLabel, "12:04")
        let labels = verified.transitLegs.first?.upcomingDepartures.map(\.timeLabel) ?? []
        XCTAssertFalse(labels.contains("11:50"))
        XCTAssertFalse(labels.contains("11:52"))
        XCTAssertFalse(labels.contains("11:55"))
        XCTAssertTrue(labels.contains("12:04"))
    }

    func testVerifierPrefersLiveWithin15MinOverEarlierScheduledGhostAndRanksLiveAboveScheduled() async {
        let now = at(16, 00)
        let stopA = TransitStop(id: "SA", code: "4030", name: "Corso Regina", coordinate: .turinCenter)
        let stopB = TransitStop(id: "SB", code: "4031", name: "Porta Susa", coordinate: .turinCenter)
        let stopM = TransitStop(id: "SM", code: "M1", name: "Metro Porta Susa", coordinate: .turinCenter)

        // Ghost scheduled bus at 16:02 vs genuine live bus at 16:06 (delta 4m <= 15m): must pick 16:06 Live!
        let liveLeg = TripLeg(
            type: .transit,
            fromName: stopA.name,
            toName: stopB.name,
            fromStop: stopA,
            toStop: stopB,
            line: TransitLine(routeId: "72U", shortName: "72"),
            points: [],
            distanceMeters: 1500,
            durationSeconds: 360,
            scheduledDeparture: at(16, 02),
            scheduledArrival: at(16, 08)
        )
        let liveOpt = TripOption(
            id: "opt-live",
            legs: [liveLeg],
            totalDurationSeconds: 480,
            totalWalkMeters: 0,
            transfers: 0,
            scoreMinutes: 14,
            departureTime: now,
            arrivalTime: at(16, 08)
        )
        let schedOpt = TripOption(
            id: "opt-sched",
            legs: [
                TripLeg(
                    type: .transit,
                    fromName: stopA.name,
                    toName: stopB.name,
                    fromStop: stopA,
                    toStop: stopB,
                    line: TransitLine(routeId: "67U", shortName: "67"),
                    points: [],
                    distanceMeters: 1500,
                    durationSeconds: 360,
                    scheduledDeparture: at(16, 01),
                    scheduledArrival: at(16, 07)
                ),
            ],
            totalDurationSeconds: 420,
            totalWalkMeters: 0,
            transfers: 0,
            scoreMinutes: 8,
            departureTime: now,
            arrivalTime: at(16, 07)
        )
        let metroOpt = TripOption(
            id: "opt-metro",
            legs: [
                TripLeg(
                    type: .transit,
                    fromName: stopM.name,
                    toName: stopB.name,
                    fromStop: stopM,
                    toStop: stopB,
                    line: TransitLine(routeId: "METROU", shortName: "M1", routeType: 1),
                    points: [],
                    distanceMeters: 2000,
                    durationSeconds: 360,
                    scheduledDeparture: at(16, 04),
                    scheduledArrival: at(16, 10),
                    isMetroStatic: true
                ),
            ],
            totalDurationSeconds: 600,
            totalWalkMeters: 0,
            transfers: 0,
            scoreMinutes: 12,
            departureTime: now,
            arrivalTime: at(16, 10)
        )

        let mock = MockLiveClient(responses: [
            "4030": StopArrivalsResponse(stopCode: "4030", lines: [
                LineArrivals(linea: "72", direzione: "CENTRO", passaggi: [
                    StopArrival(orario: "16:02", isRealtime: false),
                    StopArrival(orario: "16:06", isRealtime: true),
                ]),
                LineArrivals(linea: "67", direzione: "CENTRO", passaggi: [
                    StopArrival(orario: "16:01", isRealtime: false),
                ]),
            ]),
        ])

        let (vLive, _) = await TransferConnectionVerifier().verify(option: liveOpt, liveClient: mock, now: now)
        let (vSched, _) = await TransferConnectionVerifier().verify(option: schedOpt, liveClient: mock, now: now)
        let (vMetro, _) = await TransferConnectionVerifier().verify(option: metroOpt, liveClient: mock, now: now)

        XCTAssertEqual(vLive.transitLegs.first?.departureTimeLabel, "16:06")
        XCTAssertTrue(vLive.transitLegs.first?.isRealtime ?? false)
        XCTAssertLessThan(vLive.scoreMinutes, vSched.scoreMinutes, "Live 72 must outrank scheduled-only 67")
        XCTAssertLessThan(vMetro.scoreMinutes, vSched.scoreMinutes, "Static Metro M1 must stay competitive ahead of un-tracked scheduled bus")
    }
}
