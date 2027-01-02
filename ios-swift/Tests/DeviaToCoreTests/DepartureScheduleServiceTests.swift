import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif
import XCTest
@testable import DeviaToCore

private struct MockBoardLiveClient: GTTLiveArrivalsFetching {
    let responses: [String: StopArrivalsResponse]

    func fetchStopArrivals(stopCode: String, stopId: String?) async throws -> StopArrivalsResponse {
        responses[stopCode] ?? StopArrivalsResponse(stopCode: stopCode, stopId: stopId, lines: [])
    }
}

private final class DummyURLProtocol: URLProtocol {
    override class func canInit(with request: URLRequest) -> Bool { true }
    override class func canonicalRequest(for request: URLRequest) -> URLRequest { request }
    override func startLoading() {
        client?.urlProtocol(self, didFailWithError: URLError(.notConnectedToInternet))
    }
    override func stopLoading() {}
}

final class DepartureScheduleServiceTests: XCTestCase {
    private var cetCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 3600)!
        return cal
    }

    private func makeDate(hour: Int, minute: Int) -> Date {
        var comps = cetCalendar.dateComponents([.year, .month, .day], from: Date())
        comps.hour = hour
        comps.minute = minute
        comps.second = 0
        return cetCalendar.date(from: comps)!
    }

    private func makeTempDir() throws -> URL {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("deviato_board_\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }

    private func makeRepo(cacheDir: URL) -> GTTDataRepository {
        let config = URLSessionConfiguration.ephemeral
        config.protocolClasses = [DummyURLProtocol.self]
        return GTTDataRepository(
            primaryBaseURL: URL(string: "https://example.com/v1/")!,
            fallbackBaseURL: URL(string: "https://example.com/v1/")!,
            cacheDirectory: cacheDir,
            session: URLSession(configuration: config)
        )
    }

    private func writeJSON(_ obj: Any, to url: URL) throws {
        try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        try JSONSerialization.data(withJSONObject: obj).write(to: url, options: .atomic)
    }

    func testLoadsGTFSStopByStopBoardIncludingPreviousStopsAndMetroM1() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let poly = PolylineCodec.encode([
            GeoCoordinate(latitude: 45.080, longitude: 7.660),
            GeoCoordinate(latitude: 45.075, longitude: 7.665),
            GeoCoordinate(latitude: 45.063, longitude: 7.678),
        ])
        try writeJSON([
            "linea": ["id": "METROU", "nome": "M1", "tipo": 1],
            "fermate": [
                "M_FE": ["c": "M0", "n": "FERMI", "p": [45.080, 7.660]],
                "M_PA": ["c": "M1", "n": "PRINCIPI D'ACAJA", "p": [45.075, 7.665]],
                "M_PN": ["c": "M2", "n": "PORTA NUOVA", "p": [45.063, 7.678]],
            ],
            "percorsi": [
                ["id": "M_0", "dir": 1, "capolinea": "Metro Bengasi", "corse": 100, "punti": poly, "fermate": ["M_FE", "M_PA", "M_PN"]],
            ],
        ], to: cacheDir.appendingPathComponent("percorsi/METROU.json"))
        try writeJSON(["avvisi": []], to: cacheDir.appendingPathComponent("stato/METROU.json"))

        // Timetable with 3 Metro runs in TimetableBundle compact JSON format:
        // M_FE (08:00), M_PA (08:08), M_PN (08:16) and +5 min intervals
        let timetable: [String: Any] = [
            "feed": "test",
            "stops": [
                ["M_FE", "M0", "FERMI", 45.080, 7.660, 1],
                ["M_PA", "M1", "PRINCIPI D'ACAJA", 45.075, 7.665, 1],
                ["M_PN", "M2", "PORTA NUOVA", 45.063, 7.678, 1],
            ],
            "patterns": [[
                "id": "PM1",
                "r": "METROU",
                "sn": "M1",
                "rt": 1,
                "d": 1,
                "h": "Metro Bengasi",
                "s": [0, 1, 2],
                "t": [
                    ["t1", 7, 480, [0, 8, 8], [0, 8, 8]],
                    ["t2", 7, 485, [0, 8, 8], [0, 8, 8]],
                    ["t3", 7, 490, [0, 8, 8], [0, 8, 8]],
                ],
            ]],
            "footpaths": [[], [], []],
        ]
        try writeJSON(timetable, to: cacheDir.appendingPathComponent("orari.bin.gz"))

        let repo = makeRepo(cacheDir: cacheDir)
        let leg = TripLeg(
            type: .transit,
            fromName: "Principi d'Acaja",
            toName: "Porta Nuova",
            fromStop: TransitStop(id: "M_PA", code: "M1", name: "Principi d'Acaja", coordinate: GeoCoordinate(latitude: 45.075, longitude: 7.665)),
            toStop: TransitStop(id: "M_PN", code: "M2", name: "Porta Nuova", coordinate: GeoCoordinate(latitude: 45.063, longitude: 7.678)),
            line: TransitLine(routeId: "METROU", shortName: "M1", routeType: 1),
            directionId: 1,
            headsign: "Metro Bengasi",
            points: [],
            distanceMeters: 2000,
            durationSeconds: 480,
            isMetroStatic: true
        )

        let board = await DepartureScheduleService().loadBoard(
            for: leg,
            at: makeDate(hour: 8, minute: 5),
            repository: repo,
            liveClient: MockBoardLiveClient(responses: [:]),
            calendar: cetCalendar
        )

        XCTAssertNotNil(board)
        XCTAssertEqual(board?.runs.map(\.timeLabel), ["08:08", "08:13", "08:18"])
        XCTAssertTrue(board?.runs.allSatisfy { !$0.isRealtime } ?? false)
        let firstRunStops = board?.runs.first?.stops ?? []
        XCTAssertEqual(firstRunStops.count, 3)
        XCTAssertTrue(firstRunStops[0].isBeforeBoarding) // M_FE at 08:00
        XCTAssertEqual(firstRunStops[0].timeLabel, "08:00")
        XCTAssertTrue(firstRunStops[1].isBoardingStop)   // M_PA at 08:08
        XCTAssertEqual(firstRunStops[2].timeLabel, "08:16")
    }

    func testMergesLiveAndScheduledArrivalsAndShiftsGTFSStopTimes() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let now = Date()
        let cal = Calendar.current
        let comps = cal.dateComponents([.hour, .minute], from: now)
        let nowMin = (comps.hour ?? 12) * 60 + (comps.minute ?? 0)
        // Avoid midnight rollover complexity in test by clamping if needed, or using exact TimeFormatterUtil
        let gtfsDepMin = nowMin + 5
        let gtfsDepLabel = TimeFormatterUtil.hhmm(now.addingTimeInterval(5 * 60), calendar: cal)
        let liveDepDate = now.addingTimeInterval(9 * 60) // +4 min delay vs GTFS!
        let liveLabel = TimeFormatterUtil.hhmm(liveDepDate, calendar: cal)
        let schedDepDate = now.addingTimeInterval(25 * 60)
        let schedLabel = TimeFormatterUtil.hhmm(schedDepDate, calendar: cal)

        try writeJSON([
            "linea": ["id": "35U", "nome": "35", "tipo": 3],
            "fermate": [
                "S0": ["c": "10", "n": "Cap", "p": [45.050, 7.660]],
                "S1": ["c": "11", "n": "Bengasi Sud", "p": [45.040, 7.670]],
                "S2": ["c": "12", "n": "Amendola", "p": [45.020, 7.670]],
            ],
            "percorsi": [
                ["id": "35_0", "dir": 0, "capolinea": "Nichelino", "corse": 50, "punti": "", "fermate": ["S0", "S1", "S2"]],
            ],
        ], to: cacheDir.appendingPathComponent("percorsi/35U.json"))
        try writeJSON(["avvisi": []], to: cacheDir.appendingPathComponent("stato/35U.json"))

        let timetable: [String: Any] = [
            "feed": "test",
            "stops": [
                ["S0", "10", "Cap", 45.050, 7.660, 0],
                ["S1", "11", "Bengasi Sud", 45.040, 7.670, 0],
                ["S2", "12", "Amendola", 45.020, 7.670, 0],
            ],
            "patterns": [[
                "id": "P35",
                "r": "35U",
                "sn": "35",
                "rt": 3,
                "d": 0,
                "h": "Nichelino",
                "s": [0, 1, 2],
                "t": [
                    ["t35_1", 7, gtfsDepMin - 15, [0, 15, 10], [0, 15, 10]],
                ],
            ]],
            "footpaths": [[], [], []],
        ]
        try writeJSON(timetable, to: cacheDir.appendingPathComponent("orari.bin.gz"))

        let liveClient = MockBoardLiveClient(responses: [
            "11": StopArrivalsResponse(stopCode: "11", lines: [
                LineArrivals(linea: "35", direzione: "NICHELINO", passaggi: [
                    StopArrival(orario: liveLabel, isRealtime: true),
                    StopArrival(orario: schedLabel, isRealtime: false),
                ]),
            ]),
        ])
        let leg = TripLeg(
            type: .transit,
            fromName: "Bengasi Sud",
            toName: "Amendola",
            fromStop: TransitStop(id: "S1", code: "11", name: "Bengasi Sud", coordinate: GeoCoordinate(latitude: 45.040, longitude: 7.670)),
            toStop: TransitStop(id: "S2", code: "12", name: "Amendola", coordinate: GeoCoordinate(latitude: 45.020, longitude: 7.670)),
            line: TransitLine(routeId: "35U", shortName: "35", routeType: 3),
            directionId: 0,
            headsign: "Nichelino",
            points: [],
            distanceMeters: 2000,
            durationSeconds: 600
        )

        let board = await DepartureScheduleService().loadBoard(
            for: leg,
            at: now,
            repository: makeRepo(cacheDir: cacheDir),
            liveClient: liveClient,
            calendar: cal
        )

        XCTAssertNotNil(board)
        let liveRun = board?.runs.first { $0.timeLabel == liveLabel }
        XCTAssertNotNil(liveRun)
        XCTAssertTrue(liveRun?.isRealtime == true)
        XCTAssertEqual(liveRun?.stops.count, 3)
        // Original GTFS slot (gtfsDepLabel) must be replaced by liveLabel (no duplicate ghost run!).
        XCTAssertFalse(board?.runs.contains(where: { $0.timeLabel == gtfsDepLabel }) ?? true)
        // Already-passed stop before boarding (S0 at now - 6 min) must NOT be marked isRealtime == true!
        if let s0 = liveRun?.stops[0], let s1 = liveRun?.stops[1], let s2 = liveRun?.stops[2] {
            XCTAssertTrue(s0.isBeforeBoarding)
            XCTAssertFalse(s0.isRealtime)
            XCTAssertEqual(s2.scheduledTime.timeIntervalSince(s1.scheduledTime), 600, accuracy: 65)
            XCTAssertTrue(s2.isRealtime)
        }
        XCTAssertTrue(board?.runs.contains(where: { $0.timeLabel == schedLabel && !$0.isRealtime }) ?? false)
        // Separate tabs: liveRuns contains live run, scheduledRuns preserves original GTFS schedule!
        XCTAssertEqual(board?.liveRuns.map(\.timeLabel), [liveLabel])
        XCTAssertTrue(board?.scheduledRuns.contains(where: { $0.timeLabel == gtfsDepLabel && !$0.isRealtime }) ?? false)
    }

    func testFallbackEstimatesPreviousAndSubsequentStopTimesWithoutTimetable() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let poly = PolylineCodec.encode([
            GeoCoordinate(latitude: 45.050, longitude: 7.660),
            GeoCoordinate(latitude: 45.040, longitude: 7.670),
            GeoCoordinate(latitude: 45.030, longitude: 7.670),
        ])
        try writeJSON([
            "linea": ["id": "35U", "nome": "35", "tipo": 3],
            "fermate": [
                "S0": ["c": "10", "n": "Capolinea Nord", "p": [45.050, 7.660]],
                "S1": ["c": "11", "n": "Bengasi Sud", "p": [45.040, 7.670]],
                "S2": ["c": "12", "n": "Amendola Cap", "p": [45.030, 7.670]],
            ],
            "percorsi": [
                ["id": "35_0", "dir": 0, "capolinea": "Nichelino", "corse": 50, "punti": poly, "fermate": ["S0", "S1", "S2"]],
            ],
        ], to: cacheDir.appendingPathComponent("percorsi/35U.json"))
        try writeJSON(["avvisi": []], to: cacheDir.appendingPathComponent("stato/35U.json"))

        let now = Date()
        let dep1 = TimeFormatterUtil.hhmm(now.addingTimeInterval(10 * 60))
        let dep2 = TimeFormatterUtil.hhmm(now.addingTimeInterval(30 * 60))
        let liveClient = MockBoardLiveClient(responses: [
            "11": StopArrivalsResponse(stopCode: "11", lines: [
                LineArrivals(linea: "35", direzione: "NICHELINO", passaggi: [
                    StopArrival(orario: dep1, isRealtime: true),
                    StopArrival(orario: dep2, isRealtime: false),
                ]),
            ]),
        ])
        let leg = TripLeg(
            type: .transit,
            fromName: "Bengasi Sud",
            toName: "Amendola Cap",
            fromStop: TransitStop(id: "S1", code: "11", name: "Bengasi Sud", coordinate: GeoCoordinate(latitude: 45.040, longitude: 7.670)),
            toStop: TransitStop(id: "S2", code: "12", name: "Amendola Cap", coordinate: GeoCoordinate(latitude: 45.030, longitude: 7.670)),
            line: TransitLine(routeId: "35U", shortName: "35", routeType: 3),
            directionId: 0,
            headsign: "Nichelino",
            points: [],
            distanceMeters: 1200,
            durationSeconds: 300
        )

        let board = await DepartureScheduleService().loadBoard(
            for: leg,
            at: now,
            repository: makeRepo(cacheDir: cacheDir),
            liveClient: liveClient
        )

        XCTAssertEqual(board?.runs.count, 2)
        let stops = board?.runs.first?.stops ?? []
        XCTAssertEqual(stops.count, 3)
        XCTAssertTrue(stops[0].isBeforeBoarding)
        XCTAssertTrue(stops[0].scheduledTime < stops[1].scheduledTime)
        XCTAssertTrue(stops[1].isBoardingStop)
        XCTAssertTrue(stops[2].scheduledTime > stops[1].scheduledTime)
    }

    func testLoadBoardRespects14DayCalendarBitmaskForHolidays() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let poly = PolylineCodec.encode([
            GeoCoordinate(latitude: 45.070, longitude: 7.675),
            GeoCoordinate(latitude: 45.063, longitude: 7.678),
        ])
        try writeJSON([
            "linea": ["id": "4U", "nome": "4", "tipo": 0],
            "fermate": [
                "S0": ["c": "40", "n": "Piazza Castello", "p": [45.070, 7.675]],
                "S1": ["c": "41", "n": "Porta Nuova", "p": [45.063, 7.678]],
            ],
            "percorsi": [
                ["id": "4_0", "dir": 0, "capolinea": "Drosso", "corse": 80, "punti": poly, "fermate": ["S0", "S1"]],
            ],
        ], to: cacheDir.appendingPathComponent("percorsi/4U.json"))
        try writeJSON(["avvisi": []], to: cacheDir.appendingPathComponent("stato/4U.json"))

        // calStart = 2026-12-30 (day 0). Day 1 = 2026-12-31 (bit 1 = 2).
        // t_weekday has weekday mask (1) but dayBitmask = 1 (ONLY day 0, NOT day 1).
        // t_holiday has dayBitmask = 2 (ONLY day 1).
        let timetable: [String: Any] = [
            "feed": "test",
            "calStart": "2026-12-30",
            "stops": [
                ["S0", "40", "PIAZZA CASTELLO", 45.070, 7.675, 0],
                ["S1", "41", "PORTA NUOVA", 45.063, 7.678, 0],
            ],
            "patterns": [[
                "id": "P4",
                "r": "4U",
                "sn": "4",
                "rt": 0,
                "d": 0,
                "h": "Drosso",
                "s": [0, 1],
                "t": [
                    ["t_weekday", 1, 540, [0, 10], [0, 10], 1], // 09:00 only on 2026-12-30
                    ["t_holiday", 4, 555, [0, 10], [0, 10], 2], // 09:15 only on 2026-12-31
                ],
            ]],
            "footpaths": [[], []],
        ]
        try writeJSON(timetable, to: cacheDir.appendingPathComponent("orari.bin.gz"))

        let refDay1 = cetCalendar.date(from: DateComponents(year: 2026, month: 12, day: 31, hour: 8, minute: 50))!
        let leg = TripLeg(
            type: .transit,
            fromName: "Piazza Castello",
            toName: "Porta Nuova",
            fromStop: TransitStop(id: "S0", code: "40", name: "Piazza Castello", coordinate: GeoCoordinate(latitude: 45.070, longitude: 7.675)),
            toStop: TransitStop(id: "S1", code: "41", name: "Porta Nuova", coordinate: GeoCoordinate(latitude: 45.063, longitude: 7.678)),
            line: TransitLine(routeId: "4U", shortName: "4", routeType: 0),
            directionId: 0,
            headsign: "Drosso",
            points: [],
            distanceMeters: 900,
            durationSeconds: 600
        )

        let board = await DepartureScheduleService().loadBoard(
            for: leg,
            at: refDay1,
            repository: makeRepo(cacheDir: cacheDir),
            liveClient: MockBoardLiveClient(responses: [:]),
            calendar: cetCalendar
        )

        XCTAssertEqual(board?.runs.map(\.timeLabel), ["09:15"])
    }

    func testLoadBoardFetchesLiveArrivalsForFutureTransferLegWithin75Minutes() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let poly = PolylineCodec.encode([
            GeoCoordinate(latitude: 45.075, longitude: 7.660),
            GeoCoordinate(latitude: 45.063, longitude: 7.662),
        ])
        try writeJSON([
            "linea": ["id": "10U", "nome": "10", "tipo": 0],
            "fermate": [
                "S951": ["c": "951", "n": "STATUTO CAP", "p": [45.075, 7.660]],
                "S952": ["c": "952", "n": "POLITECNICO", "p": [45.063, 7.662]],
            ],
            "percorsi": [
                ["id": "10_0", "dir": 0, "capolinea": "Mirafiori Sud, P.le Caio Mario", "corse": 80, "punti": poly, "fermate": ["S951", "S952"]],
            ],
        ], to: cacheDir.appendingPathComponent("percorsi/10U.json"))
        try writeJSON(["avvisi": []], to: cacheDir.appendingPathComponent("stato/10U.json"))

        let now = Date()
        let transferRef = now.addingTimeInterval(35 * 60)
        let liveDepLabel = TimeFormatterUtil.hhmm(now.addingTimeInterval(40 * 60), calendar: cetCalendar)
        let liveClient = MockBoardLiveClient(responses: [
            "951": StopArrivalsResponse(stopCode: "951", lines: [
                LineArrivals(linea: "10", direzione: "CAIO MARIO", passaggi: [
                    StopArrival(orario: liveDepLabel, isRealtime: true),
                ]),
            ]),
        ])
        let leg = TripLeg(
            type: .transit,
            fromName: "Statuto Cap",
            toName: "Politecnico",
            fromStop: TransitStop(id: "S951", code: "951", name: "Statuto Cap", coordinate: GeoCoordinate(latitude: 45.075, longitude: 7.660)),
            toStop: TransitStop(id: "S952", code: "952", name: "Politecnico", coordinate: GeoCoordinate(latitude: 45.063, longitude: 7.662)),
            line: TransitLine(routeId: "10U", shortName: "10", routeType: 0),
            directionId: 0,
            headsign: "Mirafiori Sud, P.le Caio Mario",
            points: [],
            distanceMeters: 1500,
            durationSeconds: 600
        )

        let board = await DepartureScheduleService().loadBoard(
            for: leg,
            at: transferRef,
            repository: makeRepo(cacheDir: cacheDir),
            liveClient: liveClient,
            calendar: cetCalendar
        )

        XCTAssertEqual(board?.runs.map(\.timeLabel), [liveDepLabel])
        XCTAssertTrue(board?.runs.first?.isRealtime ?? false)
    }

    func testLoadBoardWorksWithZeroSwiftParseRawRustTimetableData() async throws {
        let cacheDir = try makeTempDir()
        defer { try? FileManager.default.removeItem(at: cacheDir) }

        let timetableObj: [String: Any] = [
            "calStart": "2027-01-01",
            "stops": [
                ["S0", "40", "PIAZZA CASTELLO", 45.070, 7.675, 0],
                ["S1", "41", "PORTA NUOVA", 45.063, 7.678, 0],
            ],
            "patterns": [[
                "id": "P4",
                "r": "4U",
                "sn": "4",
                "rt": 0,
                "d": 0,
                "h": "Drosso",
                "s": [0, 1],
                "t": [["t_rust_1", 1, 555, [0, 10], [0, 10], 1]],
            ]],
            "footpaths": [[], []],
        ]
        try writeJSON(timetableObj, to: cacheDir.appendingPathComponent("orari.bin.gz"))
        try writeJSON([
            "linea": ["id": "4U", "nome": "4", "tipo": 0],
            "fermate": [
                "S0": ["c": "40", "n": "PIAZZA CASTELLO", "p": [45.070, 7.675]],
                "S1": ["c": "41", "n": "PORTA NUOVA", "p": [45.063, 7.678]],
            ],
            "percorsi": [
                ["id": "4_0", "dir": 0, "capolinea": "Drosso", "corse": 50, "punti": "", "fermate": ["S0", "S1"]],
            ],
        ], to: cacheDir.appendingPathComponent("percorsi/4U.json"))
        try writeJSON(["avvisi": []], to: cacheDir.appendingPathComponent("stato/4U.json"))

        let repo = makeRepo(cacheDir: cacheDir)
        let loadedTimetable = await repo.loadTimetable()
        XCTAssertNotNil(loadedTimetable?.rustHandle)
        XCTAssertTrue(loadedTimetable?.stops.isEmpty ?? false, "Raw loader skips duplicate Swift stop array allocation")

        let refDay0 = cetCalendar.date(from: DateComponents(year: 2027, month: 1, day: 1, hour: 9, minute: 0))!
        let leg = TripLeg(
            type: .transit,
            fromName: "Piazza Castello",
            toName: "Porta Nuova",
            fromStop: TransitStop(id: "S0", code: "40", name: "Piazza Castello", coordinate: GeoCoordinate(latitude: 45.070, longitude: 7.675)),
            toStop: TransitStop(id: "S1", code: "41", name: "Porta Nuova", coordinate: GeoCoordinate(latitude: 45.063, longitude: 7.678)),
            line: TransitLine(routeId: "4U", shortName: "4", routeType: 0),
            directionId: 0,
            headsign: "Drosso",
            points: [],
            distanceMeters: 900,
            durationSeconds: 600
        )
        let board = await DepartureScheduleService().loadBoard(
            for: leg,
            at: refDay0,
            repository: repo,
            liveClient: MockBoardLiveClient(responses: [:]),
            calendar: cetCalendar
        )
        XCTAssertEqual(board?.runs.map(\.timeLabel), ["09:15"])
    }
}
