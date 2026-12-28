import Foundation
import XCTest
@testable import DeviaToCore

final class StopServiceStatusTests: XCTestCase {
    func testStopServiceStatusPrioritizesSuspendedOverDeviated() {
        let summary = NetworkDeviationsSummary(
            byRoute: [
                "4U": RouteDeviationSummary(
                    routeId: "4U",
                    hasActiveDeviation: true,
                    suspendedStopIds: ["stop-1"],
                    skippedStopIds: []
                ),
                "15U": RouteDeviationSummary(
                    routeId: "15U",
                    hasActiveDeviation: true,
                    suspendedStopIds: [],
                    skippedStopIds: ["stop-other"]
                ),
                "55U": RouteDeviationSummary(
                    routeId: "55U",
                    hasActiveDeviation: false
                ),
            ]
        )

        // stop-1 is suspended on 4U and only line-deviated on 15U -> suspended wins.
        let statusSuspended = summary.stopServiceStatus(
            stopId: "stop-1",
            servingRouteIds: ["15U", "4U", "55U"]
        )
        XCTAssertEqual(statusSuspended, .suspended(lines: ["4"]))
        XCTAssertTrue(statusSuspended.isAlert)

        // stop-2 is not blocked on 15U, but 15U has an active deviation -> lineDeviated.
        let statusDeviated = summary.stopServiceStatus(
            stopId: "stop-2",
            servingRouteIds: ["15", "55U"]
        )
        XCTAssertEqual(statusDeviated, .lineDeviated(lines: ["15"]))
        XCTAssertTrue(statusDeviated.isAlert)

        // stop-3 only served by regular 55U -> regular.
        let statusRegular = summary.stopServiceStatus(
            stopId: "stop-3",
            servingRouteIds: ["55U"]
        )
        XCTAssertEqual(statusRegular, .regular)
        XCTAssertFalse(statusRegular.isAlert)
    }

    func testLineStatusScopesReportsAndSkippedStopsByShapeId() {
        let line = TransitLine(routeId: "68U", shortName: "68")
        let s0 = RouteShape(
            shapeId: "shape-dir-0",
            routeId: "68U",
            directionId: 0,
            headsign: "Frejus",
            tripCount: 80,
            points: [],
            stops: []
        )
        let s1 = RouteShape(
            shapeId: "shape-dir-1",
            routeId: "68U",
            directionId: 1,
            headsign: "Cafasso",
            tripCount: 80,
            points: [],
            stops: []
        )
        let r0 = LineDeviationReport(
            shapeId: "shape-dir-0",
            confidence: "verificato",
            notice: DeviationNotice(id: "n0", source: "alerts", text: "Deviazione andata"),
            skippedStopIds: ["A", "B"]
        )
        let r1 = LineDeviationReport(
            shapeId: "shape-dir-1",
            confidence: "verificato",
            notice: DeviationNotice(id: "n1", source: "alerts", text: "Deviazione ritorno"),
            skippedStopIds: ["C"]
        )
        let status = LineStatus(line: line, shapes: [s0, s1], reports: [r0, r1])

        XCTAssertEqual(status.reports(forShapeId: "shape-dir-0").map(\.id), [r0.id])
        XCTAssertEqual(status.skippedStopIds(forShapeId: "shape-dir-0"), ["A", "B"])
        XCTAssertEqual(status.skippedStopIds(forShapeId: "shape-dir-1"), ["C"])
    }

    func testStopIndexNearbyStopsSortsAndFiltersByDistance() {
        let center = GeoCoordinate(latitude: 45.0703, longitude: 7.6869)
        let near = TransitStop(id: "1", code: "10", name: "Castello", coordinate: GeoCoordinate(latitude: 45.0708, longitude: 7.6869)) // ~55m
        let mid = TransitStop(id: "2", code: "20", name: "Garibaldi", coordinate: GeoCoordinate(latitude: 45.0725, longitude: 7.6869)) // ~245m
        let far = TransitStop(id: "3", code: "30", name: "Lingotto", coordinate: GeoCoordinate(latitude: 45.0300, longitude: 7.6650)) // >4km

        let idx = StopIndex(stops: [
            SearchableStop(stop: far, passages: []),
            SearchableStop(stop: mid, passages: []),
            SearchableStop(stop: near, passages: []),
        ])

        let results = idx.nearbyStops(near: center, maxDistanceMeters: 500, limit: 4)
        XCTAssertEqual(results.map(\.item.stop.id), ["1", "2"])
        XCTAssertLessThan(results[0].distanceMeters, results[1].distanceMeters)
    }

    func testShortValidityWindowFormatting() {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 0)!
        let d1 = cal.date(from: DateComponents(year: 2026, month: 10, day: 4, hour: 8, minute: 0))!
        let d2SameDay = cal.date(from: DateComponents(year: 2026, month: 10, day: 4, hour: 18, minute: 30))!
        let d3OtherDay = cal.date(from: DateComponents(year: 2026, month: 10, day: 9, hour: 18, minute: 0))!

        XCTAssertEqual(
            TimeFormatterUtil.shortValidityWindow(from: d1, until: d2SameDay, calendar: cal),
            "4 ott · 08:00–18:30"
        )
        XCTAssertEqual(
            TimeFormatterUtil.shortValidityWindow(from: d1, until: d3OtherDay, calendar: cal),
            "Dal 4 ott al 9 ott"
        )
        XCTAssertEqual(
            TimeFormatterUtil.shortValidityWindow(from: d1, until: nil, calendar: cal),
            "Dal 4 ott"
        )
        XCTAssertNil(TimeFormatterUtil.shortValidityWindow(from: nil, until: nil, calendar: cal))
    }
}
