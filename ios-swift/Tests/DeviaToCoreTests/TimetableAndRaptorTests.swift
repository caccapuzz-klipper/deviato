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

        let s0 = TimetableStop(index: 0, id: "S0", code: "1", name: "Don Bosco", coordinate: GeoCoordinate(latitude: 45.080, longitude: 7.665))
        let s1 = TimetableStop(index: 1, id: "S1", code: "2", name: "Centro", coordinate: GeoCoordinate(latitude: 45.068, longitude: 7.680))

        // Line 67 only runs on Sunday at Don Bosco in this fixture!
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
        XCTAssertTrue(weekdayResults.isEmpty, "Sunday-only 67 must NOT appear on Tuesday!")

        let sundayResults = router.plan(from: s0.coordinate, to: s1.coordinate, at: sunday, timetable: bundle, calendar: cetCalendar)
        XCTAssertEqual(sundayResults.count, 1)
        XCTAssertEqual(sundayResults.first?.transitLegs.first?.line?.shortName, "67")
    }

    func testMetroM1FoundWithin1200mAndMarkedStatic() {
        let origin = GeoCoordinate(latitude: 45.0820, longitude: 7.6650)
        // Metro station ~880m south of origin (> default 650m, < metro 1200m).
        let metroCoord = GeoCoordinate(latitude: 45.0748, longitude: 7.6660)
        let dist = origin.distance(to: metroCoord)
        XCTAssertGreaterThan(dist, 650)
        XCTAssertLessThan(dist, 1200)

        let sMetroStart = TimetableStop(index: 0, id: "M_PA", code: "M1", name: "Principi d'Acaja", coordinate: metroCoord, isMetro: true)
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
}
