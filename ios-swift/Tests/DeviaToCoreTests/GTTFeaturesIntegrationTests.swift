import Foundation
import XCTest
@testable import DeviaToCore

final class GTTFeaturesIntegrationTests: XCTestCase {
    private var cetCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(secondsFromGMT: 3600)!
        return cal
    }

    private func makeDate(year: Int, month: Int, day: Int, hour: Int, minute: Int) -> Date {
        cetCalendar.date(from: DateComponents(year: year, month: month, day: day, hour: hour, minute: minute))!
    }

    // MARK: - GTT Stop QR Parser

    func testStopQRParserExtractsValidPalinaAndRejectsNoise() {
        XCTAssertEqual(GTTStopQRParser.extractStopCode(from: "http://www.gtt.to.it/cms/percorari/arrivi?palina=597"), "597")
        XCTAssertEqual(GTTStopQRParser.extractStopCode(from: "https://gtt.to.it/cms/percorari/arrivi?bacino=U&palina=40"), "40")
        XCTAssertEqual(GTTStopQRParser.extractStopCode(from: "deviato://stop?palina=3445"), "3445")
        XCTAssertEqual(GTTStopQRParser.extractStopCode(from: "deviato://stop?code=123"), "123")
        XCTAssertEqual(GTTStopQRParser.extractStopCode(from: "  40  "), "40")

        XCTAssertNil(GTTStopQRParser.extractStopCode(from: "https://example.com/?palina=40"))
        XCTAssertNil(GTTStopQRParser.extractStopCode(from: "https://www.gtt.to.it/cms/percorari/arrivi"))
        XCTAssertNil(GTTStopQRParser.extractStopCode(from: "https://www.gtt.to.it/cms/percorari/arrivi?palina=abc"))
        XCTAssertNil(GTTStopQRParser.extractStopCode(from: "1234567"))
        XCTAssertNil(GTTStopQRParser.extractStopCode(from: ""))
    }

    // MARK: - Stale Data Evaluator

    func testStaleDataEvaluatorDayNightThresholdsAndLabels() {
        let dayNow = makeDate(year: 2026, month: 10, day: 25, hour: 15, minute: 0)
        let recentDay = makeDate(year: 2026, month: 10, day: 25, hour: 13, minute: 30)
        let staleDay = makeDate(year: 2026, month: 10, day: 25, hour: 12, minute: 30)
        XCTAssertFalse(StaleDataEvaluator.isStale(generatedAt: recentDay, now: dayNow, calendar: cetCalendar))
        XCTAssertTrue(StaleDataEvaluator.isStale(generatedAt: staleDay, now: dayNow, calendar: cetCalendar))
        XCTAssertEqual(StaleDataEvaluator.sinceLabel(generatedAt: staleDay, now: dayNow, calendar: cetCalendar), "dalle 12:30")

        // Overnight: 3h gap at 05:30 is NOT stale (4h threshold), 4h30m IS stale.
        let nightNow = makeDate(year: 2026, month: 10, day: 25, hour: 5, minute: 30)
        let okNight = makeDate(year: 2026, month: 10, day: 25, hour: 2, minute: 30)
        let staleNight = makeDate(year: 2026, month: 10, day: 25, hour: 0, minute: 45)
        XCTAssertFalse(StaleDataEvaluator.isStale(generatedAt: okNight, now: nightNow, calendar: cetCalendar))
        XCTAssertTrue(StaleDataEvaluator.isStale(generatedAt: staleNight, now: nightNow, calendar: cetCalendar))

        let yesterday = makeDate(year: 2026, month: 10, day: 24, hour: 23, minute: 20)
        XCTAssertEqual(StaleDataEvaluator.sinceLabel(generatedAt: yesterday, now: dayNow, calendar: cetCalendar), "da ieri alle 23:20")

        let eightDaysAgo = makeDate(year: 2026, month: 10, day: 17, hour: 9, minute: 5)
        XCTAssertEqual(StaleDataEvaluator.sinceLabel(generatedAt: eightDaysAgo, now: dayNow, calendar: cetCalendar), "dal 17/10 alle 09:05")
    }

    // MARK: - MIT Strikes (`scioperi.json`)

    func testParseStrikesAndUpcomingFilter() {
        let json = """
        {
          "versione": 1,
          "scioperi": [
            {
              "inizio": "2026-11-20",
              "fine": "2026-11-21",
              "sindacati": "CUB TRASPORTI",
              "settore": "Trasporto pubblico locale",
              "categoria": "TPL GTT",
              "modalita": "24 ore",
              "rilevanza": "Nazionale",
              "regione": "Italia",
              "provincia": "Tutte",
              "note": "Fasce garantite"
            },
            {
              "inizio": "2026-12-20",
              "fine": "2026-12-20",
              "sindacati": "USB",
              "settore": "Generale",
              "categoria": "Generale",
              "modalita": "",
              "rilevanza": "Nazionale",
              "regione": "Italia",
              "provincia": "Tutte"
            },
            {
              "inizio": "2026-11-25T00:00:00.000",
              "fine": "2026-11-25T23:59:59.000",
              "sindacati": "FILT-CGIL",
              "settore": "TPL",
              "categoria": "Autoferrotranvieri",
              "modalita": "4 ore",
              "rilevanza": "Locale",
              "regione": "Piemonte",
              "provincia": "Torino"
            }
          ]
        }
        """
        let strikes = GTTDataRepository.parseStrikes(Data(json.utf8))
        XCTAssertEqual(strikes.count, 3)
        XCTAssertEqual(strikes[0].dateRangeLabel, "20/11 – 21/11")
        XCTAssertEqual(strikes[2].dateRangeLabel, "25/11 – 25/11")

        let ref = makeDate(year: 2026, month: 11, day: 18, hour: 10, minute: 0)
        XCTAssertTrue(strikes[0].isUpcoming(on: ref, daysAhead: 7, calendar: cetCalendar))
        XCTAssertFalse(strikes[0].isOngoing(on: ref, calendar: cetCalendar))
        XCTAssertFalse(strikes[1].isUpcoming(on: ref, daysAhead: 7, calendar: cetCalendar))
        XCTAssertTrue(strikes[2].isUpcoming(on: ref, daysAhead: 7, calendar: cetCalendar))

        let during = makeDate(year: 2026, month: 11, day: 20, hour: 12, minute: 0)
        XCTAssertTrue(strikes[0].isOngoing(on: during, calendar: cetCalendar))

        let duringIso = makeDate(year: 2026, month: 11, day: 25, hour: 12, minute: 0)
        XCTAssertTrue(strikes[2].isOngoing(on: duringIso, calendar: cetCalendar))
    }

    // MARK: - Stops Along Deviation (`sulPercorso`)

    func testParseDeviationReportsResolvesSulPercorsoStops() {
        let shape = RouteShape(
            shapeId: "SH1",
            routeId: "9U",
            directionId: 0,
            headsign: "Stampalia",
            tripCount: 100,
            points: [GeoCoordinate(latitude: 45.07, longitude: 7.67), GeoCoordinate(latitude: 45.08, longitude: 7.66)],
            stops: []
        )
        let json = """
        {
          "versione": 1,
          "linea": "9U",
          "fermate": {
            "ALT1": {"c": "720", "n": "Cibrario", "p": [45.076, 7.662]}
          },
          "avvisi": [
            {
              "percorso": "SH1",
              "affidabilita": "confermata",
              "avviso": {"id": "N1", "fonte": "alerts", "testo": "Deviata per via Cibrario"},
              "sulPercorso": ["ALT1"]
            }
          ]
        }
        """
        let reports = GTTDataRepository.parseDeviationReports(Data(json.utf8), shapes: [shape])
        XCTAssertEqual(reports.count, 1)
        XCTAssertEqual(reports[0].stopsAlongDeviation.count, 1)
        XCTAssertEqual(reports[0].stopsAlongDeviation[0].code, "720")
        XCTAssertEqual(reports[0].stopsAlongDeviation[0].name, "Cibrario")
    }

    // MARK: - GTFS-RT `trip_update.aspx` Protobuf Decoder

    func testParseTripUpdatesProtobufHandlesDelaysCanceledAndSkipped() {
        func varint(_ value: UInt64) -> [UInt8] {
            var v = value
            var out: [UInt8] = []
            repeat {
                var byte = UInt8(v & 0x7F)
                v >>= 7
                if v != 0 { byte |= 0x80 }
                out.append(byte)
            } while v != 0
            return out
        }
        func fieldVarint(_ num: UInt64, _ val: Int64) -> [UInt8] {
            varint((num << 3) | 0) + varint(UInt64(bitPattern: val))
        }
        func fieldBytes(_ num: UInt64, _ payload: [UInt8]) -> [UInt8] {
            varint((num << 3) | 2) + varint(UInt64(payload.count)) + payload
        }
        func fieldString(_ num: UInt64, _ str: String) -> [UInt8] {
            fieldBytes(num, Array(str.utf8))
        }

        // Entity 1: trip "T_DELAY" with StopTimeUpdate on stop "S1" having -90s early departure and stop "S2" SKIPPED
        let td1 = fieldString(1, "T_DELAY")
        let depEvent1 = fieldVarint(1, -90)
        let stu1 = fieldBytes(3, depEvent1) + fieldString(4, "S1")
        let stu2 = fieldString(4, "S2") + fieldVarint(5, 1) // SKIPPED = 1
        let tu1 = fieldBytes(1, td1) + fieldBytes(2, stu1) + fieldBytes(2, stu2) + fieldVarint(5, 120)
        let ent1 = fieldString(1, "e1") + fieldBytes(3, tu1)

        // Entity 2: trip "T_CANCEL" with schedule_relationship = CANCELED (3)
        let td2 = fieldString(1, "T_CANCEL") + fieldVarint(4, 3)
        let tu2 = fieldBytes(1, td2)
        let ent2 = fieldString(1, "e2") + fieldBytes(3, tu2)

        let feed = fieldBytes(2, ent1) + fieldBytes(2, ent2)
        let overlay = GTTLiveClient.parseTripUpdatesProtobuf(Data(feed))

        XCTAssertTrue(overlay.cancelledTripIds.contains("T_CANCEL"))
        XCTAssertEqual(overlay.tripDelaysSec["T_DELAY"], 120)
        XCTAssertEqual(overlay.stopDelaysByTrip["T_DELAY"]?["S1"], -90)
        XCTAssertTrue(overlay.skippedStopsByTrip["T_DELAY"]?.contains("S2") == true)
    }
}
