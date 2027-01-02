import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Protocol enabling mock live feeds in unit tests.
public protocol GTTLiveArrivalsFetching: Sendable {
    func fetchStopArrivals(stopCode: String, stopId: String?) async throws -> StopArrivalsResponse
    func fetchTripUpdatesOverlay() async -> RealtimeDelayOverlay
}

public extension GTTLiveArrivalsFetching {
    func fetchTripUpdatesOverlay() async -> RealtimeDelayOverlay {
        .empty
    }
}

/// GTFS-Realtime `trip_update.aspx` overlay for RAPTOR.
/// Metro M1 (`isMetro`) is always excluded and remains strictly on static GTFS schedules.
public struct RealtimeDelayOverlay: Sendable, Equatable {
    public let tripDelaysSec: [String: Int]
    public let stopDelaysByTrip: [String: [String: Int]]
    public let stopDelaysBySequence: [String: [Int: Int]]
    public let stopTimesBySequence: [String: [Int: Int64]]
    public let skippedStopsByTrip: [String: Set<String>]
    public let cancelledTripIds: Set<String>
    public let stopLiveDepartures: [String: [String: [Int]]]
    public let fetchedAt: Date

    public static let empty = RealtimeDelayOverlay(
        tripDelaysSec: [:],
        stopDelaysByTrip: [:],
        stopDelaysBySequence: [:],
        stopTimesBySequence: [:],
        skippedStopsByTrip: [:],
        cancelledTripIds: [],
        stopLiveDepartures: [:],
        fetchedAt: .distantPast
    )

    public init(
        tripDelaysSec: [String: Int],
        stopDelaysByTrip: [String: [String: Int]],
        stopDelaysBySequence: [String: [Int: Int]] = [:],
        stopTimesBySequence: [String: [Int: Int64]] = [:],
        skippedStopsByTrip: [String: Set<String>] = [:],
        cancelledTripIds: Set<String>,
        stopLiveDepartures: [String: [String: [Int]]] = [:],
        fetchedAt: Date = Date()
    ) {
        self.tripDelaysSec = tripDelaysSec
        self.stopDelaysByTrip = stopDelaysByTrip
        self.stopDelaysBySequence = stopDelaysBySequence
        self.stopTimesBySequence = stopTimesBySequence
        self.skippedStopsByTrip = skippedStopsByTrip
        self.cancelledTripIds = cancelledTripIds
        self.stopLiveDepartures = stopLiveDepartures
        self.fetchedAt = fetchedAt
    }

    public var isEmpty: Bool {
        tripDelaysSec.isEmpty &&
        stopDelaysByTrip.isEmpty &&
        stopDelaysBySequence.isEmpty &&
        stopTimesBySequence.isEmpty &&
        skippedStopsByTrip.isEmpty &&
        cancelledTripIds.isEmpty &&
        stopLiveDepartures.isEmpty
    }

    public func withStopLiveDepartures(_ map: [String: [String: [Int]]]) -> RealtimeDelayOverlay {
        RealtimeDelayOverlay(
            tripDelaysSec: tripDelaysSec,
            stopDelaysByTrip: stopDelaysByTrip,
            stopDelaysBySequence: stopDelaysBySequence,
            stopTimesBySequence: stopTimesBySequence,
            skippedStopsByTrip: skippedStopsByTrip,
            cancelledTripIds: cancelledTripIds,
            stopLiveDepartures: map,
            fetchedAt: fetchedAt
        )
    }

    public func delaySeconds(for pattern: TimetablePattern, trip: TimetableTrip, stopId: String) -> Int? {
        if pattern.isMetro { return nil }
        if let perStop = stopDelaysByTrip[trip.tripId], let d = perStop[stopId] {
            return d
        }
        return tripDelaysSec[trip.tripId]
    }

    public func isCancelled(pattern: TimetablePattern, trip: TimetableTrip) -> Bool {
        if pattern.isMetro { return false }
        return cancelledTripIds.contains(trip.tripId)
    }

    public func isStopSkipped(pattern: TimetablePattern, trip: TimetableTrip, stopId: String) -> Bool {
        if pattern.isMetro { return false }
        return skippedStopsByTrip[trip.tripId]?.contains(stopId) ?? false
    }
}

/// Client for GTT real-time stop arrivals (`getTransitiOld`) and GTFS-RT vehicle positions (Protobuf).
public struct GTTLiveClient: GTTLiveArrivalsFetching, Sendable {
    private let session: URLSession

    public init(session: URLSession? = nil) {
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 10
            config.timeoutIntervalForResource = 15
            config.httpAdditionalHeaders = ["User-Agent": GTTConfig.userAgent]
            self.session = URLSession(configuration: config)
        }
    }

    // MARK: - Stop Arrivals (JSON)

    private static var turinCalendar: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "Europe/Rome") ?? TimeZone(secondsFromGMT: 3600)!
        return cal
    }

    public func fetchStopArrivals(stopCode: String, stopId: String? = nil) async throws -> StopArrivalsResponse {
        let clean = stopCode.trimmingCharacters(in: .whitespacesAndNewlines)
        let encoded = clean.addingPercentEncoding(withAllowedCharacters: .urlQueryAllowed) ?? clean
        let urlString = "\(GTTConfig.transitiPalinaBaseURL)&palina=\(encoded)&bacino=U&realtime=true&get_param=value"
        guard let url = URL(string: urlString) else {
            return StopArrivalsResponse(stopCode: clean, stopId: stopId, lines: [])
        }
        var request = URLRequest(url: url, timeoutInterval: 10)
        request.setValue(GTTConfig.userAgent, forHTTPHeaderField: "User-Agent")

        let (data, _) = try await session.data(for: request)
        return Self.parseStopArrivalsJSON(data, stopCode: clean, stopId: stopId, now: Date(), calendar: Self.turinCalendar)
    }

    public static func parseStopArrivalsJSON(
        _ data: Data,
        stopCode: String,
        stopId: String? = nil,
        now: Date = Date(),
        calendar: Calendar = .current
    ) -> StopArrivalsResponse {
        guard let text = String(data: data, encoding: .utf8)?
            .trimmingCharacters(in: .whitespacesAndNewlines),
              !text.isEmpty,
              text != "null",
              let rawArray = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else {
            return StopArrivalsResponse(stopCode: stopCode, stopId: stopId, lines: [], fetchedAt: now)
        }

        var lines: [LineArrivals] = []
        for item in rawArray {
            guard let linea = (item["Linea"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines),
                  !linea.isEmpty else {
                continue
            }
            let alias = (item["LineaAlias"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let direzione = (item["Direzione"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let direzioneBreve = (item["DirezioneBreve"] as? String)?.trimmingCharacters(in: .whitespacesAndNewlines)
            let avviso = (item["Avviso"] as? Bool) ?? false

            var rtTimes: [String] = []
            if let rawRT = item["PassaggiRT"] as? [Any] {
                for r in rawRT {
                    if let s = (r as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                        rtTimes.append(s)
                    }
                }
            }

            var prTimes: [String] = []
            if let rawPR = item["PassaggiPR"] as? [Any] {
                for p in rawPR {
                    if let s = (p as? String)?.trimmingCharacters(in: .whitespacesAndNewlines), !s.isEmpty {
                        prTimes.append(s)
                    }
                }
            } else if let rawStr = item["Passaggi"] as? String {
                for part in rawStr.split(separator: ";") {
                    let s = part.trimmingCharacters(in: .whitespacesAndNewlines)
                    if !s.isEmpty { prTimes.append(s) }
                }
            }

            let rtPastCutoff = now.addingTimeInterval(-60)
            let prPastCutoff = now.addingTimeInterval(-30)

            var seenRT = Set<String>()
            var keptRT: [(orario: String, date: Date?)] = []
            for rt in rtTimes where seenRT.insert(rt).inserted {
                let d = StopArrival(orario: rt, isRealtime: true).date(relativeTo: now, calendar: calendar)
                if let d, d < rtPastCutoff { continue }
                keptRT.append((rt, d))
            }

            var seenPR = Set<String>()
            var keptPR: [(orario: String, date: Date?)] = []
            for pr in prTimes where seenPR.insert(pr).inserted {
                let d = StopArrival(orario: pr, isRealtime: false).date(relativeTo: now, calendar: calendar)
                if let d, d < prPastCutoff { continue }
                keptPR.append((pr, d))
            }

            // Compute dynamic headway-bounded tolerance for 1-to-1 RT <-> PR matching
            // so a delayed/early live vehicle consumes its own scheduled slot without
            // swallowing adjacent genuine scheduled departures on high-frequency lines.
            let sortedPRDates = keptPR.compactMap(\.date).sorted()
            var minGapMin: Double?
            if sortedPRDates.count >= 2 {
                for idx in 1..<sortedPRDates.count {
                    let gap = sortedPRDates[idx].timeIntervalSince(sortedPRDates[idx - 1]) / 60.0
                    if gap >= 2.0 {
                        minGapMin = minGapMin.map { min($0, gap) } ?? gap
                    }
                }
            }
            let toleranceSec = (minGapMin.map { min(12.0, max(4.0, $0 * 0.6)) } ?? 10.0) * 60.0

            struct MatchPair {
                let rtIdx: Int
                let prIdx: Int
                let deltaSec: TimeInterval
            }
            var pairs: [MatchPair] = []
            for (rIdx, rt) in keptRT.enumerated() {
                for (pIdx, pr) in keptPR.enumerated() {
                    if rt.orario == pr.orario {
                        pairs.append(MatchPair(rtIdx: rIdx, prIdx: pIdx, deltaSec: 0))
                    } else if let rd = rt.date, let pd = pr.date {
                        let delta = abs(rd.timeIntervalSince(pd))
                        if delta <= toleranceSec {
                            pairs.append(MatchPair(rtIdx: rIdx, prIdx: pIdx, deltaSec: delta))
                        }
                    }
                }
            }
            pairs.sort { $0.deltaSec < $1.deltaSec }

            var matchedRT = Set<Int>()
            var consumedPR = Set<Int>()
            for pair in pairs {
                if !matchedRT.contains(pair.rtIdx) && !consumedPR.contains(pair.prIdx) {
                    matchedRT.insert(pair.rtIdx)
                    consumedPR.insert(pair.prIdx)
                }
            }

            var arrivals: [StopArrival] = []
            for rt in keptRT {
                arrivals.append(StopArrival(orario: rt.orario, isRealtime: true))
            }
            for (pIdx, pr) in keptPR.enumerated() where !consumedPR.contains(pIdx) {
                arrivals.append(StopArrival(orario: pr.orario, isRealtime: false))
            }

            arrivals.sort { lhs, rhs in
                let dl = lhs.date(relativeTo: now, calendar: calendar) ?? .distantFuture
                let dr = rhs.date(relativeTo: now, calendar: calendar) ?? .distantFuture
                if dl != dr { return dl < dr }
                if lhs.isRealtime != rhs.isRealtime { return lhs.isRealtime }
                return lhs.orario < rhs.orario
            }

            lines.append(
                LineArrivals(
                    linea: linea,
                    lineaAlias: alias,
                    direzione: direzione,
                    direzioneBreve: direzioneBreve,
                    avviso: avviso,
                    passaggi: arrivals
                )
            )
        }

        return StopArrivalsResponse(stopCode: stopCode, stopId: stopId, lines: lines, fetchedAt: now)
    }

    // MARK: - Live Trip Updates (GTFS-RT Protobuf)

    public func fetchTripUpdatesOverlay() async -> RealtimeDelayOverlay {
        var request = URLRequest(url: GTTConfig.tripUpdatesURL, timeoutInterval: 10)
        request.setValue(GTTConfig.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await session.data(for: request),
              let http = response as? HTTPURLResponse,
              http.statusCode == 200,
              !data.isEmpty else {
            return .empty
        }
        return Self.parseTripUpdatesProtobuf(data, now: Date())
    }

    /// Minimal pure-Swift wire-format Protobuf parser for GTFS-RT `FeedMessage` -> `TripUpdate`.
    public static func parseTripUpdatesProtobuf(_ data: Data, now: Date = Date()) -> RealtimeDelayOverlay {
        var reader = ProtoReader(bytes: [UInt8](data))
        var tripDelays: [String: Int] = [:]
        var stopDelays: [String: [String: Int]] = [:]
        var stopDelaysBySeq: [String: [Int: Int]] = [:]
        var stopTimesBySeq: [String: [Int: Int64]] = [:]
        var skippedStops: [String: Set<String>] = [:]
        var cancelled: Set<String> = []

        while let (field, wire) = reader.readTag() {
            if field == 2 && wire == 2, let entityBytes = reader.readLengthDelimited() {
                parseTripUpdateEntity(
                    entityBytes,
                    tripDelays: &tripDelays,
                    stopDelays: &stopDelays,
                    stopDelaysBySeq: &stopDelaysBySeq,
                    stopTimesBySeq: &stopTimesBySeq,
                    skippedStops: &skippedStops,
                    cancelled: &cancelled
                )
            } else {
                reader.skip(wireType: wire)
            }
        }

        return RealtimeDelayOverlay(
            tripDelaysSec: tripDelays,
            stopDelaysByTrip: stopDelays,
            stopDelaysBySequence: stopDelaysBySeq,
            stopTimesBySequence: stopTimesBySeq,
            skippedStopsByTrip: skippedStops,
            cancelledTripIds: cancelled,
            fetchedAt: now
        )
    }

    private static func parseTripUpdateEntity(
        _ bytes: [UInt8],
        tripDelays: inout [String: Int],
        stopDelays: inout [String: [String: Int]],
        stopDelaysBySeq: inout [String: [Int: Int]],
        stopTimesBySeq: inout [String: [Int: Int64]],
        skippedStops: inout [String: Set<String>],
        cancelled: inout Set<String>
    ) {
        var reader = ProtoReader(bytes: bytes)
        while let (field, wire) = reader.readTag() {
            if field == 3 && wire == 2, let tuBytes = reader.readLengthDelimited() {
                parseTripUpdate(
                    tuBytes,
                    tripDelays: &tripDelays,
                    stopDelays: &stopDelays,
                    stopDelaysBySeq: &stopDelaysBySeq,
                    stopTimesBySeq: &stopTimesBySeq,
                    skippedStops: &skippedStops,
                    cancelled: &cancelled
                )
            } else {
                reader.skip(wireType: wire)
            }
        }
    }

    private static func parseTripUpdate(
        _ bytes: [UInt8],
        tripDelays: inout [String: Int],
        stopDelays: inout [String: [String: Int]],
        stopDelaysBySeq: inout [String: [Int: Int]],
        stopTimesBySeq: inout [String: [Int: Int64]],
        skippedStops: inout [String: Set<String>],
        cancelled: inout Set<String>
    ) {
        var reader = ProtoReader(bytes: bytes)
        var tripId = ""
        var isCanceled = false
        var headerDelay: Int?
        var rawStopUpdates: [[UInt8]] = []

        while let (field, wire) = reader.readTag() {
            switch (field, wire) {
            case (1, 2): // TripDescriptor
                if let tdBytes = reader.readLengthDelimited() {
                    let td = parseTripDescriptorFull(tdBytes)
                    tripId = td.tripId ?? ""
                    // TripDescriptor.ScheduleRelationship.CANCELED == 3
                    if td.scheduleRelationship == 3 {
                        isCanceled = true
                    }
                }
            case (2, 2): // repeated StopTimeUpdate
                if let stuBytes = reader.readLengthDelimited() {
                    rawStopUpdates.append(stuBytes)
                }
            case (5, 0): // TripUpdate.delay (int32)
                if let d = reader.readInt32() {
                    headerDelay = d
                }
            default:
                reader.skip(wireType: wire)
            }
        }

        guard !tripId.isEmpty else { return }
        if isCanceled {
            cancelled.insert(tripId)
            return
        }
        if let headerDelay {
            tripDelays[tripId] = headerDelay
        }

        var perStop: [String: Int] = [:]
        var perSeqDelay: [Int: Int] = [:]
        var perSeqTime: [Int: Int64] = [:]
        var skipped: Set<String> = []
        var lastKnownDelay = headerDelay

        for stuBytes in rawStopUpdates {
            let stu = parseStopTimeUpdate(stuBytes)
            // StopTimeUpdate.ScheduleRelationship.SKIPPED == 1
            if stu.scheduleRelationship == 1 {
                if !stu.stopId.isEmpty {
                    skipped.insert(stu.stopId)
                }
                continue
            }
            if let seq = stu.stopSequence, let absTime = stu.departureTime ?? stu.arrivalTime {
                perSeqTime[seq] = absTime
            }
            let effectiveDelay = stu.departureDelay ?? stu.arrivalDelay ?? lastKnownDelay
            if let d = effectiveDelay {
                lastKnownDelay = d
                if !stu.stopId.isEmpty {
                    perStop[stu.stopId] = d
                }
                if let seq = stu.stopSequence {
                    perSeqDelay[seq] = d
                }
                if tripDelays[tripId] == nil {
                    tripDelays[tripId] = d
                }
            }
        }

        if !perStop.isEmpty {
            stopDelays[tripId] = perStop
        }
        if !perSeqDelay.isEmpty {
            stopDelaysBySeq[tripId] = perSeqDelay
        }
        if !perSeqTime.isEmpty {
            stopTimesBySeq[tripId] = perSeqTime
        }
        if !skipped.isEmpty {
            skippedStops[tripId] = skipped
        }
    }

    private static func parseTripDescriptorFull(_ bytes: [UInt8]) -> (tripId: String?, routeId: String, scheduleRelationship: Int?) {
        var reader = ProtoReader(bytes: bytes)
        var tripId: String?
        var routeId = ""
        var schedRel: Int?
        while let (field, wire) = reader.readTag() {
            switch (field, wire) {
            case (1, 2):
                let s = reader.readString() ?? ""
                if !s.isEmpty { tripId = s }
            case (4, 0):
                if let v = reader.readVarint() { schedRel = Int(v) }
            case (5, 2):
                routeId = reader.readString() ?? ""
            default:
                reader.skip(wireType: wire)
            }
        }
        return (tripId, routeId, schedRel)
    }

    private static func parseStopTimeUpdate(_ bytes: [UInt8]) -> (
        stopSequence: Int?,
        stopId: String,
        arrivalDelay: Int?,
        arrivalTime: Int64?,
        departureDelay: Int?,
        departureTime: Int64?,
        scheduleRelationship: Int?
    ) {
        var reader = ProtoReader(bytes: bytes)
        var stopSequence: Int?
        var stopId = ""
        var arrDelay: Int?
        var arrTime: Int64?
        var depDelay: Int?
        var depTime: Int64?
        var schedRel: Int?
        while let (field, wire) = reader.readTag() {
            switch (field, wire) {
            case (1, 0): // stop_sequence
                if let v = reader.readVarint() { stopSequence = Int(v) }
            case (2, 2): // arrival (StopTimeEvent)
                if let evBytes = reader.readLengthDelimited() {
                    let ev = parseStopTimeEvent(evBytes)
                    arrDelay = ev.delay
                    arrTime = ev.time
                }
            case (3, 2): // departure (StopTimeEvent)
                if let evBytes = reader.readLengthDelimited() {
                    let ev = parseStopTimeEvent(evBytes)
                    depDelay = ev.delay
                    depTime = ev.time
                }
            case (4, 2): // stop_id
                stopId = reader.readString() ?? ""
            case (5, 0): // schedule_relationship
                if let v = reader.readVarint() { schedRel = Int(v) }
            default:
                reader.skip(wireType: wire)
            }
        }
        return (stopSequence, stopId, arrDelay, arrTime, depDelay, depTime, schedRel)
    }

    private static func parseStopTimeEvent(_ bytes: [UInt8]) -> (delay: Int?, time: Int64?) {
        var reader = ProtoReader(bytes: bytes)
        var delay: Int?
        var time: Int64?
        while let (field, wire) = reader.readTag() {
            switch (field, wire) {
            case (1, 0):
                delay = reader.readInt32()
            case (2, 0):
                if let v = reader.readVarint() {
                    time = Int64(bitPattern: v)
                }
            default:
                reader.skip(wireType: wire)
            }
        }
        return (delay, time)
    }

    // MARK: - Live Vehicles (GTFS-RT Protobuf)

    public func fetchVehicles(routeId: String? = nil) async throws -> VehicleSnapshot {
        var request = URLRequest(url: GTTConfig.vehiclesURL, timeoutInterval: 12)
        request.setValue(GTTConfig.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: request)
        return Self.parseVehiclePositionsProtobuf(data, routeId: routeId, now: Date())
    }

    /// Fetches live vehicles for MULTIPLE routes in a single network request (e.g. all legs of an itinerary).
    public func fetchVehicles(routeIds: Set<String>) async throws -> VehicleSnapshot {
        var request = URLRequest(url: GTTConfig.vehiclesURL, timeoutInterval: 12)
        request.setValue(GTTConfig.userAgent, forHTTPHeaderField: "User-Agent")
        let (data, _) = try await session.data(for: request)
        let all = Self.parseVehiclePositionsProtobuf(data, routeId: nil, now: Date())
        guard !routeIds.isEmpty else { return all }
        let normalizedTargets = Set(routeIds.map { RouteKeyNormalizer.normalize($0) })
        let filtered = all.matching.filter { obs in
            normalizedTargets.contains(RouteKeyNormalizer.normalize(obs.routeId))
        }
        return VehicleSnapshot(matching: filtered, totalInFeed: all.totalInFeed)
    }

    /// Minimal pure-Swift wire-format Protobuf parser for GTFS-RT `FeedMessage` -> `VehiclePosition`.
    /// Filters Null Island coordinates outside the Turin bounding box and normalizes GTT route codes.
    public static func parseVehiclePositionsProtobuf(
        _ data: Data,
        routeId: String? = nil,
        now: Date = Date()
    ) -> VehicleSnapshot {
        var reader = ProtoReader(bytes: [UInt8](data))
        var totalInFeed = 0
        var matching: [VehicleObservation] = []

        while let (field, wire) = reader.readTag() {
            if field == 2 && wire == 2, let entityBytes = reader.readLengthDelimited() {
                if let obs = parseFeedEntity(entityBytes, now: now) {
                    guard obs.coordinate.isPlausibleInTurin else { continue }
                    totalInFeed += 1
                    if let target = routeId {
                        if RouteKeyNormalizer.matches(obs.routeId, target) {
                            matching.append(obs)
                        }
                    } else {
                        matching.append(obs)
                    }
                }
            } else {
                reader.skip(wireType: wire)
            }
        }

        return VehicleSnapshot(matching: matching, totalInFeed: totalInFeed)
    }

    private static func parseFeedEntity(_ bytes: [UInt8], now: Date) -> VehicleObservation? {
        var reader = ProtoReader(bytes: bytes)
        var entityId = ""
        var vehicleBytes: [UInt8]?

        while let (field, wire) = reader.readTag() {
            switch (field, wire) {
            case (1, 2):
                entityId = reader.readString() ?? ""
            case (4, 2):
                vehicleBytes = reader.readLengthDelimited()
            default:
                reader.skip(wireType: wire)
            }
        }

        guard let vehicleBytes else { return nil }
        return parseVehiclePosition(vehicleBytes, fallbackId: entityId, now: now)
    }

    private static func parseVehiclePosition(_ bytes: [UInt8], fallbackId: String, now: Date) -> VehicleObservation? {
        var reader = ProtoReader(bytes: bytes)
        var routeId = ""
        var tripId: String?
        var lat: Double?
        var lon: Double?
        var bearing: Double?
        var vehicleId = fallbackId
        var seenAt = now

        while let (field, wire) = reader.readTag() {
            switch (field, wire) {
            case (1, 2): // TripDescriptor
                if let tripBytes = reader.readLengthDelimited() {
                    let parsed = parseTripDescriptor(tripBytes)
                    tripId = parsed.tripId
                    routeId = parsed.routeId
                }
            case (2, 2): // Position
                if let posBytes = reader.readLengthDelimited() {
                    let parsed = parsePosition(posBytes)
                    lat = parsed.lat
                    lon = parsed.lon
                    bearing = parsed.bearing
                }
            case (5, 0): // timestamp (uint64)
                if let ts = reader.readVarint(), ts > 0 {
                    seenAt = Date(timeIntervalSince1970: TimeInterval(ts))
                }
            case (8, 2): // VehicleDescriptor
                if let vBytes = reader.readLengthDelimited() {
                    let parsedId = parseVehicleId(vBytes)
                    if !parsedId.isEmpty { vehicleId = parsedId }
                }
            default:
                reader.skip(wireType: wire)
            }
        }

        guard let lat, let lon else { return nil }
        return VehicleObservation(
            vehicleId: vehicleId.isEmpty ? UUID().uuidString : vehicleId,
            routeId: routeId,
            coordinate: GeoCoordinate(latitude: lat, longitude: lon),
            seenAt: seenAt,
            tripId: tripId,
            bearing: bearing
        )
    }

    private static func parseTripDescriptor(_ bytes: [UInt8]) -> (tripId: String?, routeId: String) {
        var reader = ProtoReader(bytes: bytes)
        var tripId: String?
        var routeId = ""
        while let (field, wire) = reader.readTag() {
            switch (field, wire) {
            case (1, 2):
                let s = reader.readString() ?? ""
                if !s.isEmpty { tripId = s }
            case (5, 2):
                routeId = reader.readString() ?? ""
            default:
                reader.skip(wireType: wire)
            }
        }
        return (tripId, routeId)
    }

    private static func parsePosition(_ bytes: [UInt8]) -> (lat: Double?, lon: Double?, bearing: Double?) {
        var reader = ProtoReader(bytes: bytes)
        var lat: Double?
        var lon: Double?
        var bearing: Double?
        while let (field, wire) = reader.readTag() {
            switch (field, wire) {
            case (1, 5):
                if let f = reader.readFloat32() { lat = Double(f) }
            case (2, 5):
                if let f = reader.readFloat32() { lon = Double(f) }
            case (3, 5):
                if let f = reader.readFloat32() { bearing = Double(f) }
            default:
                reader.skip(wireType: wire)
            }
        }
        return (lat, lon, bearing)
    }

    private static func parseVehicleId(_ bytes: [UInt8]) -> String {
        var reader = ProtoReader(bytes: bytes)
        while let (field, wire) = reader.readTag() {
            if field == 1 && wire == 2 {
                return reader.readString() ?? ""
            }
            reader.skip(wireType: wire)
        }
        return ""
    }
}

/// Tiny Protobuf wire-format reader with bounds checking.
private struct ProtoReader {
    let bytes: [UInt8]
    var pos: Int = 0

    mutating func readTag() -> (fieldNumber: Int, wireType: Int)? {
        guard let v = readVarint() else { return nil }
        return (Int(v >> 3), Int(v & 0x7))
    }

    mutating func readVarint() -> UInt64? {
        var result: UInt64 = 0
        var shift: UInt64 = 0
        while pos < bytes.count {
            let byte = bytes[pos]
            pos += 1
            result |= UInt64(byte & 0x7F) << shift
            if (byte & 0x80) == 0 {
                return result
            }
            shift += 7
            if shift >= 64 { return nil }
        }
        return nil
    }

    mutating func readInt32() -> Int? {
        guard let v = readVarint() else { return nil }
        return Int(Int32(bitPattern: UInt32(truncatingIfNeeded: v)))
    }

    mutating func readLengthDelimited() -> [UInt8]? {
        guard let len64 = readVarint() else { return nil }
        let len = Int(len64)
        guard len >= 0, pos + len <= bytes.count else { return nil }
        let slice = Array(bytes[pos..<(pos + len)])
        pos += len
        return slice
    }

    mutating func readString() -> String? {
        guard let raw = readLengthDelimited() else { return nil }
        return String(bytes: raw, encoding: .utf8)
    }

    mutating func readFloat32() -> Float? {
        guard pos + 4 <= bytes.count else { return nil }
        var bits: UInt32 = 0
        bits |= UInt32(bytes[pos])
        bits |= UInt32(bytes[pos + 1]) << 8
        bits |= UInt32(bytes[pos + 2]) << 16
        bits |= UInt32(bytes[pos + 3]) << 24
        pos += 4
        return Float(bitPattern: bits)
    }

    mutating func skip(wireType: Int) {
        switch wireType {
        case 0: _ = readVarint()
        case 1: pos = min(bytes.count, pos + 8)
        case 2: _ = readLengthDelimited()
        case 5: pos = min(bytes.count, pos + 4)
        default: pos = bytes.count
        }
    }
}
