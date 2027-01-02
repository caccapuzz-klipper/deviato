import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

public enum DataRepositoryError: Error, Sendable {
    case notFound(String)
    case httpError(Int)
    case invalidJSON(String)
    case unreachable(String)
}

/// Thread-safe repository for published GTT data with automatic primary -> fallback failover
/// and on-disk offline cache.
public actor GTTDataRepository {
    private let primaryBaseURL: URL
    private let fallbackBaseURL: URL
    private let cacheDirectory: URL
    private let session: URLSession

    private var cachedIndex: (feed: String?, generatedAt: Date, lines: [TransitLine])?
    private var cachedStopIndex: StopIndex?
    private var cachedShapes: [String: [RouteShape]] = [:]
    private var cachedStatuses: [String: LineStatus] = [:]
    private var cachedTimetable: TimetableBundle?
    private var cachedDeviations: NetworkDeviationsSummary?
    private var cachedStrikes: [StrikeNotice]?

    public init(
        primaryBaseURL: URL = GTTConfig.primaryDataURL,
        fallbackBaseURL: URL = GTTConfig.fallbackDataURL,
        cacheDirectory: URL? = nil,
        session: URLSession? = nil
    ) {
        self.primaryBaseURL = primaryBaseURL
        self.fallbackBaseURL = fallbackBaseURL
        if let cacheDirectory {
            self.cacheDirectory = cacheDirectory
        } else {
            let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
                ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            self.cacheDirectory = support.appendingPathComponent("DeviaToCache", isDirectory: true)
        }
        if let session {
            self.session = session
        } else {
            let config = URLSessionConfiguration.default
            config.timeoutIntervalForRequest = 20
            config.timeoutIntervalForResource = 35
            config.httpAdditionalHeaders = ["User-Agent": GTTConfig.userAgent]
            self.session = URLSession(configuration: config)
        }
    }

    public static func safeFileName(routeId: String) -> String {
        let allowed = CharacterSet.alphanumerics.union(CharacterSet(charactersIn: "_-"))
        let cleaned = routeId.unicodeScalars.map { allowed.contains($0) ? Character($0) : "_" }
        return String(cleaned) + ".json"
    }

    // MARK: - Public API

    public func loadLineIndex(forceRefresh: Bool = false) async throws -> (feed: String?, generatedAt: Date, lines: [TransitLine]) {
        if !forceRefresh, let cachedIndex { return cachedIndex }
        let data = try await fetchWithFallback(path: "indice.json", forceRefresh: forceRefresh)
        let parsed = try Self.parseLineIndex(data)
        cachedIndex = parsed
        return parsed
    }

    public func loadStopIndex(forceRefresh: Bool = false) async throws -> StopIndex {
        if !forceRefresh, let cachedStopIndex { return cachedStopIndex }
        let data = try await fetchWithFallback(path: "fermate.json", forceRefresh: forceRefresh)
        let lineOrder: [String: Int]
        if let idx = cachedIndex {
            lineOrder = Dictionary(uniqueKeysWithValues: idx.lines.enumerated().map { ($1.routeId, $0) })
        } else {
            lineOrder = [:]
        }
        let parsed = try Self.parseStopIndex(data, lineOrder: lineOrder)
        cachedStopIndex = parsed
        return parsed
    }

    public func loadShapes(routeId: String, forceRefresh: Bool = false) async throws -> [RouteShape] {
        if !forceRefresh, let shapes = cachedShapes[routeId] { return shapes }
        let path = "percorsi/\(Self.safeFileName(routeId: routeId))"
        let data = try await fetchWithFallback(path: path, forceRefresh: forceRefresh)
        let (_, shapes) = try Self.parseRouteShapes(data)
        cachedShapes[routeId] = shapes
        return shapes
    }

    public func loadLineStatus(line: TransitLine, forceRefresh: Bool = false) async throws -> LineStatus {
        if !forceRefresh, let status = cachedStatuses[line.routeId] { return status }
        let shapes = try await loadShapes(routeId: line.routeId, forceRefresh: forceRefresh)
        let path = "stato/\(Self.safeFileName(routeId: line.routeId))"
        let reports: [LineDeviationReport]
        do {
            let data = try await fetchWithFallback(path: path, forceRefresh: forceRefresh)
            reports = Self.parseDeviationReports(data, shapes: shapes)
        } catch DataRepositoryError.notFound {
            reports = []
        } catch {
            reports = []
        }
        let status = LineStatus(line: line, shapes: shapes, reports: reports, checkedAt: Date())
        cachedStatuses[line.routeId] = status
        return status
    }

    public func loadDeviationsSummary(forceRefresh: Bool = false) async -> NetworkDeviationsSummary? {
        if !forceRefresh, let cachedDeviations { return cachedDeviations }
        guard let data = try? await fetchWithFallback(path: "deviazioni_attive.json", forceRefresh: forceRefresh),
              let summary = try? Self.parseDeviationsSummary(data) else {
            return cachedDeviations
        }
        cachedDeviations = summary
        return summary
    }

    public func loadTimetable(forceRefresh: Bool = false) async -> TimetableBundle? {
        if !forceRefresh, let cachedTimetable { return cachedTimetable }
        guard let gzData = try? await fetchWithFallback(path: "orari.bin.gz", forceRefresh: forceRefresh, timeout: 40) else {
            return cachedTimetable
        }
        if let bundle = TimetableBundle.fromRawTimetableData(gzData, calendar: TimeFormatterUtil.turinCalendar) {
            cachedTimetable = bundle
            return bundle
        }
        let isGzip = gzData.count >= 2 &&
            gzData[gzData.startIndex] == 0x1f &&
            gzData[gzData.index(after: gzData.startIndex)] == 0x8b
        let jsonData: Data
        if isGzip {
            guard let decompressed = try? GzipCodec.decompress(gzData) else {
                return cachedTimetable
            }
            jsonData = decompressed
        } else {
            jsonData = gzData
        }
        guard let bundle = try? TimetableBundle.fromJSONData(jsonData, calendar: TimeFormatterUtil.turinCalendar) else {
            return cachedTimetable
        }
        cachedTimetable = bundle
        return bundle
    }

    public func loadStrikes(forceRefresh: Bool = false) async -> [StrikeNotice] {
        if !forceRefresh, let cachedStrikes { return cachedStrikes }
        guard let data = try? await fetchWithFallback(path: "scioperi.json", forceRefresh: forceRefresh) else {
            return cachedStrikes ?? []
        }
        let parsed = Self.parseStrikes(data)
        cachedStrikes = parsed
        return parsed
    }

    public func clearMemoryCache() {
        cachedShapes.removeAll()
        cachedStatuses.removeAll()
        cachedDeviations = nil
        cachedTimetable = nil
        cachedStrikes = nil
    }

    // MARK: - Network + Disk Cache

    private static func cacheTTL(for path: String) -> TimeInterval {
        if path.hasPrefix("stato/") || path == "deviazioni_attive.json" {
            return 10 * 60
        }
        if path == "orari.bin.gz" {
            return 12 * 3600
        }
        return 6 * 3600
    }

    private func fetchWithFallback(path: String, forceRefresh: Bool, timeout: TimeInterval = 20) async throws -> Data {
        if !forceRefresh, let disk = readDiskCache(path: path, allowExpired: false) {
            return disk
        }

        let candidates = [primaryBaseURL, fallbackBaseURL]
        var lastError: Error = DataRepositoryError.notFound(path)

        for base in candidates {
            let url = base.appendingPathComponent(path)
            var request = URLRequest(url: url, timeoutInterval: timeout)
            request.setValue(GTTConfig.userAgent, forHTTPHeaderField: "User-Agent")

            do {
                let (data, response) = try await session.data(for: request)
                guard let http = response as? HTTPURLResponse else {
                    lastError = DataRepositoryError.unreachable("Non-HTTP response")
                    continue
                }
                if http.statusCode == 200 && !data.isEmpty {
                    writeDiskCache(data: data, path: path)
                    return data
                }
                if http.statusCode == 404 {
                    lastError = DataRepositoryError.notFound(path)
                    continue
                }
                lastError = DataRepositoryError.httpError(http.statusCode)
            } catch {
                lastError = DataRepositoryError.unreachable(error.localizedDescription)
            }
        }

        if let disk = readDiskCache(path: path, allowExpired: true) {
            return disk
        }
        throw lastError
    }

    private func cacheFileURL(for path: String) -> URL {
        cacheDirectory.appendingPathComponent(path)
    }

    private func readDiskCache(path: String, allowExpired: Bool = false) -> Data? {
        let url = cacheFileURL(for: path)
        if !allowExpired {
            let values = try? url.resourceValues(forKeys: [.contentModificationDateKey])
            if let modDate = values?.contentModificationDate,
               Date().timeIntervalSince(modDate) > Self.cacheTTL(for: path) {
                return nil
            }
        }
        return try? Data(contentsOf: url)
    }

    private func writeDiskCache(data: Data, path: String) {
        let url = cacheFileURL(for: path)
        let dir = url.deletingLastPathComponent()
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try? data.write(to: url, options: .atomic)
    }

    // MARK: - Parsers (matching FormatoPubblicato v1)

    public static func parseLineIndex(_ data: Data) throws -> (feed: String?, generatedAt: Date, lines: [TransitLine]) {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawLines = obj["linee"] as? [[String: Any]] else {
            throw DataRepositoryError.invalidJSON("indice.json")
        }
        let feed = obj["feed"] as? String
        let generatedAt = TimeFormatterUtil.parseISO8601(obj["generato"] as? String) ?? Date()
        let lines = rawLines.compactMap(parseLineDict).sorted(by: TransitLine.compare)
        return (feed: feed, generatedAt: generatedAt, lines: lines)
    }

    public static func parseStopIndex(_ data: Data, lineOrder: [String: Int] = [:]) throws -> StopIndex {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DataRepositoryError.invalidJSON("fermate.json")
        }
        let feed = obj["feed"] as? String

        var headsigns: [String: [Int: String]] = [:]
        if let rawCaps = obj["capolinea"] as? [String: [String: Any]] {
            for (routeId, dirMap) in rawCaps {
                var parsedDir: [Int: String] = [:]
                for (k, v) in dirMap {
                    if let d = Int(k), let s = v as? String {
                        parsedDir[d] = s
                    }
                }
                headsigns[routeId] = parsedDir
            }
        }

        var stops: [SearchableStop] = []
        if let rawStops = obj["fermate"] as? [String: [String: Any]] {
            stops.reserveCapacity(rawStops.count)
            for (stopId, dict) in rawStops {
                guard let stop = parseStopDict(id: stopId, dict: dict) else { continue }
                var passages: [RoutePassage] = []
                if let rawPass = dict["l"] as? [[Any]] {
                    for entry in rawPass where entry.count == 2 {
                        if let r = entry[0] as? String, let d = (entry[1] as? NSNumber)?.intValue {
                            passages.append(RoutePassage(routeId: r, directionId: d))
                        }
                    }
                }
                passages.sort { a, b in
                    let oa = lineOrder[a.routeId] ?? Int.max
                    let ob = lineOrder[b.routeId] ?? Int.max
                    if oa != ob { return oa < ob }
                    if a.routeId != b.routeId { return a.routeId < b.routeId }
                    return a.directionId < b.directionId
                }
                stops.append(SearchableStop(stop: stop, passages: passages))
            }
        }

        return StopIndex(feed: feed, stops: stops, headsigns: headsigns)
    }

    public static func parseRouteShapes(_ data: Data) throws -> (line: TransitLine, shapes: [RouteShape]) {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let lineDict = obj["linea"] as? [String: Any],
              let line = parseLineDict(lineDict),
              let rawShapes = obj["percorsi"] as? [[String: Any]] else {
            throw DataRepositoryError.invalidJSON("percorsi/<linea>.json")
        }

        var stopsById: [String: TransitStop] = [:]
        if let rawStops = obj["fermate"] as? [String: [String: Any]] {
            for (stopId, dict) in rawStops {
                if let s = parseStopDict(id: stopId, dict: dict) {
                    stopsById[stopId] = s
                }
            }
        }

        let shapes: [RouteShape] = rawShapes.compactMap { s in
            guard let shapeId = s["id"] as? String,
                  let dir = (s["dir"] as? NSNumber)?.intValue else { return nil }
            let headsign = s["capolinea"] as? String ?? ""
            let tripCount = (s["corse"] as? NSNumber)?.intValue ?? 0
            let encoded = s["punti"] as? String ?? ""
            let points = PolylineCodec.decode(encoded, precision: 6)
            let stopIds = (s["fermate"] as? [String]) ?? []
            let stops = stopIds.compactMap { stopsById[$0] }
            return RouteShape(
                shapeId: shapeId,
                routeId: line.routeId,
                directionId: dir,
                headsign: headsign,
                tripCount: tripCount,
                points: points,
                stops: stops
            )
        }
        return (line: line, shapes: shapes)
    }

    public static func parseDeviationReports(_ data: Data, shapes: [RouteShape]) -> [LineDeviationReport] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawReports = obj["avvisi"] as? [[String: Any]] else {
            return []
        }

        var stopsById: [String: TransitStop] = [:]
        for shape in shapes {
            for s in shape.stops {
                stopsById[s.id] = s
            }
        }
        if let rawStops = obj["fermate"] as? [String: [String: Any]] {
            for (stopId, dict) in rawStops {
                if let s = parseStopDict(id: stopId, dict: dict) {
                    stopsById[stopId] = s
                }
            }
        }

        let shapeIds = Set(shapes.map(\.shapeId))
        return rawReports.compactMap { r in
            guard let shapeId = r["percorso"] as? String,
                  shapeIds.contains(shapeId),
                  let noticeDict = r["avviso"] as? [String: Any] else { return nil }

            let notice = DeviationNotice(
                id: noticeDict["id"] as? String ?? UUID().uuidString,
                source: noticeDict["fonte"] as? String ?? "alerts",
                headline: noticeDict["titolo"] as? String,
                text: noticeDict["testo"] as? String ?? "",
                reason: noticeDict["motivo"] as? String,
                effect: noticeDict["effetto"] as? String,
                validFrom: TimeFormatterUtil.parseISO8601(noticeDict["dal"] as? String),
                validUntil: TimeFormatterUtil.parseISO8601(noticeDict["al"] as? String),
                sourceURL: noticeDict["url"] as? String
            )

            let deviatedGeometry: [GeoCoordinate]?
            if let encoded = r["geometria"] as? String, !encoded.isEmpty {
                let pts = PolylineCodec.decode(encoded, precision: 6)
                deviatedGeometry = pts.isEmpty ? nil : pts
            } else {
                deviatedGeometry = nil
            }

            var skipped = Set<String>()
            if let impact = r["impatto"] as? [String: Any],
               let impactedStops = impact["fermate"] as? [[String: Any]] {
                for s in impactedStops {
                    if let sid = s["id"] as? String,
                       let stato = s["stato"] as? String,
                       stato == "skipped" || stato == "declaredSuspended" {
                        skipped.insert(sid)
                    }
                }
            }

            let alongIds = (r["sulPercorso"] as? [String]) ?? []
            let alongStops = alongIds.compactMap { stopsById[$0] }

            return LineDeviationReport(
                shapeId: shapeId,
                confidence: r["affidabilita"] as? String ?? "soloTesto",
                notice: notice,
                deviatedGeometry: deviatedGeometry,
                skippedStopIds: skipped,
                stopsAlongDeviation: alongStops
            )
        }
    }

    public static func parseStrikes(_ data: Data) -> [StrikeNotice] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any],
              let rawList = obj["scioperi"] as? [[String: Any]] else {
            return []
        }
        return rawList.compactMap { item -> StrikeNotice? in
            guard let inizio = item["inizio"] as? String, !inizio.isEmpty else { return nil }
            let fine = (item["fine"] as? String).flatMap { $0.isEmpty ? nil : $0 } ?? inizio
            return StrikeNotice(
                startDate: inizio,
                endDate: fine,
                unions: (item["sindacati"] as? String) ?? "",
                sector: (item["settore"] as? String) ?? "",
                category: (item["categoria"] as? String) ?? "",
                modality: (item["modalita"] as? String) ?? "",
                relevance: (item["rilevanza"] as? String) ?? "",
                region: (item["regione"] as? String) ?? "",
                province: (item["provincia"] as? String) ?? "",
                notes: (item["note"] as? String).flatMap { $0.isEmpty ? nil : $0 }
            )
        }
    }

    public static func parseDeviationsSummary(_ data: Data) throws -> NetworkDeviationsSummary {
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else {
            throw DataRepositoryError.invalidJSON("deviazioni_attive.json")
        }
        let feed = obj["feed"] as? String
        let gen = TimeFormatterUtil.parseISO8601(obj["gen"] as? String) ?? Date()
        var byRoute: [String: RouteDeviationSummary] = [:]
        if let rawLines = obj["linee"] as? [String: [String: Any]] {
            for (routeId, dict) in rawLines {
                byRoute[routeId] = RouteDeviationSummary(
                    routeId: dict["r"] as? String ?? routeId,
                    hasActiveDeviation: dict["dev"] as? Bool ?? false,
                    suspendedStopIds: Set((dict["sosp"] as? [String]) ?? []),
                    skippedStopIds: Set((dict["salt"] as? [String]) ?? []),
                    shortReason: dict["motivo"] as? String
                )
            }
        }
        return NetworkDeviationsSummary(feed: feed, generatedAt: gen, byRoute: byRoute)
    }

    private static func parseLineDict(_ dict: [String: Any]) -> TransitLine? {
        guard let id = dict["id"] as? String,
              let shortName = dict["nome"] as? String else { return nil }
        return TransitLine(
            routeId: id,
            shortName: shortName,
            longName: dict["lungo"] as? String,
            colorHex: dict["colore"] as? String,
            routeType: (dict["tipo"] as? NSNumber)?.intValue,
            sortOrder: (dict["ordine"] as? NSNumber)?.intValue
        )
    }

    private static func parseStopDict(id: String, dict: [String: Any]) -> TransitStop? {
        guard let rawPos = dict["p"] as? [Any],
              rawPos.count >= 2,
              let lat = (rawPos[0] as? NSNumber)?.doubleValue,
              let lon = (rawPos[1] as? NSNumber)?.doubleValue else {
            return nil
        }
        let code = (dict["c"] as? String).flatMap { $0.isEmpty ? nil : $0 }
        let name = dict["n"] as? String ?? ""
        return TransitStop(
            id: id,
            code: code,
            name: name,
            coordinate: GeoCoordinate(latitude: lat, longitude: lon)
        )
    }
}
