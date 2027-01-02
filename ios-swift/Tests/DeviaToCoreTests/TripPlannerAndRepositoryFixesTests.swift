import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import DeviaToCore

private actor RecordingLiveClient: GTTLiveArrivalsFetching {
    private(set) var requestedStops: [String] = []
    let responses: [String: StopArrivalsResponse]

    init(responses: [String: StopArrivalsResponse] = [:]) {
        self.responses = responses
    }

    func fetchStopArrivals(stopCode: String, stopId: String?) async throws -> StopArrivalsResponse {
        requestedStops.append(stopCode)
        return responses[stopCode] ?? StopArrivalsResponse(stopCode: stopCode, stopId: stopId, lines: [])
    }
}

private final class StubURLProtocol: URLProtocol {
    nonisolated(unsafe) static var handler: ((URLRequest) throws -> (HTTPURLResponse, Data))?

    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }

    override func startLoading() {
        guard let handler = Self.handler else {
            client?.urlProtocol(self, didFailWithError: URLError(.badURL))
            return
        }
        do {
            let (resp, data) = try handler(request)
            client?.urlProtocol(self, didReceive: resp, cacheStoragePolicy: .notAllowed)
            client?.urlProtocol(self, didLoad: data)
            client?.urlProtocolDidFinishLoading(self)
        } catch {
            client?.urlProtocol(self, didFailWithError: error)
        }
    }

    override func stopLoading() {}
}

final class TripPlannerAndRepositoryFixesTests: XCTestCase {
    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deviato_test_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func writeFile(_ data: Data, to url: URL, modifiedAt: Date? = nil) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try data.write(to: url, options: .atomic)
        if let modifiedAt {
            try FileManager.default.setAttributes([.modificationDate: modifiedAt], ofItemAtPath: url.path)
        }
    }

    private func makeMockSession(handler: @escaping (URLRequest) throws -> (HTTPURLResponse, Data)) -> URLSession {
        StubURLProtocol.handler = handler
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [StubURLProtocol.self]
        return URLSession(configuration: config)
    }

    func testFallbackFindsMetroInBothDirectionsEvenWith25CloserBusStopsAndSupportsPedestrianTransfer() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        // 1) indice.json with METROU (M1) and 15U (Bus)
        let indice: [String: Any] = [
            "feed": "test-feed",
            "generato": "2026-12-29T10:00:00Z",
            "linee": [
                ["id": "METROU", "nome": "M1", "lungo": "Fermi - Bengasi", "tipo": 1, "ordine": 1],
                ["id": "15U", "nome": "15", "lungo": "Sassi - Corbino", "tipo": 0, "ordine": 2],
            ],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: indice), to: cacheDir.appendingPathComponent("indice.json"))

        // 2) fermate.json:
        // - Origin near (45.0715, 7.6656): 26 dummy bus stops closer than Metro Porta Susa (~850m south)
        // - Dest near (45.0400, 7.6656): 26 dummy bus stops closer than Metro Lingotto (~850m north)
        // - Plus Bus 15 stop S_BUS_START -> S_BUS_XFER (120m from M_PN!) so Bus 15 -> Metro M1 transfer is possible.
        var fermateDict: [String: Any] = [:]
        for i in 0..<26 {
            fermateDict["BO_\(i)"] = [
                "c": "BO\(i)",
                "n": "Bus Origin \(i)",
                "p": [45.0715 + Double(i) * 0.00003, 7.6656],
                "l": [["15U", 0]],
            ]
            fermateDict["BD_\(i)"] = [
                "c": "BD\(i)",
                "n": "Bus Dest \(i)",
                "p": [45.0400 - Double(i) * 0.00003, 7.6656],
                "l": [["15U", 1]],
            ]
        }
        // Metro stations ~850m from origin and dest (same stop_id serves both dir=0 and dir=1!)
        fermateDict["M_PS"] = [
            "c": "MPS",
            "n": "METRO PORTA SUSA",
            "p": [45.0638, 7.6656],
            "l": [["METROU", 0], ["METROU", 1]],
        ]
        fermateDict["M_PN"] = [
            "c": "MPN",
            "n": "METRO PORTA NUOVA",
            "p": [45.0560, 7.6656],
            "l": [["METROU", 0], ["METROU", 1]],
        ]
        fermateDict["M_LIN"] = [
            "c": "MLIN",
            "n": "METRO LINGOTTO",
            "p": [45.0476, 7.6656],
            "l": [["METROU", 0], ["METROU", 1]],
        ]
        // Bus 15 transfer stop 120m away from M_PN
        fermateDict["S_XFER"] = [
            "c": "SX",
            "n": "Porta Nuova FS",
            "p": [45.0568, 7.6665],
            "l": [["15U", 0]],
        ]
        let fermate: [String: Any] = ["feed": "test-feed", "fermate": fermateDict]
        try writeFile(try JSONSerialization.data(withJSONObject: fermate), to: cacheDir.appendingPathComponent("fermate.json"))

        // 3) percorsi/METROU.json: dir=0 Bengasi->Fermi (M_LIN -> M_PN -> M_PS), dir=1 Fermi->Bengasi (M_PS -> M_PN -> M_LIN)
        let metroPoly0 = PolylineCodec.encode([
            GeoCoordinate(latitude: 45.0476, longitude: 7.6656),
            GeoCoordinate(latitude: 45.0560, longitude: 7.6656),
            GeoCoordinate(latitude: 45.0638, longitude: 7.6656),
        ])
        let metroPoly1 = PolylineCodec.encode([
            GeoCoordinate(latitude: 45.0638, longitude: 7.6656),
            GeoCoordinate(latitude: 45.0560, longitude: 7.6656),
            GeoCoordinate(latitude: 45.0476, longitude: 7.6656),
        ])
        let metroJSON: [String: Any] = [
            "linea": ["id": "METROU", "nome": "M1", "tipo": 1],
            "fermate": [
                "M_LIN": fermateDict["M_LIN"]!,
                "M_PN": fermateDict["M_PN"]!,
                "M_PS": fermateDict["M_PS"]!,
            ],
            "percorsi": [
                ["id": "M_0", "dir": 0, "capolinea": "FERMI", "corse": 100, "punti": metroPoly0, "fermate": ["M_LIN", "M_PN", "M_PS"]],
                ["id": "M_1", "dir": 1, "capolinea": "BENGASI", "corse": 100, "punti": metroPoly1, "fermate": ["M_PS", "M_PN", "M_LIN"]],
            ],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: metroJSON), to: cacheDir.appendingPathComponent("percorsi/METROU.json"))

        // 4) percorsi/15U.json: dir=0 goes BO_0 -> S_XFER (no direct link to dest), so 15 -> M1 pedestrian transfer is required!
        let busPoly0 = PolylineCodec.encode([
            GeoCoordinate(latitude: 45.0715, longitude: 7.6656),
            GeoCoordinate(latitude: 45.0568, longitude: 7.6665),
        ])
        let bus15JSON: [String: Any] = [
            "linea": ["id": "15U", "nome": "15", "tipo": 0],
            "fermate": [
                "BO_0": fermateDict["BO_0"]!,
                "S_XFER": fermateDict["S_XFER"]!,
            ],
            "percorsi": [
                ["id": "15_0", "dir": 0, "capolinea": "PORTA NUOVA", "corse": 50, "punti": busPoly0, "fermate": ["BO_0", "S_XFER"]],
            ],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: bus15JSON), to: cacheDir.appendingPathComponent("percorsi/15U.json"))
        // Empty status files so network isn't hit
        let emptyStatus = Data("{\"avvisi\":[]}".utf8)
        try writeFile(emptyStatus, to: cacheDir.appendingPathComponent("stato/METROU.json"))
        try writeFile(emptyStatus, to: cacheDir.appendingPathComponent("stato/15U.json"))

        let deadSession = makeMockSession { _ in
            (HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        let repo = GTTDataRepository(
            primaryBaseURL: URL(string: "https://example.com/v1/")!,
            fallbackBaseURL: URL(string: "https://example.com/v1/")!,
            cacheDirectory: cacheDir,
            session: deadSession
        )
        let liveClient = RecordingLiveClient()
        let planner = TripPlannerService(repository: repo, liveClient: liveClient)

        let northOrigin = GeoCoordinate(latitude: 45.0715, longitude: 7.6656)
        let southDest = GeoCoordinate(latitude: 45.0400, longitude: 7.6656)

        // Direction 1 (towards Bengasi)
        let dir1Options = await planner.planTrips(from: northOrigin, to: southDest, at: Date())
        let m1Dir1 = dir1Options.first { $0.transitLegs.count == 1 && $0.transitLegs.first?.line?.shortName == "M1" }
        XCTAssertNotNil(m1Dir1, "Metro M1 dir=1 (Bengasi) must appear even with 26 closer bus stops")
        XCTAssertEqual(m1Dir1?.transitLegs.first?.stopCount, 2)

        // Direction 0 (towards Fermi)
        let dir0Options = await planner.planTrips(from: southDest, to: northOrigin, at: Date())
        let m1Dir0 = dir0Options.first { $0.transitLegs.count == 1 && $0.transitLegs.first?.line?.shortName == "M1" }
        XCTAssertNotNil(m1Dir0, "Metro M1 dir=0 (Fermi) must appear even with 26 closer bus stops")

        // Pedestrian transfer Bus 15 -> Metro M1 (via S_XFER -> M_PN)
        let busToMetro = dir1Options.first {
            $0.transitLegs.map { $0.line?.shortName } == ["15", "M1"]
        }
        XCTAssertNotNil(busToMetro, "1-transfer Bus 15 -> Metro M1 via <=350m pedestrian transfer must be found")
        XCTAssertEqual(busToMetro?.legs.filter { $0.type == .walk }.count, 3)

        // Future query ("tomorrow") must NOT call live stop arrivals!
        let tomorrow = Date().addingTimeInterval(24 * 3600)
        let countBefore = await liveClient.requestedStops.count
        let tomorrowOptions = await planner.planTrips(from: northOrigin, to: southDest, at: tomorrow)
        XCTAssertFalse(tomorrowOptions.isEmpty)
        let countAfter = await liveClient.requestedStops.count
        XCTAssertEqual(countAfter, countBefore, "Future trip planning must skip live arrival calls")
    }

    func testPlannerPenalizesSkippedStopsAndScopesDeviationsToLegDirection() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let indice: [String: Any] = [
            "feed": "test-feed",
            "generato": "2026-12-29T10:00:00Z",
            "linee": [
                ["id": "10U", "nome": "10", "tipo": 0, "ordine": 1],
                ["id": "4U", "nome": "4", "tipo": 0, "ordine": 2],
            ],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: indice), to: cacheDir.appendingPathComponent("indice.json"))

        let fermate: [String: Any] = [
            "feed": "test-feed",
            "fermate": [
                "S_O": ["c": "1", "n": "Orig", "p": [45.0700, 7.6800], "l": [["10U", 0], ["4U", 0]]],
                "S_D": ["c": "2", "n": "Dest", "p": [45.0500, 7.6800], "l": [["10U", 0], ["4U", 0]]],
            ],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: fermate), to: cacheDir.appendingPathComponent("fermate.json"))

        let poly = PolylineCodec.encode([
            GeoCoordinate(latitude: 45.0700, longitude: 7.6800),
            GeoCoordinate(latitude: 45.0500, longitude: 7.6800),
        ])
        for (rid, short, s0, s1) in [("10U", "10", "10_0", "10_1"), ("4U", "4", "4_0", "4_1")] {
            let routeJSON: [String: Any] = [
                "linea": ["id": rid, "nome": short, "tipo": 0],
                "fermate": [
                    "S_O": ["c": "1", "n": "Orig", "p": [45.0700, 7.6800]],
                    "S_D": ["c": "2", "n": "Dest", "p": [45.0500, 7.6800]],
                ],
                "percorsi": [
                    ["id": s0, "dir": 0, "capolinea": "SUD", "corse": 50, "punti": poly, "fermate": ["S_O", "S_D"]],
                    ["id": s1, "dir": 1, "capolinea": "NORD", "corse": 50, "punti": poly, "fermate": ["S_D", "S_O"]],
                ],
            ]
            try writeFile(try JSONSerialization.data(withJSONObject: routeJSON), to: cacheDir.appendingPathComponent("percorsi/\(rid).json"))
        }

        // Line 10 has S_O skipped on dir=0 (10_0). Line 4 only has deviation on dir=1 (4_1), NOT dir=0 (4_0)!
        let status10: [String: Any] = [
            "avvisi": [[
                "percorso": "10_0",
                "avviso": ["id": "n10", "testo": "S_O chiusa", "al": "2099-01-01T00:00:00Z"],
                "impatto": ["fermate": [["id": "S_O", "stato": "skipped"]]],
            ]],
        ]
        let status4: [String: Any] = [
            "avvisi": [[
                "percorso": "4_1",
                "avviso": ["id": "n4", "testo": "Deviazione solo ritorno", "al": "2099-01-01T00:00:00Z"],
                "impatto": ["fermate": [["id": "S_O", "stato": "skipped"]]],
            ]],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: status10), to: cacheDir.appendingPathComponent("stato/10U.json"))
        try writeFile(try JSONSerialization.data(withJSONObject: status4), to: cacheDir.appendingPathComponent("stato/4U.json"))

        let deadSession = makeMockSession { _ in
            (HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        let repo = GTTDataRepository(
            primaryBaseURL: URL(string: "https://example.com/v1/")!,
            fallbackBaseURL: URL(string: "https://example.com/v1/")!,
            cacheDirectory: cacheDir,
            session: deadSession
        )
        let planner = TripPlannerService(repository: repo, liveClient: RecordingLiveClient())
        let options = await planner.planTrips(
            from: GeoCoordinate(latitude: 45.0700, longitude: 7.6800),
            to: GeoCoordinate(latitude: 45.0500, longitude: 7.6800),
            at: Date().addingTimeInterval(3600)
        )

        XCTAssertEqual(options.count, 2)
        // Line 4 (clean on dir=0) must rank first; Line 10 (skipped stop on dir=0) must be penalized +35 min.
        XCTAssertEqual(options[0].transitLegs.first?.line?.shortName, "4")
        XCTAssertFalse(options[0].hasAnyDeviation, "Deviation on dir=1 must NOT bleed onto dir=0 leg")
        XCTAssertEqual(options[1].transitLegs.first?.line?.shortName, "10")
        XCTAssertTrue(options[1].hasSkippedStop)
        XCTAssertGreaterThan(options[1].scoreMinutes, options[0].scoreMinutes + 30.0)
    }

    func testLineStatusFiltersExpiredNoticesAndDoesNotBleedAcrossDirections() {
        let line = TransitLine(routeId: "68U", shortName: "68")
        let s0StopA = TransitStop(id: "A", name: "Stop A", coordinate: .turinCenter)
        let s0StopB = TransitStop(id: "B", name: "Stop B", coordinate: .turinCenter)
        let shape0 = RouteShape(shapeId: "S_0", routeId: "68U", directionId: 0, headsign: "Andata", tripCount: 50, points: [], stops: [s0StopA, s0StopB])
        let shape1 = RouteShape(shapeId: "S_1", routeId: "68U", directionId: 1, headsign: "Ritorno", tripCount: 50, points: [], stops: [s0StopB, s0StopA])

        let activeNotice = DeviationNotice(
            id: "act",
            source: "alerts",
            text: "Attivo su andata",
            validUntil: Date().addingTimeInterval(3600)
        )
        let expiredNotice = DeviationNotice(
            id: "exp",
            source: "alerts",
            text: "Scaduto su ritorno",
            validUntil: Date().addingTimeInterval(-3600)
        )
        let status = LineStatus(
            line: line,
            shapes: [shape0, shape1],
            reports: [
                LineDeviationReport(shapeId: "S_0", confidence: "verificato", notice: activeNotice, skippedStopIds: ["A"]),
                LineDeviationReport(shapeId: "S_1", confidence: "verificato", notice: expiredNotice, skippedStopIds: ["B"]),
            ]
        )

        XCTAssertEqual(status.activeReports().map(\.notice.id), ["act"])
        XCTAssertEqual(status.skippedStopIds(forShapeId: "S_0"), ["A"])
        XCTAssertTrue(status.skippedStopIds(forShapeId: "S_1").isEmpty, "Expired notice and S_0 stops must NOT bleed onto S_1")
        XCTAssertTrue(status.closureSegments(forShapeId: "S_1").isEmpty, "closureSegments must NOT fall back to allSkippedStopIds")
    }

    func testRepositoryDiskCacheTTLAndDecompressedTimetableFallback() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        // Put an expired stato/4U.json (modified 20 min ago, TTL is 10 min) on disk.
        let oldJSON = Data("{\"avvisi\":[{\"percorso\":\"P0\",\"avviso\":{\"id\":\"old\",\"testo\":\"Old\"}}]}".utf8)
        let newJSON = Data("{\"avvisi\":[]}".utf8)
        try writeFile(
            oldJSON,
            to: cacheDir.appendingPathComponent("stato/4U.json"),
            modifiedAt: Date().addingTimeInterval(-20 * 60)
        )
        // Put already-decompressed JSON into orari.bin.gz (simulating transparent CDN/URLSession gunzip).
        let rawTimetableJSON = Data("{\"stops\":[],\"patterns\":[],\"footpaths\":[]}".utf8)
        try writeFile(rawTimetableJSON, to: cacheDir.appendingPathComponent("orari.bin.gz"))

        // Also cache percorso/4U.json
        let routeJSON = Data("{\"linea\":{\"id\":\"4U\",\"nome\":\"4\"},\"fermate\":{},\"percorsi\":[{\"id\":\"P0\",\"dir\":0,\"capolinea\":\"FALCHERA\",\"corse\":10,\"punti\":\"\",\"fermate\":[]}]}".utf8)
        try writeFile(routeJSON, to: cacheDir.appendingPathComponent("percorsi/4U.json"))

        let session = makeMockSession { req in
            if req.url?.path.hasSuffix("stato/4U.json") == true {
                return (HTTPURLResponse(url: req.url!, statusCode: 200, httpVersion: nil, headerFields: nil)!, newJSON)
            }
            return (HTTPURLResponse(url: req.url!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        let repo = GTTDataRepository(
            primaryBaseURL: URL(string: "https://example.com/v1/")!,
            fallbackBaseURL: URL(string: "https://example.com/v1/")!,
            cacheDirectory: cacheDir,
            session: session
        )

        let line4 = TransitLine(routeId: "4U", shortName: "4")
        let status = try await repo.loadLineStatus(line: line4, forceRefresh: false)
        XCTAssertTrue(status.reports.isEmpty, "Expired disk cache for stato/4U.json must trigger network refresh")

        let bundle = await repo.loadTimetable(forceRefresh: false)
        XCTAssertNotNil(bundle, "loadTimetable must accept already-decompressed JSON payloads without gzip magic bytes")
    }

    func testFallbackBuildsTwoTransferBusMetroBusRoute() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let indice: [String: Any] = [
            "feed": "test-feed",
            "generato": "2026-12-29T10:00:00Z",
            "linee": [
                ["id": "METROU", "nome": "M1", "tipo": 1, "ordine": 1],
                ["id": "15U", "nome": "15", "tipo": 0, "ordine": 2],
                ["id": "68U", "nome": "68", "tipo": 3, "ordine": 3],
            ],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: indice), to: cacheDir.appendingPathComponent("indice.json"))

        // Bus 15: O_BUS (45.0900, 7.6400) -> H1_BUS (45.0750, 7.6600)
        // Metro M1: H1_METRO (45.0758, 7.6610, ~120m from H1_BUS) -> H2_METRO (45.0550, 7.6750)
        // Bus 68: H2_BUS (45.0542, 7.6762, ~130m from H2_METRO) -> D_BUS (45.0350, 7.6900)
        let fermateDict: [String: [String: Any]] = [
            "O_BUS": ["c": "1", "n": "Orig Bus 15", "p": [45.0900, 7.6400], "l": [["15U", 0]]],
            "H1_BUS": ["c": "2", "n": "Hub1 Bus 15", "p": [45.0750, 7.6600], "l": [["15U", 0]]],
            "H1_METRO": ["c": "M1", "n": "METRO HUB1", "p": [45.0758, 7.6610], "l": [["METROU", 0]]],
            "H2_METRO": ["c": "M2", "n": "METRO HUB2", "p": [45.0550, 7.6750], "l": [["METROU", 0]]],
            "H2_BUS": ["c": "3", "n": "Hub2 Bus 68", "p": [45.0542, 7.6762], "l": [["68U", 0]]],
            "D_BUS": ["c": "4", "n": "Dest Bus 68", "p": [45.0350, 7.6900], "l": [["68U", 0]]],
        ]
        try writeFile(
            try JSONSerialization.data(withJSONObject: ["feed": "test-feed", "fermate": fermateDict]),
            to: cacheDir.appendingPathComponent("fermate.json")
        )

        let p15 = PolylineCodec.encode([GeoCoordinate(latitude: 45.0900, longitude: 7.6400), GeoCoordinate(latitude: 45.0750, longitude: 7.6600)])
        let pM1 = PolylineCodec.encode([GeoCoordinate(latitude: 45.0758, longitude: 7.6610), GeoCoordinate(latitude: 45.0550, longitude: 7.6750)])
        let p68 = PolylineCodec.encode([GeoCoordinate(latitude: 45.0542, longitude: 7.6762), GeoCoordinate(latitude: 45.0350, longitude: 7.6900)])

        let route15: [String: Any] = [
            "linea": ["id": "15U", "nome": "15", "tipo": 0],
            "fermate": ["O_BUS": fermateDict["O_BUS"]!, "H1_BUS": fermateDict["H1_BUS"]!],
            "percorsi": [["id": "15_0", "dir": 0, "capolinea": "H1", "corse": 50, "punti": p15, "fermate": ["O_BUS", "H1_BUS"]]],
        ]
        let routeM1: [String: Any] = [
            "linea": ["id": "METROU", "nome": "M1", "tipo": 1],
            "fermate": ["H1_METRO": fermateDict["H1_METRO"]!, "H2_METRO": fermateDict["H2_METRO"]!],
            "percorsi": [["id": "M1_0", "dir": 0, "capolinea": "BENGASI", "corse": 100, "punti": pM1, "fermate": ["H1_METRO", "H2_METRO"]]],
        ]
        let route68: [String: Any] = [
            "linea": ["id": "68U", "nome": "68", "tipo": 3],
            "fermate": ["H2_BUS": fermateDict["H2_BUS"]!, "D_BUS": fermateDict["D_BUS"]!],
            "percorsi": [["id": "68_0", "dir": 0, "capolinea": "SUD", "corse": 50, "punti": p68, "fermate": ["H2_BUS", "D_BUS"]]],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: route15), to: cacheDir.appendingPathComponent("percorsi/15U.json"))
        try writeFile(try JSONSerialization.data(withJSONObject: routeM1), to: cacheDir.appendingPathComponent("percorsi/METROU.json"))
        try writeFile(try JSONSerialization.data(withJSONObject: route68), to: cacheDir.appendingPathComponent("percorsi/68U.json"))

        let emptyStatus = Data("{\"avvisi\":[]}".utf8)
        try writeFile(emptyStatus, to: cacheDir.appendingPathComponent("stato/15U.json"))
        try writeFile(emptyStatus, to: cacheDir.appendingPathComponent("stato/METROU.json"))
        try writeFile(emptyStatus, to: cacheDir.appendingPathComponent("stato/68U.json"))

        let deadSession = makeMockSession { _ in
            (HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        let repo = GTTDataRepository(
            primaryBaseURL: URL(string: "https://example.com/v1/")!,
            fallbackBaseURL: URL(string: "https://example.com/v1/")!,
            cacheDirectory: cacheDir,
            session: deadSession
        )
        let planner = TripPlannerService(repository: repo, liveClient: RecordingLiveClient())
        let options = await planner.planTrips(
            from: GeoCoordinate(latitude: 45.0900, longitude: 7.6400),
            to: GeoCoordinate(latitude: 45.0350, longitude: 7.6900),
            at: Date().addingTimeInterval(3600)
        )

        let twoTransfer = options.first { $0.transfers == 2 }
        XCTAssertNotNil(twoTransfer, "Fallback planner must build 2-transfer Bus 15 -> Metro M1 -> Bus 68 route")
        XCTAssertEqual(twoTransfer?.transitLegs.map { $0.line?.shortName }, ["15", "M1", "68"])
    }

    func testFallbackPrioritizesNearbyHighNumberRoutesOverDistantLowNumberRoutes() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        // 15 low-numbered odd lines (3..31) slightly farther from origin (~380m), PLUS high-numbered 75/ right at origin (~55m),
        // transferring to 12 at Piazza Castello -> Porta Nuova.
        var lineeArray: [[String: Any]] = []
        var dummyRoutes: [String] = []
        for idx in 1...15 {
            let num = "\(idx * 2 + 1)" // 3, 5, 7, ..., 31
            let rid = "\(num)U"
            dummyRoutes.append(rid)
            lineeArray.append(["id": rid, "nome": num, "lungo": "Dummy \(num)", "tipo": 3, "ordine": idx])
        }
        lineeArray.append(["id": "12U", "nome": "12", "lungo": "Piazza Castello - Porta Nuova", "tipo": 3, "ordine": 20])
        lineeArray.append(["id": "75BU", "nome": "75/", "lungo": "Corso Vercelli - Centro", "tipo": 3, "ordine": 30])

        let indice: [String: Any] = ["feed": "test-feed", "generato": "2026-12-29T10:00:00Z", "linee": lineeArray]
        try writeFile(try JSONSerialization.data(withJSONObject: indice), to: cacheDir.appendingPathComponent("indice.json"))

        let origin = GeoCoordinate(latitude: 45.0890, longitude: 7.6900)
        let dest = GeoCoordinate(latitude: 45.0630, longitude: 7.6780)
        let xferStopCoord = GeoCoordinate(latitude: 45.0710, longitude: 7.6860)

        let fermateDict: [String: [String: Any]] = [
            "O_75": ["c": "210", "n": "Corso Vercelli", "p": [45.0885, 7.6901], "l": [["75BU", 0]]],
            "O_LOW": ["c": "900", "n": "Fermata Lontana", "p": [45.0922, 7.6900], "l": dummyRoutes.map { [$0, 0] }],
            "X_PC": ["c": "40", "n": "Piazza Castello", "p": [xferStopCoord.latitude, xferStopCoord.longitude], "l": [["75BU", 0], ["12U", 0]]],
            "D_PN": ["c": "41", "n": "Porta Nuova", "p": [dest.latitude, dest.longitude], "l": [["12U", 0]]],
        ]
        try writeFile(
            try JSONSerialization.data(withJSONObject: ["feed": "test-feed", "fermate": fermateDict]),
            to: cacheDir.appendingPathComponent("fermate.json")
        )

        let p75 = PolylineCodec.encode([GeoCoordinate(latitude: 45.0885, longitude: 7.6901), xferStopCoord])
        let p12 = PolylineCodec.encode([xferStopCoord, dest])
        let route75: [String: Any] = [
            "linea": ["id": "75BU", "nome": "75/", "tipo": 3],
            "fermate": ["O_75": fermateDict["O_75"]!, "X_PC": fermateDict["X_PC"]!],
            "percorsi": [["id": "75_0", "dir": 0, "capolinea": "Centro", "corse": 60, "punti": p75, "fermate": ["O_75", "X_PC"]]],
        ]
        let route12: [String: Any] = [
            "linea": ["id": "12U", "nome": "12", "tipo": 3],
            "fermate": ["X_PC": fermateDict["X_PC"]!, "D_PN": fermateDict["D_PN"]!],
            "percorsi": [["id": "12_0", "dir": 0, "capolinea": "Porta Nuova", "corse": 80, "punti": p12, "fermate": ["X_PC", "D_PN"]]],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: route75), to: cacheDir.appendingPathComponent("percorsi/75BU.json"))
        try writeFile(try JSONSerialization.data(withJSONObject: route12), to: cacheDir.appendingPathComponent("percorsi/12U.json"))

        let emptyStatus = Data("{\"avvisi\":[]}".utf8)
        for rid in dummyRoutes + ["12U", "75BU"] {
            if rid != "12U" && rid != "75BU" {
                let pDummy = PolylineCodec.encode([GeoCoordinate(latitude: 45.0922, longitude: 7.6900), GeoCoordinate(latitude: 45.1010, longitude: 7.6900)])
                let rDummy: [String: Any] = [
                    "linea": ["id": rid, "nome": rid.replacingOccurrences(of: "U", with: ""), "tipo": 3],
                    "fermate": ["O_LOW": fermateDict["O_LOW"]!],
                    "percorsi": [["id": "\(rid)_0", "dir": 0, "capolinea": "Nord", "corse": 20, "punti": pDummy, "fermate": ["O_LOW"]]],
                ]
                try writeFile(try JSONSerialization.data(withJSONObject: rDummy), to: cacheDir.appendingPathComponent("percorsi/\(rid).json"))
            }
            try writeFile(emptyStatus, to: cacheDir.appendingPathComponent("stato/\(rid).json"))
        }

        let deadSession = makeMockSession { _ in
            (HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        let repo = GTTDataRepository(
            primaryBaseURL: URL(string: "https://example.com/v1/")!,
            fallbackBaseURL: URL(string: "https://example.com/v1/")!,
            cacheDirectory: cacheDir,
            session: deadSession
        )
        let planner = TripPlannerService(repository: repo, liveClient: RecordingLiveClient())
        let options = await planner.planTrips(
            from: origin,
            to: dest,
            at: Date().addingTimeInterval(3600),
            preferLessWalking: true
        )

        XCTAssertTrue(
            options.contains(where: { $0.transitLegs.map { $0.line?.shortName } == ["75/", "12"] }),
            "Fallback must find nearby 75/ -> 12 instead of cutting off after low-numbered lines"
        )
    }

    func testHydrateEvaluatesDeviationsAtPlannedFutureDate() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let now = Date()
        let tomorrow = now.addingTimeInterval(26 * 3600)
        let devStart = now.addingTimeInterval(20 * 3600)
        let devEnd = now.addingTimeInterval(40 * 3600)
        let iso = ISO8601DateFormatter()

        let origin = GeoCoordinate(latitude: 45.0700, longitude: 7.6850)
        let dest = GeoCoordinate(latitude: 45.0600, longitude: 7.6850)

        let indice: [String: Any] = [
            "feed": "test",
            "generato": iso.string(from: now),
            "linee": [["id": "15U", "nome": "15", "lungo": "Sassi - Brissogne", "tipo": 0, "ordine": 1]],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: indice), to: cacheDir.appendingPathComponent("indice.json"))

        let fermateDict: [String: [String: Any]] = [
            "S_A": ["c": "101", "n": "Piazza Castello", "p": [origin.latitude, origin.longitude], "l": [["15U", 0]]],
            "S_B": ["c": "102", "n": "Piazza Vittorio", "p": [dest.latitude, dest.longitude], "l": [["15U", 0]]],
        ]
        try writeFile(
            try JSONSerialization.data(withJSONObject: ["feed": "test", "fermate": fermateDict]),
            to: cacheDir.appendingPathComponent("fermate.json")
        )

        let poly = PolylineCodec.encode([origin, dest])
        let route15: [String: Any] = [
            "linea": ["id": "15U", "nome": "15", "tipo": 0],
            "fermate": fermateDict,
            "percorsi": [["id": "15_0", "dir": 0, "capolinea": "Vittorio", "corse": 80, "punti": poly, "fermate": ["S_A", "S_B"]]],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: route15), to: cacheDir.appendingPathComponent("percorsi/15U.json"))

        // Scheduled future deviation starting in 20h (inactive now, active tomorrow).
        let stato15: [String: Any] = [
            "avvisi": [[
                "percorso": "15_0",
                "affidabilita": "verificato",
                "avviso": [
                    "id": "dev-tomorrow",
                    "fonte": "alerts",
                    "titolo": "Lavori domani",
                    "testo": "Deviazione programmata domani",
                    "dal": iso.string(from: devStart),
                    "al": iso.string(from: devEnd),
                ],
            ]],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: stato15), to: cacheDir.appendingPathComponent("stato/15U.json"))
        try writeFile(Data("{\"feed\":\"test\",\"linee\":{}}".utf8), to: cacheDir.appendingPathComponent("deviazioni_attive.json"))

        let deadSession = makeMockSession { _ in
            (HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        let repo = GTTDataRepository(
            primaryBaseURL: URL(string: "https://example.com/v1/")!,
            fallbackBaseURL: URL(string: "https://example.com/v1/")!,
            cacheDirectory: cacheDir,
            session: deadSession
        )
        let planner = TripPlannerService(repository: repo, liveClient: RecordingLiveClient())

        let todayOptions = await planner.planTrips(from: origin, to: dest, at: now.addingTimeInterval(3600))
        let tomorrowOptions = await planner.planTrips(from: origin, to: dest, at: tomorrow)

        XCTAssertFalse(todayOptions.first?.hasAnyDeviation ?? true, "Future deviation must NOT flag a trip planned for today")
        XCTAssertTrue(tomorrowOptions.first?.hasAnyDeviation ?? false, "Future deviation MUST flag a trip planned for tomorrow")
    }

    func testPlannerReroutesMissedTransferViaRustAndPrefetchesInParallel() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let now = Date()
        let cal = TimeFormatterUtil.turinCalendar
        let comps = cal.dateComponents([.hour, .minute], from: now)
        let nowMin = (comps.hour ?? 12) * 60 + (comps.minute ?? 0)
        let baseMin = nowMin
        let dep1Min = baseMin + 2
        let arr1Min = baseMin + 8
        let dep2PlannedMin = baseMin + 10 // planned arrives baseMin+20 (fast), but live is +25 min later (baseMin+35)
        let depAltMin = baseMin + 13      // 99 arrives at baseMin+23 (> 20 min earlier than delayed 10!)

        let pOrigin = GeoCoordinate(latitude: 45.0800, longitude: 7.6600)
        let pHub = GeoCoordinate(latitude: 45.0700, longitude: 7.6650)
        let pDest = GeoCoordinate(latitude: 45.0550, longitude: 7.6700)

        let timetable: [String: Any] = [
            "feed": "test",
            "stops": [
                ["S_O", "701", "Origine", pOrigin.latitude, pOrigin.longitude, 0],
                ["S_H", "702", "Hub", pHub.latitude, pHub.longitude, 0],
                ["S_D", "703", "Dest", pDest.latitude, pDest.longitude, 0],
            ],
            "patterns": [
                ["id": "P72", "r": "72U", "sn": "72", "rt": 3, "d": 0, "h": "Hub", "s": [0, 1], "t": [["t1", 7, dep1Min, [0, 6], [0, 6]]]],
                ["id": "P10", "r": "10U", "sn": "10", "rt": 0, "d": 0, "h": "Dest", "s": [1, 2], "t": [["t2", 7, dep2PlannedMin, [0, 10], [0, 10]]]],
                ["id": "P99", "r": "99U", "sn": "99", "rt": 3, "d": 0, "h": "DestAlt", "s": [1, 2], "t": [["t3", 7, depAltMin, [0, 10], [0, 10]]]],
            ],
            "footpaths": [[], [], []],
        ]
        try writeFile(try JSONSerialization.data(withJSONObject: timetable), to: cacheDir.appendingPathComponent("orari.bin.gz"))
        try writeFile(Data("{\"feed\":\"test\",\"linee\":{}}".utf8), to: cacheDir.appendingPathComponent("deviazioni_attive.json"))
        for (rid, sn, cap) in [("72U", "72", "Hub"), ("10U", "10", "Dest"), ("99U", "99", "DestAlt")] {
            let routeJSON: [String: Any] = [
                "linea": ["id": rid, "nome": sn, "tipo": 3],
                "fermate": [
                    "S_O": ["c": "701", "n": "Origine", "p": [pOrigin.latitude, pOrigin.longitude]],
                    "S_H": ["c": "702", "n": "Hub", "p": [pHub.latitude, pHub.longitude]],
                    "S_D": ["c": "703", "n": "Dest", "p": [pDest.latitude, pDest.longitude]],
                ],
                "percorsi": [["id": "\(sn)_0", "dir": 0, "capolinea": cap, "corse": 50, "punti": "", "fermate": ["S_O", "S_H", "S_D"]]],
            ]
            try writeFile(try JSONSerialization.data(withJSONObject: routeJSON), to: cacheDir.appendingPathComponent("percorsi/\(rid).json"))
            try writeFile(Data("{\"avvisi\":[]}".utf8), to: cacheDir.appendingPathComponent("stato/\(rid).json"))
        }

        let live = RecordingLiveClient(responses: [
            "701": StopArrivalsResponse(stopCode: "701", lines: [
                LineArrivals(linea: "72", direzione: "HUB", passaggi: [StopArrival(orario: TimeFormatterUtil.formatMinutesOfDay(dep1Min), isRealtime: true)]),
            ]),
            "702": StopArrivalsResponse(stopCode: "702", lines: [
                LineArrivals(linea: "10", direzione: "DEST", passaggi: [StopArrival(orario: TimeFormatterUtil.formatMinutesOfDay(dep2PlannedMin + 25), isRealtime: true)]),
                LineArrivals(linea: "99", direzione: "DESTALT", passaggi: [StopArrival(orario: TimeFormatterUtil.formatMinutesOfDay(depAltMin), isRealtime: true)]),
            ]),
        ])
        let deadSession = makeMockSession { _ in
            (HTTPURLResponse(url: URL(string: "https://example.com")!, statusCode: 404, httpVersion: nil, headerFields: nil)!, Data())
        }
        let repo = GTTDataRepository(
            primaryBaseURL: URL(string: "https://example.com/v1/")!,
            fallbackBaseURL: URL(string: "https://example.com/v1/")!,
            cacheDirectory: cacheDir,
            session: deadSession
        )
        let queryDate = cal.startOfDay(for: now).addingTimeInterval(TimeInterval(baseMin * 60))
        let options = await TripPlannerService(repository: repo, liveClient: live).planTrips(
            from: pOrigin,
            to: pDest,
            at: queryDate,
            calendar: cal
        )
        // Delayed 72 -> 10 must be replaced via missed-transfer re-routing onto faster 72 -> 99!
        XCTAssertEqual(options.first?.transitLegs.map { $0.line?.shortName }, ["72", "99"])
        XCTAssertFalse(options.contains(where: { $0.transitLegs.map { $0.line?.shortName } == ["72", "10"] }))
    }

    func testPruneDominatedOptionsRejectsStrictlyDominatedTransferRoute() {
        let now = Date(timeIntervalSince1970: 1_767_260_000)
        let l1 = TransitLine(routeId: "M1U", shortName: "M1", routeType: 1)
        let l2 = TransitLine(routeId: "33U", shortName: "33", routeType: 3)
        let s1 = TransitStop(id: "S1", code: "1", name: "S1", coordinate: GeoCoordinate(latitude: 45.07, longitude: 7.66))
        let s2 = TransitStop(id: "S2", code: "2", name: "S2", coordinate: GeoCoordinate(latitude: 45.06, longitude: 7.66))
        let s3 = TransitStop(id: "S3", code: "3", name: "S3", coordinate: GeoCoordinate(latitude: 45.05, longitude: 7.66))

        let direct = TripOption(
            id: "direct",
            legs: [
                TripLeg(type: .transit, fromName: "S1", toName: "S3", fromStop: s1, toStop: s3, line: l1, points: [s1.coordinate, s3.coordinate], distanceMeters: 2000, durationSeconds: 900)
            ],
            totalDurationSeconds: 900,
            totalWalkMeters: 200,
            transfers: 0,
            hasAnyDeviation: false,
            scoreMinutes: 15.0,
            departureTime: now,
            arrivalTime: now.addingTimeInterval(900)
        )
        let dominatedTransfer = TripOption(
            id: "xfer_dominated",
            legs: [
                TripLeg(type: .transit, fromName: "S1", toName: "S2", fromStop: s1, toStop: s2, line: l1, points: [s1.coordinate, s2.coordinate], distanceMeters: 1000, durationSeconds: 450),
                TripLeg(type: .transit, fromName: "S2", toName: "S3", fromStop: s2, toStop: s3, line: l2, points: [s2.coordinate, s3.coordinate], distanceMeters: 1000, durationSeconds: 510),
            ],
            totalDurationSeconds: 960,
            totalWalkMeters: 220,
            transfers: 1,
            hasAnyDeviation: false,
            scoreMinutes: 20.0,
            departureTime: now,
            arrivalTime: now.addingTimeInterval(960)
        )
        let lessWalkTransfer = TripOption(
            id: "xfer_less_walk",
            legs: [
                TripLeg(type: .transit, fromName: "S1", toName: "S2", fromStop: s1, toStop: s2, line: l1, points: [s1.coordinate, s2.coordinate], distanceMeters: 1000, durationSeconds: 450),
                TripLeg(type: .transit, fromName: "S2", toName: "S3", fromStop: s2, toStop: s3, line: l2, points: [s2.coordinate, s3.coordinate], distanceMeters: 1000, durationSeconds: 510),
            ],
            totalDurationSeconds: 960,
            totalWalkMeters: 50,
            transfers: 1,
            hasAnyDeviation: false,
            scoreMinutes: 19.0,
            departureTime: now,
            arrivalTime: now.addingTimeInterval(960)
        )

        let pruned = RaptorRouter().pruneDominatedOptions([direct, dominatedTransfer, lessWalkTransfer])
        XCTAssertTrue(pruned.contains(where: { $0.id == "direct" }))
        XCTAssertFalse(pruned.contains(where: { $0.id == "xfer_dominated" }), "strictly dominated 1-transfer option must be pruned even when <180s slower")
        XCTAssertTrue(pruned.contains(where: { $0.id == "xfer_less_walk" }), "1-transfer option with meaningfully less walking should stay")
    }

    func testGTTLiveClientParsesStopSequenceDelayAndAbsoluteTimeProtobuf() {
        func varint(_ value: UInt64) -> [UInt8] {
            var v = value
            var out: [UInt8] = []
            while true {
                if v < 0x80 {
                    out.append(UInt8(v))
                    break
                } else {
                    out.append(UInt8(v & 0x7F) | 0x80)
                    v >>= 7
                }
            }
            return out
        }
        func fieldBytes(_ fn: Int, _ bytes: [UInt8]) -> [UInt8] {
            varint(UInt64((fn << 3) | 2)) + varint(UInt64(bytes.count)) + bytes
        }
        func fieldVarint(_ fn: Int, _ v: UInt64) -> [UInt8] {
            varint(UInt64(fn << 3)) + varint(v)
        }

        // TripDescriptor: trip_id = "28706311U"
        let td = fieldBytes(1, Array("28706311U".utf8))
        // StopTimeUpdate #1: stop_sequence=37, arrival={delay: 240}
        let ev1 = fieldVarint(1, UInt64(bitPattern: Int64(240)))
        let stu1 = fieldVarint(1, 37) + fieldBytes(2, ev1)
        // StopTimeUpdate #2: stop_sequence=38, departure={time: 1767260000}
        let ev2 = fieldVarint(2, 1_767_260_000)
        let stu2 = fieldVarint(1, 38) + fieldBytes(3, ev2)

        let tu = fieldBytes(1, td) + fieldBytes(2, stu1) + fieldBytes(2, stu2)
        let entity = fieldBytes(1, Array("e1".utf8)) + fieldBytes(3, tu)
        let feed = fieldBytes(2, entity)

        let overlay = GTTLiveClient.parseTripUpdatesProtobuf(Data(feed))
        XCTAssertFalse(overlay.isEmpty)
        XCTAssertEqual(overlay.stopDelaysBySequence["28706311U"]?[37], 240)
        XCTAssertEqual(overlay.stopTimesBySequence["28706311U"]?[38], 1_767_260_000)
        XCTAssertEqual(overlay.tripDelaysSec["28706311U"], 240)
    }
}
