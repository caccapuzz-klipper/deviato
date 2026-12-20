import Foundation
import XCTest
@testable import DeviaToCore

final class PolylineCodecTests: XCTestCase {
    func testEncodeDecodeRoundtripPrecision6() {
        let coords = [
            GeoCoordinate(latitude: 45.070312, longitude: 7.686856),
            GeoCoordinate(latitude: 45.071520, longitude: 7.675410),
            GeoCoordinate(latitude: 45.062300, longitude: 7.662150),
        ]
        let encoded = PolylineCodec.encode(coords, precision: 6)
        let decoded = PolylineCodec.decode(encoded, precision: 6)
        XCTAssertEqual(decoded.count, coords.count)
        for (a, b) in zip(coords, decoded) {
            XCTAssertEqual(a.latitude, b.latitude, accuracy: 1e-6)
            XCTAssertEqual(a.longitude, b.longitude, accuracy: 1e-6)
        }
    }

    func testPolylineSlicerFollowsRoadVerticesNotDiagonal() {
        // L-shaped road path going East then South.
        let road = [
            GeoCoordinate(latitude: 45.075, longitude: 7.660),
            GeoCoordinate(latitude: 45.075, longitude: 7.670),
            GeoCoordinate(latitude: 45.075, longitude: 7.680), // corner
            GeoCoordinate(latitude: 45.068, longitude: 7.680),
            GeoCoordinate(latitude: 45.062, longitude: 7.680),
        ]
        let from = GeoCoordinate(latitude: 45.075, longitude: 7.665)
        let to = GeoCoordinate(latitude: 45.065, longitude: 7.680)

        let sliced = PolylineSlicer.slice(points: road, from: from, to: to)
        XCTAssertNotNil(sliced)
        guard let sliced else { return }

        // Must retain the corner vertex (45.075, 7.680) instead of drawing a diagonal!
        XCTAssertGreaterThanOrEqual(sliced.count, 4)
        XCTAssertTrue(sliced.contains { abs($0.latitude - 45.075) < 1e-5 && abs($0.longitude - 7.680) < 1e-5 })
        XCTAssertEqual(sliced.first!.latitude, from.latitude, accuracy: 1e-4)
        XCTAssertEqual(sliced.last!.longitude, to.longitude, accuracy: 1e-4)

        // Reverse order must return nil.
        XCTAssertNil(PolylineSlicer.slice(points: road, from: to, to: from))
    }

    func testResolveTransitGeometryPicksMatchingForwardDirection() {
        let stopA = TransitStop(id: "A", code: "1", name: "Start", coordinate: GeoCoordinate(latitude: 45.075, longitude: 7.660))
        let stopB = TransitStop(id: "B", code: "2", name: "Mid", coordinate: GeoCoordinate(latitude: 45.075, longitude: 7.680))
        let stopC = TransitStop(id: "C", code: "3", name: "End", coordinate: GeoCoordinate(latitude: 45.062, longitude: 7.680))

        let outbound = RouteShape(
            shapeId: "out",
            routeId: "72",
            directionId: 0,
            headsign: "Bertola",
            tripCount: 100,
            points: [stopA.coordinate, stopB.coordinate, stopC.coordinate],
            stops: [stopA, stopB, stopC]
        )
        let inbound = RouteShape(
            shapeId: "in",
            routeId: "72",
            directionId: 1,
            headsign: "Venaria",
            tripCount: 100,
            points: [stopC.coordinate, stopB.coordinate, stopA.coordinate],
            stops: [stopC, stopB, stopA]
        )

        // Asking for C -> A with wrong preferredDirection 0 should still pick inbound shape!
        let pts = PolylineSlicer.resolveTransitGeometry(
            shapes: [outbound, inbound],
            preferredDirection: 0,
            fromStop: stopC,
            toStop: stopA
        )
        XCTAssertEqual(pts.count, 3)
        XCTAssertEqual(pts.first!.latitude, stopC.coordinate.latitude, accuracy: 1e-5)
        XCTAssertEqual(pts.last!.latitude, stopA.coordinate.latitude, accuracy: 1e-5)
    }

    func testGzipRoundtrip() throws {
        let sample = Data("{\"stops\":[],\"patterns\":[],\"footpaths\":[]}".utf8)
        let compressed = try GzipCodec.compress(sample)
        let restored = try GzipCodec.decompress(compressed)
        XCTAssertEqual(restored, sample)
    }
}
