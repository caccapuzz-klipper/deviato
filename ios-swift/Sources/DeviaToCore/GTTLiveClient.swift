import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// Protocol enabling mock live feeds in unit tests.
public protocol GTTLiveArrivalsFetching: Sendable {
    func fetchStopArrivals(stopCode: String, stopId: String?) async throws -> StopArrivalsResponse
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
        return Self.parseStopArrivalsJSON(data, stopCode: clean, stopId: stopId, now: Date())
    }

    public static func parseStopArrivalsJSON(
        _ data: Data,
        stopCode: String,
        stopId: String? = nil,
        now: Date = Date()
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

            var seen = Set<String>()
            var arrivals: [StopArrival] = []
            for rt in rtTimes where seen.insert(rt).inserted {
                arrivals.append(StopArrival(orario: rt, isRealtime: true))
            }
            for pr in prTimes where seen.insert(pr).inserted {
                arrivals.append(StopArrival(orario: pr, isRealtime: false))
            }
            arrivals.sort { $0.orario < $1.orario }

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
