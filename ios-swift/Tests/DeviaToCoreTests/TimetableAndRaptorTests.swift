import Foundation
import XCTest
@testable import DeviaToCore

final class TimetableAndRaptorTests: XCTestCase {
    private func makeDate(year: Int = 2026, month: Int = 12, day: Int = 15, hour: Int = 16, minute: Int = 38) -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 3600)!
        return cal.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    private var cetCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 3600)!
        return cal
    }

    func testServiceDayMaskWeekdayVsSunday() {
        let tuesday = makeDate(year: 2026, month: 12, day: 15) // Tuesday
        let sunday = makeDate(year: 2026, month: 12, day: 20)  // Sunday
        XCTAssertEqual(ServiceDayMask.forDate(tuesday, calendar: cetCalendar), ServiceDayMask.weekday)
        XCTAssertEqual(ServiceDayMask.forDate(sunday, calendar: cetCalendar), ServiceDayMask.sunday)

        let s0 = TimetableStop(index: 0, id: "S0", code: "1", name: "Piazza Statuto", coordinate: GeoCoordinate(latitude: 45.076, longitude: 7.670))
        let s1 = TimetableStop(index: 1, id: "S1", code: "2", name: "Centro", coordinate: GeoCoordinate(latitude: 45.068, longitude: 7.680))

        // Line 67 only runs on Sunday in this fixture!
        let sundayOnlyTrip = TimetableTrip(
            tripId: "t67_sun",
            serviceMask: ServiceDayMask.sunday,
            departureMinutes: [1005, 1020],
            arrivalMinutes: [1005, 1020]
        )
        let p67 = TimetablePattern(
            patternId: "p67",
            routeId: "67",
            shortName: "67",
            directionId: 0,
            headsign: "Moncalieri",
            stopIndices: [0, 1],
            trips: [sundayOnlyTrip]
        )
        let bundle = TimetableBundle(stops: [s0, s1], patterns: [p67], footpaths: [[], []])
        let router = RaptorRouter()

        let weekdayResults = router.plan(from: s0.coordinate, to: s1.coordinate, at: tuesday, timetable: bundle, calendar: cetCalendar)
        let weekdayTransit = weekdayResults.filter { !$0.transitLegs.isEmpty }
        XCTAssertTrue(weekdayTransit.isEmpty, "Sunday-only 67 must NOT appear on Tuesday!")

        let sundayResults = router.plan(from: s0.coordinate, to: s1.coordinate, at: sunday, timetable: bundle, calendar: cetCalendar)
        let sundayTransit = sundayResults.filter { !$0.transitLegs.isEmpty }
        XCTAssertEqual(sundayTransit.count, 1)
        XCTAssertEqual(sundayTransit.first?.transitLegs.first?.line?.shortName, "67")
    }

    func testMetroM1FoundWithin1200mAndMarkedStatic() {
        let origin = GeoCoordinate(latitude: 45.0830, longitude: 7.6480)
        // Metro station ~880m south of origin (> default 650m, < metro 1200m).
        let metroCoord = GeoCoordinate(latitude: 45.0752, longitude: 7.6488)
        let dist = origin.distance(to: metroCoord)
        XCTAssertGreaterThan(dist, 650)
        XCTAssertLessThan(dist, 1200)

        let sMetroStart = TimetableStop(index: 0, id: "M_RI", code: "M1", name: "Rivoli", coordinate: metroCoord, isMetro: true)
        let sMetroEnd = TimetableStop(index: 1, id: "M_PN", code: "M2", name: "Porta Nuova", coordinate: GeoCoordinate(latitude: 45.0620, longitude: 7.6780), isMetro: true)

        let trip = TimetableTrip(tripId: "m1_t1", serviceMask: ServiceDayMask.all, departureMinutes: [1015, 1021], arrivalMinutes: [1015, 1021])
        let pattern = TimetablePattern(
            patternId: "pM1",
            routeId: "M1",
            shortName: "M1",
            routeType: 1,
            directionId: 0,
            headsign: "Bengasi",
            stopIndices: [0, 1],
            trips: [trip]
        )
        let bundle = TimetableBundle(stops: [sMetroStart, sMetroEnd], patterns: [pattern], footpaths: [[], []])
        let results = RaptorRouter().plan(from: origin, to: sMetroEnd.coordinate, at: makeDate(hour: 16, minute: 38), timetable: bundle, calendar: cetCalendar)

        XCTAssertEqual(results.count, 1)
        let metroLeg = results[0].transitLegs.first
        XCTAssertEqual(metroLeg?.line?.shortName, "M1")
        XCTAssertTrue(metroLeg?.isMetroStatic ?? false)
        XCTAssertFalse(metroLeg?.isRealtime ?? true)
    }

    func testDeduplicationRemovesDominatedSameCorridorOptions() {
        let now = makeDate()
        let line67 = TransitLine(routeId: "67", shortName: "67")
        let line14 = TransitLine(routeId: "14", shortName: "14")
        let legA = TripLeg(type: .transit, fromName: "A", toName: "B", line: line67, points: [], distanceMeters: 1000, durationSeconds: 600)
        let legB = TripLeg(type: .transit, fromName: "B", toName: "C", line: line14, points: [], distanceMeters: 1000, durationSeconds: 600)

        let better = TripOption(id: "best", legs: [legA, legB], totalDurationSeconds: 1800, totalWalkMeters: 200, transfers: 1, scoreMinutes: 35, departureTime: now)
        let worse = TripOption(id: "worse", legs: [legA, legB], totalDurationSeconds: 2100, totalWalkMeters: 500, transfers: 1, scoreMinutes: 42, departureTime: now)

        let deduped = RaptorRouter().deduplicateAndSort([worse, better])
        XCTAssertEqual(deduped.count, 1)
        XCTAssertEqual(deduped.first?.id, "best")
    }

    func testMidnightWraparoundMatchesOvernightTrips() {
        // 00:25 on Dec 16 -> matches trip from Dec 15 (weekday) encoded at 24:30 (1470 min).
        let afterMidnight = makeDate(year: 2026, month: 12, day: 16, hour: 0, minute: 25)
        let s0 = TimetableStop(index: 0, id: "N0", code: "1", name: "Porta Nuova", coordinate: GeoCoordinate(latitude: 45.0628, longitude: 7.6789))
        let s1 = TimetableStop(index: 1, id: "N1", code: "2", name: "Lingotto", coordinate: GeoCoordinate(latitude: 45.0360, longitude: 7.6650))

        // Runs only on Tuesday (Dec 15) as 24:30 -> 24:45 (1470 -> 1485), NOT on Wednesday morning 00:30.
        let nightTrip = TimetableTrip(
            tripId: "n_4_tue",
            serviceMask: ServiceDayMask.weekday,
            departureMinutes: [1470, 1485],
            arrivalMinutes: [1470, 1485]
        )
        let p = TimetablePattern(
            patternId: "N4",
            routeId: "N4U",
            shortName: "N4",
            directionId: 0,
            headsign: "Lingotto",
            stopIndices: [0, 1],
            trips: [nightTrip]
        )
        let bundle = TimetableBundle(stops: [s0, s1], patterns: [p], footpaths: [[], []])
        let options = RaptorRouter().plan(from: s0.coordinate, to: s1.coordinate, at: afterMidnight, timetable: bundle, calendar: cetCalendar)

        let transitOpt = options.first { !$0.transitLegs.isEmpty }
        XCTAssertNotNil(transitOpt, "Overnight trip at 24:30 must be found when querying 00:25")
        XCTAssertEqual(transitOpt?.transitLegs.first?.departureTimeLabel, "00:30")
    }

    func testFootpathExpansionNeverChainsDoubleWalk() {
        // S0 -> S1 via bus A (arrives 08:10).
        // Footpath S1 -> S2 (200m, 3 min -> 08:13).
        // Footpath S2 -> S3 (200m, 3 min -> 08:16).
        // Bus B runs from S2 -> S4 and also from S3 -> S4.
        // Without snapshot protection, S1->S2->S3 could chain into a 400m double walk!
        let queryTime = makeDate(hour: 8, minute: 0)
        let s0 = TimetableStop(index: 0, id: "S0", name: "Origin", coordinate: GeoCoordinate(latitude: 45.080, longitude: 7.660))
        let s1 = TimetableStop(index: 1, id: "S1", name: "Hub1", coordinate: GeoCoordinate(latitude: 45.070, longitude: 7.670))
        let s2 = TimetableStop(index: 2, id: "S2", name: "Hub2", coordinate: GeoCoordinate(latitude: 45.0705, longitude: 7.672))
        let s3 = TimetableStop(index: 3, id: "S3", name: "Hub3", coordinate: GeoCoordinate(latitude: 45.0710, longitude: 7.674))
        let s4 = TimetableStop(index: 4, id: "S4", name: "Dest", coordinate: GeoCoordinate(latitude: 45.040, longitude: 7.670))

        let pA = TimetablePattern(
            patternId: "pA",
            routeId: "A",
            shortName: "A",
            directionId: 0,
            headsign: "H1",
            stopIndices: [0, 1],
            trips: [TimetableTrip(tripId: "tA", serviceMask: ServiceDayMask.all, departureMinutes: [485, 490], arrivalMinutes: [485, 490])]
        )
        // Bus B only starts at S3 (cannot be reached without chaining S1->S2->S3)
        let pB = TimetablePattern(
            patternId: "pB",
            routeId: "B",
            shortName: "B",
            directionId: 0,
            headsign: "Dest",
            stopIndices: [3, 4],
            trips: [TimetableTrip(tripId: "tB", serviceMask: ServiceDayMask.all, departureMinutes: [500, 515], arrivalMinutes: [500, 515])]
        )

        let footpaths: [[TimetableFootpath]] = [
            [],
            [TimetableFootpath(toStopIndex: 2, walkSeconds: 180, distanceMeters: 200)],
            [TimetableFootpath(toStopIndex: 3, walkSeconds: 180, distanceMeters: 200)],
            [],
            [],
        ]
        let bundle = TimetableBundle(stops: [s0, s1, s2, s3, s4], patterns: [pA, pB], footpaths: footpaths)
        let options = RaptorRouter().plan(from: s0.coordinate, to: s4.coordinate, at: queryTime, timetable: bundle, calendar: cetCalendar)

        XCTAssertTrue(options.isEmpty, "Footpath must NOT chain S1 -> S2 -> S3 double-walk")
    }

    func testWalkOnlyOptionIncludedForShortTripAndMultiWindowSurfacesAlternatives() {
        let queryTime = makeDate(hour: 8, minute: 0)
        // Origin to dest is ~900m (<= 1800m walk-only threshold).
        let origin = GeoCoordinate(latitude: 45.0700, longitude: 7.6800)
        let dest = GeoCoordinate(latitude: 45.0620, longitude: 7.6800)

        let s0 = TimetableStop(index: 0, id: "W0", name: "Start", coordinate: origin)
        let s1 = TimetableStop(index: 1, id: "W1", name: "End", coordinate: dest)
        let s2 = TimetableStop(index: 2, id: "W2", name: "AltStart", coordinate: GeoCoordinate(latitude: 45.0705, longitude: 7.6805))

        // Fast Line 1 departs at 08:03, arrives 08:07; Alt Line 2 departs at 08:09 (caught by +6 window), arrives 08:13.
        let p1 = TimetablePattern(
            patternId: "p1",
            routeId: "1U",
            shortName: "1",
            directionId: 0,
            headsign: "End",
            stopIndices: [0, 1],
            trips: [TimetableTrip(tripId: "t1", serviceMask: ServiceDayMask.all, departureMinutes: [483, 487], arrivalMinutes: [483, 487])]
        )
        let p2 = TimetablePattern(
            patternId: "p2",
            routeId: "2U",
            shortName: "2",
            directionId: 0,
            headsign: "End",
            stopIndices: [2, 1],
            trips: [TimetableTrip(tripId: "t2", serviceMask: ServiceDayMask.all, departureMinutes: [489, 493], arrivalMinutes: [489, 493])]
        )

        let bundle = TimetableBundle(stops: [s0, s1, s2], patterns: [p1, p2], footpaths: [[], [], []])
        let options = RaptorRouter().plan(from: origin, to: dest, at: queryTime, timetable: bundle, calendar: cetCalendar)

        XCTAssertTrue(options.contains(where: { $0.transitLegs.isEmpty }), "Walk-only option must be preserved")
        let routeKeys = Set(options.compactMap { $0.transitLegs.first?.line?.shortName })
        XCTAssertTrue(routeKeys.contains("1"))
        XCTAssertTrue(routeKeys.contains("2"))
    }

    func testTwoTransferRouteWithFootpathsReconstructsCleanlyAndPopulatesUpcomingDepartures() {
        // Long route (~7 km): Bus A (S0->S1) -> footpath (S1->S2, 120m) -> Metro M1 (S2->S3) -> footpath (S3->S4, 150m) -> Tram C (S4->S5)
        let queryTime = makeDate(hour: 8, minute: 0)
        let s0 = TimetableStop(index: 0, id: "S0", name: "Nord", coordinate: GeoCoordinate(latitude: 45.0900, longitude: 7.6400))
        let s1 = TimetableStop(index: 1, id: "S1", name: "Hub1Bus", coordinate: GeoCoordinate(latitude: 45.0750, longitude: 7.6600))
        let s2 = TimetableStop(index: 2, id: "S2", name: "Hub1Metro", coordinate: GeoCoordinate(latitude: 45.0758, longitude: 7.6610), isMetro: true)
        let s3 = TimetableStop(index: 3, id: "S3", name: "Hub2Metro", coordinate: GeoCoordinate(latitude: 45.0550, longitude: 7.6750), isMetro: true)
        let s4 = TimetableStop(index: 4, id: "S4", name: "Hub2Tram", coordinate: GeoCoordinate(latitude: 45.0542, longitude: 7.6762))
        let s5 = TimetableStop(index: 5, id: "S5", name: "Sud", coordinate: GeoCoordinate(latitude: 45.0350, longitude: 7.6900))

        // Bus A: 08:05->08:15, 08:20->08:30, 08:35->08:45
        let pA = TimetablePattern(
            patternId: "pA",
            routeId: "AU",
            shortName: "A",
            directionId: 0,
            headsign: "Hub1",
            stopIndices: [0, 1],
            trips: [
                TimetableTrip(tripId: "a1", serviceMask: ServiceDayMask.all, departureMinutes: [485, 495], arrivalMinutes: [485, 495]),
                TimetableTrip(tripId: "a2", serviceMask: ServiceDayMask.all, departureMinutes: [500, 510], arrivalMinutes: [500, 510]),
                TimetableTrip(tripId: "a3", serviceMask: ServiceDayMask.all, departureMinutes: [515, 525], arrivalMinutes: [515, 525]),
            ]
        )
        // Metro M1: 08:18->08:26, 08:24->08:32, 08:30->08:38
        let pM1 = TimetablePattern(
            patternId: "pM1",
            routeId: "METROU",
            shortName: "M1",
            routeType: 1,
            directionId: 0,
            headsign: "Bengasi",
            stopIndices: [2, 3],
            trips: [
                TimetableTrip(tripId: "m1", serviceMask: ServiceDayMask.all, departureMinutes: [498, 506], arrivalMinutes: [498, 506]),
                TimetableTrip(tripId: "m2", serviceMask: ServiceDayMask.all, departureMinutes: [504, 512], arrivalMinutes: [504, 512]),
                TimetableTrip(tripId: "m3", serviceMask: ServiceDayMask.all, departureMinutes: [510, 518], arrivalMinutes: [510, 518]),
            ]
        )
        // Tram C: 08:30->08:42, 08:45->08:57
        let pC = TimetablePattern(
            patternId: "pC",
            routeId: "CU",
            shortName: "C",
            routeType: 0,
            directionId: 0,
            headsign: "Sud",
            stopIndices: [4, 5],
            trips: [
                TimetableTrip(tripId: "c1", serviceMask: ServiceDayMask.all, departureMinutes: [510, 522], arrivalMinutes: [510, 522]),
                TimetableTrip(tripId: "c2", serviceMask: ServiceDayMask.all, departureMinutes: [525, 537], arrivalMinutes: [525, 537]),
            ]
        )

        let footpaths: [[TimetableFootpath]] = [
            [],
            [TimetableFootpath(toStopIndex: 2, walkSeconds: 120, distanceMeters: 120)],
            [],
            [TimetableFootpath(toStopIndex: 4, walkSeconds: 120, distanceMeters: 150)],
            [],
            [],
        ]
        let bundle = TimetableBundle(stops: [s0, s1, s2, s3, s4, s5], patterns: [pA, pM1, pC], footpaths: footpaths)
        let options = RaptorRouter().plan(from: s0.coordinate, to: s5.coordinate, at: queryTime, timetable: bundle, calendar: cetCalendar)

        let twoTransfer = options.first { $0.transfers == 2 }
        XCTAssertNotNil(twoTransfer, "RAPTOR must find and reconstruct the 2-transfer route A -> M1 -> C")
        XCTAssertEqual(twoTransfer?.transitLegs.map { $0.line?.shortName }, ["A", "M1", "C"])

        // Each transit leg must carry scheduled upcomingDepartures with isSelected set on the chosen departure
        if let legs = twoTransfer?.transitLegs {
            XCTAssertEqual(legs[0].upcomingDepartures.map(\.timeLabel), ["08:05", "08:20", "08:35"])
            XCTAssertTrue(legs[0].upcomingDepartures.first?.isSelected == true)
            XCTAssertEqual(legs[1].upcomingDepartures.map(\.timeLabel), ["08:18", "08:24", "08:30"])
            XCTAssertTrue(legs[1].upcomingDepartures.first?.isSelected == true)
            XCTAssertEqual(legs[2].upcomingDepartures.map(\.timeLabel), ["08:30", "08:45"])
            XCTAssertTrue(legs[2].upcomingDepartures.first?.isSelected == true)
        }
    }

    func testRealtimeOverlayDelaysTripsSkipsCanceledAndKeepsMetroStatic() {
        let queryTime = makeDate(hour: 8, minute: 0)
        let s0 = TimetableStop(index: 0, id: "S0", name: "Start", coordinate: GeoCoordinate(latitude: 45.070, longitude: 7.680))
        let s1 = TimetableStop(index: 1, id: "S1", name: "End", coordinate: GeoCoordinate(latitude: 45.050, longitude: 7.680))

        let pBus = TimetablePattern(
            patternId: "pBus",
            routeId: "15U",
            shortName: "15",
            directionId: 0,
            headsign: "End",
            stopIndices: [0, 1],
            trips: [
                TimetableTrip(tripId: "t_canceled", serviceMask: ServiceDayMask.all, departureMinutes: [485, 495], arrivalMinutes: [485, 495]),
                TimetableTrip(tripId: "t_delayed", serviceMask: ServiceDayMask.all, departureMinutes: [490, 500], arrivalMinutes: [490, 500]),
            ]
        )

        let overlay = RealtimeDelayOverlay(
            tripDelaysSec: ["t_delayed": 180], // +3 min delay
            stopDelaysByTrip: [:],
            cancelledTripIds: ["t_canceled"]
        )
        let bundle = TimetableBundle(stops: [s0, s1], patterns: [pBus], footpaths: [[], []])
        let options = RaptorRouter().plan(
            from: s0.coordinate,
            to: s1.coordinate,
            at: queryTime,
            timetable: bundle,
            realtime: overlay,
            calendar: cetCalendar
        )

        let busOpt = options.first { !$0.transitLegs.isEmpty }
        XCTAssertNotNil(busOpt)
        let leg = busOpt?.transitLegs.first
        // Canceled 08:05 must be skipped; 08:10 + 3 min delay = 08:13
        XCTAssertEqual(leg?.departureTimeLabel, "08:13")
        XCTAssertTrue(leg?.isRealtime == true)
        XCTAssertEqual(leg?.realtimeDelaySeconds, 180)
    }

    func testArriveByModeRespectsDeadlineAndPrefersLaterDeparture() {
        let deadline = makeDate(hour: 9, minute: 0)
        let s0 = TimetableStop(index: 0, id: "A0", name: "Start", coordinate: GeoCoordinate(latitude: 45.080, longitude: 7.660))
        let s1 = TimetableStop(index: 1, id: "A1", name: "End", coordinate: GeoCoordinate(latitude: 45.050, longitude: 7.660))

        let p = TimetablePattern(
            patternId: "p4",
            routeId: "4U",
            shortName: "4",
            directionId: 0,
            headsign: "End",
            stopIndices: [0, 1],
            trips: [
                TimetableTrip(tripId: "early", serviceMask: ServiceDayMask.all, departureMinutes: [480, 495], arrivalMinutes: [480, 495]),   // 08:00 -> 08:15
                TimetableTrip(tripId: "ideal", serviceMask: ServiceDayMask.all, departureMinutes: [520, 535], arrivalMinutes: [520, 535]),   // 08:40 -> 08:55
                TimetableTrip(tripId: "late", serviceMask: ServiceDayMask.all, departureMinutes: [530, 545], arrivalMinutes: [530, 545]),    // 08:50 -> 09:05 (too late!)
            ]
        )
        let bundle = TimetableBundle(stops: [s0, s1], patterns: [p], footpaths: [[], []])
        let options = RaptorRouter().plan(
            from: s0.coordinate,
            to: s1.coordinate,
            at: deadline,
            timeMode: .arriveBy,
            timetable: bundle,
            calendar: cetCalendar
        )

        let best = options.first { !$0.transitLegs.isEmpty }
        XCTAssertNotNil(best)
        XCTAssertEqual(best?.transitLegs.first?.departureTimeLabel, "08:40")
        if let arr = best?.arrivalTime {
            XCTAssertLessThanOrEqual(arr, deadline)
        }
    }

    func testAvoidDeviationsPenalizesDeviatedLine() {
        let queryTime = makeDate(hour: 8, minute: 0)
        let s0 = TimetableStop(index: 0, id: "D0", name: "Start", coordinate: GeoCoordinate(latitude: 45.080, longitude: 7.660))
        let s1 = TimetableStop(index: 1, id: "D1", name: "End", coordinate: GeoCoordinate(latitude: 45.050, longitude: 7.660))
        let s2 = TimetableStop(index: 2, id: "D2", name: "StartAlt", coordinate: GeoCoordinate(latitude: 45.0804, longitude: 7.6604))

        // Line 10 is slightly faster (10 min) but deviated; Line 11 takes 14 min and is regular.
        let p10 = TimetablePattern(
            patternId: "p10",
            routeId: "10U",
            shortName: "10",
            directionId: 0,
            headsign: "End",
            stopIndices: [0, 1],
            trips: [TimetableTrip(tripId: "t10", serviceMask: ServiceDayMask.all, departureMinutes: [485, 495], arrivalMinutes: [485, 495])]
        )
        let p11 = TimetablePattern(
            patternId: "p11",
            routeId: "11U",
            shortName: "11",
            directionId: 0,
            headsign: "End",
            stopIndices: [2, 1],
            trips: [TimetableTrip(tripId: "t11", serviceMask: ServiceDayMask.all, departureMinutes: [485, 499], arrivalMinutes: [485, 499])]
        )
        let deviations = NetworkDeviationsSummary(byRoute: [
            "10U": RouteDeviationSummary(routeId: "10U", hasActiveDeviation: true, shortReason: "Lavori in corso"),
        ])
        let bundle = TimetableBundle(stops: [s0, s1, s2], patterns: [p10, p11], footpaths: [[], [], []])

        let avoidOptions = RaptorRouter().plan(
            from: s0.coordinate,
            to: s1.coordinate,
            at: queryTime,
            timetable: bundle,
            deviations: deviations,
            avoidDeviations: true,
            calendar: cetCalendar
        )
        XCTAssertEqual(avoidOptions.first?.transitLegs.first?.line?.shortName, "11")
    }

    func testCorridorGroupingMergesEquivalentLines59And59Slash() {
        let queryTime = makeDate(hour: 8, minute: 0)
        let s0 = TimetableStop(index: 0, id: "C0", name: "Start", coordinate: GeoCoordinate(latitude: 45.080, longitude: 7.660))
        let s1 = TimetableStop(index: 1, id: "C1", name: "End", coordinate: GeoCoordinate(latitude: 45.050, longitude: 7.660))

        let p59 = TimetablePattern(
            patternId: "p59",
            routeId: "59U",
            shortName: "59",
            directionId: 0,
            headsign: "End",
            stopIndices: [0, 1],
            trips: [TimetableTrip(tripId: "t59", serviceMask: ServiceDayMask.all, departureMinutes: [485, 495], arrivalMinutes: [485, 495])]
        )
        let p59b = TimetablePattern(
            patternId: "p59b",
            routeId: "59BU",
            shortName: "59/",
            directionId: 0,
            headsign: "End",
            stopIndices: [0, 1],
            trips: [TimetableTrip(tripId: "t59b", serviceMask: ServiceDayMask.all, departureMinutes: [486, 496], arrivalMinutes: [486, 496])]
        )
        let bundle = TimetableBundle(stops: [s0, s1], patterns: [p59, p59b], footpaths: [[], []])
        let options = RaptorRouter().plan(from: s0.coordinate, to: s1.coordinate, at: queryTime, timetable: bundle, calendar: cetCalendar)

        let transitOpt = options.first { !$0.transitLegs.isEmpty }
        XCTAssertEqual(transitOpt?.transitLegs.first?.alternativeLines.count, 2)
        let names = Set(transitOpt?.transitLegs.first?.alternativeLines.map(\.shortName) ?? [])
        XCTAssertEqual(names, Set(["59", "59/"]))
    }

    func testFourteenDayExactCalendarBitmaskFromJSON() throws {
        let json = """
        {
          "v": 1,
          "feed": "20261229",
          "gen": "2026-12-29T08:00:00Z",
          "calStart": "2026-12-29",
          "stops": [
            ["S0", "1", "Start", 45.080, 7.660, 0],
            ["S1", "2", "End", 45.050, 7.660, 0]
          ],
          "patterns": [
            {
              "id": "p68",
              "r": "68U",
              "sn": "68",
              "d": 0,
              "h": "End",
              "s": [0, 1],
              "t": [
                ["t_only_jan1", 1, 485, [0, 10], [0, 10], 8]
              ]
            }
          ],
          "footpaths": [[], []]
        }
        """
        let bundle = try TimetableBundle.fromJSONData(Data(json.utf8), calendar: cetCalendar)
        // Bit 3 (value 8) relative to 2026-12-29 is 2027-01-01 (Friday) — NOT 2026-12-30 (Wednesday, also weekday!)
        let dec30 = makeDate(year: 2026, month: 12, day: 30, hour: 8, minute: 0)
        let jan1 = makeDate(year: 2027, month: 1, day: 1, hour: 8, minute: 0)

        let resDec30 = RaptorRouter().plan(from: bundle.stops[0].coordinate, to: bundle.stops[1].coordinate, at: dec30, timetable: bundle, calendar: cetCalendar)
        XCTAssertTrue(resDec30.filter { !$0.transitLegs.isEmpty }.isEmpty, "Must not run on Dec 30 despite weekday serviceMask")

        let resJan1 = RaptorRouter().plan(from: bundle.stops[0].coordinate, to: bundle.stops[1].coordinate, at: jan1, timetable: bundle, calendar: cetCalendar)
        XCTAssertEqual(resJan1.filter { !$0.transitLegs.isEmpty }.count, 1)
    }

    func testPreferLessWalkingShrinksMetroRadiusAndFavorsNearbyBusOverFarMetro() {
        let queryTime = makeDate(hour: 8, minute: 0)
        let origin = GeoCoordinate(latitude: 45.0830, longitude: 7.6480)
        let dest = GeoCoordinate(latitude: 45.0620, longitude: 7.6780)
        // Metro M1 ~870m south (> 550m preferLessWalking cap, < 1200m default cap).
        let metroCoord = GeoCoordinate(latitude: 45.0752, longitude: 7.6488)
        // Tram 13 right at ~110m from origin.
        let busStopCoord = GeoCoordinate(latitude: 45.0821, longitude: 7.6483)

        let sMetroStart = TimetableStop(index: 0, id: "M_RI", code: "M1", name: "Rivoli", coordinate: metroCoord, isMetro: true)
        let sMetroEnd = TimetableStop(index: 1, id: "M_PN", code: "M2", name: "Porta Nuova", coordinate: dest, isMetro: true)
        let sBusStart = TimetableStop(index: 2, id: "B13_0", code: "245", name: "Piazza Campanella", coordinate: busStopCoord)
        let sBusEnd = TimetableStop(index: 3, id: "B13_1", code: "40", name: "Porta Nuova Bus", coordinate: dest)

        let pM1 = TimetablePattern(
            patternId: "pM1",
            routeId: "METROU",
            shortName: "M1",
            routeType: 1,
            directionId: 0,
            headsign: "Bengasi",
            stopIndices: [0, 1],
            trips: [TimetableTrip(tripId: "m1", serviceMask: ServiceDayMask.all, departureMinutes: [490, 496], arrivalMinutes: [490, 496])]
        )
        let p13 = TimetablePattern(
            patternId: "p13",
            routeId: "13U",
            shortName: "13",
            directionId: 0,
            headsign: "Centro",
            stopIndices: [2, 3],
            trips: [TimetableTrip(tripId: "b13", serviceMask: ServiceDayMask.all, departureMinutes: [485, 502], arrivalMinutes: [485, 502])]
        )
        let bundle = TimetableBundle(stops: [sMetroStart, sMetroEnd, sBusStart, sBusEnd], patterns: [pM1, p13], footpaths: [[], [], [], []])

        let options = RaptorRouter().plan(
            from: origin,
            to: dest,
            at: queryTime,
            timetable: bundle,
            preferLessWalking: true,
            calendar: cetCalendar
        )

        let transitRoutes = options.compactMap { $0.transitLegs.first?.line?.shortName }
        XCTAssertEqual(transitRoutes, ["13"])
    }

    func testParetoPruningRemovesDominatedSlowTwoTransferOption() {
        let now = makeDate(hour: 14, minute: 20)
        let oneXfer = TripOption(
            id: "one-xfer",
            legs: [
                TripLeg(type: .transit, fromName: "A", toName: "B", line: TransitLine(routeId: "13U", shortName: "13"), points: [], distanceMeters: 1500, durationSeconds: 900),
                TripLeg(type: .transit, fromName: "B", toName: "C", line: TransitLine(routeId: "15U", shortName: "15"), points: [], distanceMeters: 1500, durationSeconds: 660),
            ],
            totalDurationSeconds: 26 * 60,
            totalWalkMeters: 250,
            transfers: 1,
            scoreMinutes: 31.8,
            departureTime: now
        )
        let slowTwoXfer = TripOption(
            id: "two-xfer-slow",
            legs: [
                TripLeg(type: .transit, fromName: "A", toName: "X", line: TransitLine(routeId: "16CU", shortName: "16 CS"), points: [], distanceMeters: 800, durationSeconds: 600),
                TripLeg(type: .transit, fromName: "X", toName: "Y", line: TransitLine(routeId: "METROU", shortName: "M1", routeType: 1), points: [], distanceMeters: 1200, durationSeconds: 600),
                TripLeg(type: .transit, fromName: "Y", toName: "C", line: TransitLine(routeId: "10U", shortName: "10"), points: [], distanceMeters: 1200, durationSeconds: 1080),
            ],
            totalDurationSeconds: 38 * 60,
            totalWalkMeters: 340,
            transfers: 2,
            scoreMinutes: 48.4,
            departureTime: now
        )

        let pruned = RaptorRouter().pruneDominatedOptions([slowTwoXfer, oneXfer])
        XCTAssertEqual(pruned.map(\.id), ["one-xfer"])
    }

    func testRustRaptorEngineIsActiveAndParsesGzipTimetable() throws {
        XCTAssertTrue(RustRaptorEngine.version.hasPrefix("deviato-raptor/"))
        let json = """
        {
          "stops": [
            ["S0", "1", "Start", 45.080, 7.660, 0],
            ["S1", "2", "End", 45.050, 7.660, 0]
          ],
          "patterns": [
            {
              "id": "p4",
              "r": "4U",
              "sn": "4",
              "d": 0,
              "h": "End",
              "s": [0, 1],
              "t": [["t4_1", 7, 485, [0, 10], [0, 10]]]
            }
          ],
          "footpaths": [[], []]
        }
        """
        let bundle = try TimetableBundle.fromJSONData(Data(json.utf8), calendar: cetCalendar)
        XCTAssertNotNil(bundle.rustHandle)
        let res = RaptorRouter().plan(
            from: bundle.stops[0].coordinate,
            to: bundle.stops[1].coordinate,
            at: makeDate(hour: 8, minute: 0),
            timetable: bundle,
            calendar: cetCalendar
        )
        XCTAssertEqual(res.first?.transitLegs.first?.line?.shortName, "4")
    }
}
