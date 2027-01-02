internal import CRaptor
import Foundation

/// RAII wrapper owning an opaque Rust `RaptorTimetableHandle` allocated on the native heap.
public final class RustTimetableHandle: @unchecked Sendable {
    private let rawHandle: OpaquePointer

    fileprivate init(rawHandle: OpaquePointer) {
        self.rawHandle = rawHandle
    }

    deinit {
        deviato_raptor_free_timetable(rawHandle)
    }

    public var calendarStartYMD: String? {
        guard let ptr = deviato_raptor_calendar_start(rawHandle) else { return nil }
        let s = String(cString: ptr)
        return s.isEmpty ? nil : s
    }

    fileprivate func withPointer<R>(_ body: (OpaquePointer) -> R) -> R {
        body(rawHandle)
    }
}

/// Bridge between `DeviaToCore` and the native data-oriented Rust RAPTOR engine (`libdeviato_raptor.a`).
public enum RustRaptorEngine {
    public static var version: String {
        String(cString: deviato_raptor_version())
    }

    /// Parses `orari.bin.gz` (either raw gzip or decompressed JSON) directly inside Rust.
    public static func loadHandle(from bytes: Data) -> RustTimetableHandle? {
        guard !bytes.isEmpty else { return nil }
        return bytes.withUnsafeBytes { rawBuf in
            guard let base = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return nil }
            guard let ptr = deviato_raptor_load_timetable(base, rawBuf.count) else { return nil }
            return RustTimetableHandle(rawHandle: ptr)
        }
    }

    /// Materializes a Rust handle from an in-memory `TimetableBundle` (used by unit tests
    /// that construct synthetic fixtures without JSON input).
    public static func buildHandle(from bundle: TimetableBundle, calendar: Calendar = TimeFormatterUtil.turinCalendar) -> RustTimetableHandle? {
        guard !bundle.stops.isEmpty else { return nil }

        let calStartString: String? = bundle.calendarStartDate.map { date in
            let comps = calendar.dateComponents([.year, .month, .day], from: date)
            return String(format: "%04d-%02d-%02d", comps.year ?? 2026, comps.month ?? 1, comps.day ?? 1)
        }

        let rawStops: [[Any]] = bundle.stops.map { s in
            [s.id, s.code ?? "", s.name, s.coordinate.latitude, s.coordinate.longitude, s.isMetro ? 1 : 0]
        }

        let rawPatterns: [[String: Any]] = bundle.patterns.map { p in
            let trips: [[Any]] = p.trips.map { t in
                let count = min(t.arrivalMinutes.count, t.departureMinutes.count)
                let baseDep = count > 0 ? t.departureMinutes[0] : 0
                var prevA = baseDep
                var prevD = baseDep
                var arrDeltas = [Int]()
                var depDeltas = [Int]()
                arrDeltas.reserveCapacity(count)
                depDeltas.reserveCapacity(count)
                for i in 0..<count {
                    arrDeltas.append(t.arrivalMinutes[i] - prevA)
                    prevA = t.arrivalMinutes[i]
                    depDeltas.append(t.departureMinutes[i] - prevD)
                    prevD = t.departureMinutes[i]
                }
                var row: [Any] = [t.tripId, t.serviceMask, baseDep, arrDeltas, depDeltas]
                if let bits = t.dayBitmask {
                    row.append(bits)
                }
                return row
            }
            var dict: [String: Any] = [
                "id": p.patternId,
                "r": p.routeId,
                "sn": p.shortName,
                "d": p.directionId,
                "h": p.headsign,
                "s": p.stopIndices,
                "t": trips,
            ]
            if let ln = p.longName { dict["ln"] = ln }
            if let c = p.colorHex { dict["c"] = c }
            if let rt = p.routeType { dict["rt"] = rt }
            return dict
        }

        let rawFootpaths: [[[Any]]] = bundle.footpaths.map { list in
            list.map { fp in [fp.toStopIndex, fp.walkSeconds, fp.distanceMeters] }
        }

        var root: [String: Any] = [
            "stops": rawStops,
            "patterns": rawPatterns,
            "footpaths": rawFootpaths,
        ]
        if let calStartString {
            root["calStart"] = calStartString
        }

        guard let json = try? JSONSerialization.data(withJSONObject: root) else { return nil }
        return loadHandle(from: json)
    }

    public static func plan(
        from origin: GeoCoordinate,
        originName: String = "Origine",
        to destination: GeoCoordinate,
        destinationName: String = "Destinazione",
        at departureDate: Date,
        timeMode: QueryTimeMode = .departNow,
        timetable: TimetableBundle,
        realtime: RealtimeDelayOverlay? = nil,
        deviations: NetworkDeviationsSummary? = nil,
        preferLessWalking: Bool = false,
        avoidDeviations: Bool = false,
        maxTransfers: Int = GTTConfig.maxTransfers,
        calendar: Calendar = .current
    ) -> [TripOption] {
        guard let handle = timetable.rustHandle ?? buildHandle(from: timetable, calendar: calendar) else {
            return []
        }

        let dayMask = UInt8(ServiceDayMask.forDate(departureDate, calendar: calendar))
        let comps = calendar.dateComponents([.hour, .minute, .second], from: departureDate)
        let querySec = (comps.hour ?? 0) * 3600 + (comps.minute ?? 0) * 60 + (comps.second ?? 0)
        let startOfDay = calendar.startOfDay(for: departureDate)
        let startOfDayUnix = Int64(startOfDay.timeIntervalSince1970.rounded())

        let calStartDay = timetable.calendarStartDate.map { calendar.startOfDay(for: $0) }
        let dayOffset: Int? = calStartDay.flatMap { calendar.dateComponents([.day], from: $0, to: startOfDay).day }

        var yesterdayStartUnix: Int64?
        var yesterdayMask: UInt8?
        var yesterdayOffset: Int?
        if querySec < 2 * 3600, let yesterday = calendar.date(byAdding: .day, value: -1, to: departureDate) {
            let yStart = calendar.startOfDay(for: yesterday)
            yesterdayStartUnix = Int64(yStart.timeIntervalSince1970.rounded())
            yesterdayMask = UInt8(ServiceDayMask.forDate(yesterday, calendar: calendar))
            yesterdayOffset = calStartDay.flatMap { calendar.dateComponents([.day], from: $0, to: yStart).day }
        }

        let rtInput: RustRealtimeInput? = realtime.map { rt in
            let seqDelays = rt.stopDelaysBySequence.mapValues { perSeq in
                Dictionary(uniqueKeysWithValues: perSeq.map { (String($0.key), $0.value) })
            }
            let seqTimes = rt.stopTimesBySequence.mapValues { perSeq in
                Dictionary(uniqueKeysWithValues: perSeq.map { (String($0.key), $0.value) })
            }
            return RustRealtimeInput(
                tripDelaysSec: rt.tripDelaysSec,
                stopDelaysByTrip: rt.stopDelaysByTrip,
                stopDelaysBySequence: seqDelays,
                stopTimesBySequence: seqTimes,
                skippedStopsByTrip: rt.skippedStopsByTrip.mapValues { Array($0) },
                cancelledTripIds: Array(rt.cancelledTripIds),
                stopLiveDepartures: rt.stopLiveDepartures
            )
        }

        let devInput: RustDeviationsInput? = deviations.map { dev in
            var activeRoutes: [String: String?] = [:]
            var blockedStops: [String: [String]] = [:]
            for (routeId, summary) in dev.byRoute {
                if summary.hasActiveDeviation {
                    activeRoutes[routeId] = summary.shortReason
                }
                let blocked = summary.suspendedStopIds.union(summary.skippedStopIds)
                if !blocked.isEmpty {
                    blockedStops[routeId] = Array(blocked)
                }
            }
            return RustDeviationsInput(activeRoutes: activeRoutes, blockedStopsByRoute: blockedStops)
        }

        let request = RustPlanRequest(
            originLat: origin.latitude,
            originLon: origin.longitude,
            originName: originName,
            destLat: destination.latitude,
            destLon: destination.longitude,
            destName: destinationName,
            querySec: querySec,
            startOfDayUnix: startOfDayUnix,
            dayMask: dayMask,
            dayOffset: dayOffset,
            yesterdayStartOfDayUnix: yesterdayStartUnix,
            yesterdayDayMask: yesterdayMask,
            yesterdayDayOffset: yesterdayOffset,
            timeMode: timeMode.rawValue,
            preferLessWalking: preferLessWalking,
            avoidDeviations: avoidDeviations,
            maxTransfers: maxTransfers,
            realtime: rtInput,
            deviations: devInput
        )

        guard let reqData = try? JSONEncoder().encode(request) else { return [] }

        let responseData: Data? = handle.withPointer { ptr in
            reqData.withUnsafeBytes { rawBuf in
                guard let reqBase = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return nil }
                var outLen = 0
                guard let outPtr = deviato_raptor_plan(ptr, reqBase, rawBuf.count, &outLen), outLen > 0 else {
                    return nil
                }
                defer { deviato_raptor_free_bytes(outPtr, outLen) }
                return Data(bytes: outPtr, count: outLen)
            }
        }

        guard let responseData,
              let decoded = try? JSONDecoder().decode(RustPlanResponse.self, from: responseData) else {
            return []
        }

        return decoded.options.map { $0.toTripOption() }
    }

    public static func stopDepartures(
        handle: RustTimetableHandle,
        stopId: String,
        lines: [TransitLine],
        directionId: Int?,
        defaultHeadsign: String,
        referenceDate: Date,
        calendarStartDate: Date?,
        skippedStopIds: Set<String>,
        calendar: Calendar = TimeFormatterUtil.turinCalendar
    ) -> [ScheduledDepartureRun] {
        let comps = calendar.dateComponents([.hour, .minute], from: referenceDate)
        let refMinute = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let todayStart = calendar.startOfDay(for: referenceDate)
        let calStartDay = calendarStartDate.map { calendar.startOfDay(for: $0) }
        let todayOffset = calStartDay.flatMap { calendar.dateComponents([.day], from: $0, to: todayStart).day }

        var queries: [RustStopDepartureDayQuery] = [
            RustStopDepartureDayQuery(
                startOfDayUnix: Int64(todayStart.timeIntervalSince1970.rounded()),
                dayMask: UInt8(ServiceDayMask.forDate(referenceDate, calendar: calendar)),
                dayOffset: todayOffset,
                baseMin: refMinute
            ),
        ]
        if refMinute < 120, let yesterday = calendar.date(byAdding: .day, value: -1, to: referenceDate) {
            let yStart = calendar.startOfDay(for: yesterday)
            let yOffset = calStartDay.flatMap { calendar.dateComponents([.day], from: $0, to: yStart).day }
            queries.append(
                RustStopDepartureDayQuery(
                    startOfDayUnix: Int64(yStart.timeIntervalSince1970.rounded()),
                    dayMask: UInt8(ServiceDayMask.forDate(yesterday, calendar: calendar)),
                    dayOffset: yOffset,
                    baseMin: refMinute + 1440
                )
            )
        }

        let request = RustStopDeparturesRequest(
            stopId: stopId,
            routeIds: lines.map(\.routeId),
            shortNames: lines.map(\.shortName),
            directionId: directionId,
            defaultHeadsign: defaultHeadsign,
            skippedStopIds: Array(skippedStopIds),
            queries: queries
        )
        guard let reqData = try? JSONEncoder().encode(request) else { return [] }

        let responseData: Data? = handle.withPointer { ptr in
            reqData.withUnsafeBytes { rawBuf in
                guard let reqBase = rawBuf.bindMemory(to: UInt8.self).baseAddress else { return nil }
                var outLen = 0
                guard let outPtr = deviato_raptor_stop_departures(ptr, reqBase, rawBuf.count, &outLen), outLen > 0 else {
                    return nil
                }
                defer { deviato_raptor_free_bytes(outPtr, outLen) }
                return Data(bytes: outPtr, count: outLen)
            }
        }

        guard let responseData,
              let decoded = try? JSONDecoder().decode(RustStopDeparturesResponse.self, from: responseData) else {
            return []
        }

        return decoded.runs.map { $0.toScheduledDepartureRun() }
    }
}

// MARK: - FFI Wire Codecs

private struct RustRealtimeInput: Encodable {
    let tripDelaysSec: [String: Int]
    let stopDelaysByTrip: [String: [String: Int]]
    let stopDelaysBySequence: [String: [String: Int]]
    let stopTimesBySequence: [String: [String: Int64]]
    let skippedStopsByTrip: [String: [String]]
    let cancelledTripIds: [String]
    let stopLiveDepartures: [String: [String: [Int]]]
}

private struct RustDeviationsInput: Encodable {
    let activeRoutes: [String: String?]
    let blockedStopsByRoute: [String: [String]]
}

private struct RustPlanRequest: Encodable {
    let originLat: Double
    let originLon: Double
    let originName: String
    let destLat: Double
    let destLon: Double
    let destName: String
    let querySec: Int
    let startOfDayUnix: Int64
    let dayMask: UInt8
    let dayOffset: Int?
    let yesterdayStartOfDayUnix: Int64?
    let yesterdayDayMask: UInt8?
    let yesterdayDayOffset: Int?
    let timeMode: String
    let preferLessWalking: Bool
    let avoidDeviations: Bool
    let maxTransfers: Int
    let realtime: RustRealtimeInput?
    let deviations: RustDeviationsInput?
}

private struct RustPlanResponse: Decodable {
    let options: [RustOutputOption]
}

private struct RustOutputOption: Decodable {
    let id: String
    let legs: [RustOutputLeg]
    let totalDurationSeconds: Int
    let totalWalkMeters: Double
    let transfers: Int
    let hasAnyDeviation: Bool
    let hasSkippedStop: Bool
    let scoreMinutes: Double
    let departureUnix: Int64
    let arrivalUnix: Int64

    func toTripOption() -> TripOption {
        TripOption(
            id: id,
            legs: legs.map { $0.toTripLeg() },
            totalDurationSeconds: totalDurationSeconds,
            totalWalkMeters: totalWalkMeters,
            transfers: transfers,
            hasAnyDeviation: hasAnyDeviation,
            hasSkippedStop: hasSkippedStop,
            scoreMinutes: scoreMinutes,
            departureTime: Date(timeIntervalSince1970: TimeInterval(departureUnix)),
            arrivalTime: Date(timeIntervalSince1970: TimeInterval(arrivalUnix))
        )
    }
}

private struct RustOutputLeg: Decodable {
    let type: String
    let fromName: String
    let toName: String
    let fromStop: RustOutputStop?
    let toStop: RustOutputStop?
    let line: RustOutputLine?
    let alternativeLines: [RustOutputLine]
    let directionId: Int?
    let headsign: String?
    let pointsLat: [Double]
    let pointsLon: [Double]
    let distanceMeters: Double
    let durationSeconds: Int
    let waitSeconds: Int
    let scheduledDepartureUnix: Int64?
    let scheduledArrivalUnix: Int64?
    let departureTimeLabel: String?
    let stopCount: Int
    let isRealtime: Bool
    let realtimeDelaySeconds: Int?
    let isMetroStatic: Bool
    let hasDeviation: Bool
    let deviationSummary: String?
    let upcomingDepartures: [RustOutputUpcomingDeparture]

    func toTripLeg() -> TripLeg {
        let coords = zip(pointsLat, pointsLon).map { GeoCoordinate(latitude: $0.0, longitude: $0.1) }
        return TripLeg(
            type: type == "walk" ? .walk : .transit,
            fromName: fromName,
            toName: toName,
            fromStop: fromStop?.toTransitStop(),
            toStop: toStop?.toTransitStop(),
            line: line?.toTransitLine(),
            alternativeLines: alternativeLines.map { $0.toTransitLine() },
            directionId: directionId,
            headsign: headsign,
            points: coords,
            distanceMeters: distanceMeters,
            durationSeconds: durationSeconds,
            waitSeconds: waitSeconds,
            scheduledDeparture: scheduledDepartureUnix.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            scheduledArrival: scheduledArrivalUnix.map { Date(timeIntervalSince1970: TimeInterval($0)) },
            departureTimeLabel: departureTimeLabel,
            stopCount: stopCount,
            isRealtime: isRealtime,
            realtimeDelaySeconds: realtimeDelaySeconds,
            isMetroStatic: isMetroStatic,
            hasDeviation: hasDeviation,
            deviationSummary: deviationSummary,
            upcomingDepartures: upcomingDepartures.map { $0.toUpcomingDeparture() }
        )
    }
}

private struct RustOutputStop: Decodable {
    let id: String
    let code: String?
    let name: String
    let lat: Double
    let lon: Double

    func toTransitStop() -> TransitStop {
        TransitStop(
            id: id,
            code: code,
            name: name,
            coordinate: GeoCoordinate(latitude: lat, longitude: lon)
        )
    }
}

private struct RustOutputLine: Decodable {
    let routeId: String
    let shortName: String
    let longName: String?
    let colorHex: String?
    let routeType: Int?

    func toTransitLine() -> TransitLine {
        TransitLine(
            routeId: routeId,
            shortName: shortName,
            longName: longName,
            colorHex: colorHex,
            routeType: routeType
        )
    }
}

private struct RustStopDepartureDayQuery: Encodable {
    let startOfDayUnix: Int64
    let dayMask: UInt8
    let dayOffset: Int?
    let baseMin: Int
}

private struct RustStopDeparturesRequest: Encodable {
    let stopId: String
    let routeIds: [String]
    let shortNames: [String]
    let directionId: Int?
    let defaultHeadsign: String
    let skippedStopIds: [String]
    let queries: [RustStopDepartureDayQuery]
}

private struct RustStopDeparturesResponse: Decodable {
    let runs: [RustOutputDepartureRun]
}

private struct RustOutputDepartureRun: Decodable {
    let id: String
    let departureUnix: Int64
    let timeLabel: String
    let headsign: String
    let stops: [RustOutputDepartureStopTime]

    func toScheduledDepartureRun() -> ScheduledDepartureRun {
        ScheduledDepartureRun(
            id: id,
            departureDate: Date(timeIntervalSince1970: TimeInterval(departureUnix)),
            timeLabel: timeLabel,
            isRealtime: false,
            headsign: headsign,
            stops: stops.map { $0.toDepartureStopTime() }
        )
    }
}

private struct RustOutputDepartureStopTime: Decodable {
    let stop: RustOutputStop
    let stopIndex: Int
    let scheduledUnix: Int64
    let timeLabel: String
    let isBoardingStop: Bool
    let isBeforeBoarding: Bool
    let isSkipped: Bool

    func toDepartureStopTime() -> DepartureStopTime {
        DepartureStopTime(
            stop: stop.toTransitStop(),
            stopIndex: stopIndex,
            scheduledTime: Date(timeIntervalSince1970: TimeInterval(scheduledUnix)),
            timeLabel: timeLabel,
            isRealtime: false,
            isBoardingStop: isBoardingStop,
            isBeforeBoarding: isBeforeBoarding,
            isSkipped: isSkipped
        )
    }
}

private struct RustOutputUpcomingDeparture: Decodable {
    let timeLabel: String
    let departureUnix: Int64
    let isRealtime: Bool
    let isSelected: Bool

    func toUpcomingDeparture() -> UpcomingDeparture {
        UpcomingDeparture(
            timeLabel: timeLabel,
            departureDate: Date(timeIntervalSince1970: TimeInterval(departureUnix)),
            isRealtime: isRealtime,
            isSelected: isSelected
        )
    }
}
