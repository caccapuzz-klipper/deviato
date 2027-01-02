import Foundation

/// High-level trip planner orchestrator:
/// 1. Uses RAPTOR on `orari.bin.gz` (14-day calendar-aware, GTFS-RT `trip_update.aspx`,
///    max 2 transfers, Metro M1 1200m static, `arriveBy` & `avoidDeviations`)
///    or falls back to direct/1-transfer/2-transfer routing over `fermate.json` + real shapes.
/// 2. Slices exact GTFS road geometries from `percorsi/<routeId>.json` via `PolylineSlicer`.
/// 3. Attaches active deviation warnings from `stato/<routeId>.json`.
/// 4. Runs two-phase live transfer verification via `TransferConnectionVerifier`.
public actor TripPlannerService {
    private let repository: GTTDataRepository
    private let liveClient: any GTTLiveArrivalsFetching
    private let raptor = RaptorRouter()
    private let verifier = TransferConnectionVerifier()
    private var cachedOverlay: RealtimeDelayOverlay?

    public init(repository: GTTDataRepository, liveClient: any GTTLiveArrivalsFetching = GTTLiveClient()) {
        self.repository = repository
        self.liveClient = liveClient
    }

    private func loadRealtimeOverlay(nearNow: Bool) async -> RealtimeDelayOverlay? {
        guard nearNow else { return nil }
        if let cachedOverlay, Date().timeIntervalSince(cachedOverlay.fetchedAt) < 30 {
            return cachedOverlay
        }
        let fetched = await liveClient.fetchTripUpdatesOverlay()
        if !fetched.isEmpty {
            cachedOverlay = fetched
            return fetched
        }
        return cachedOverlay
    }

    public func planTrips(
        from origin: GeoCoordinate,
        originName: String = "La tua posizione",
        to destination: GeoCoordinate,
        destinationName: String = "Destinazione",
        at date: Date = Date(),
        timeMode: QueryTimeMode = .departNow,
        preferLessWalking: Bool = false,
        avoidDeviations: Bool = false,
        includeScheduledTrips: Bool = true,
        calendar: Calendar = TimeFormatterUtil.turinCalendar
    ) async -> [TripOption] {
        let isNearNow = timeMode == .departNow || abs(date.timeIntervalSinceNow) <= 45 * 60
        let isImmediateNow = timeMode != .arriveBy && abs(date.timeIntervalSinceNow) <= 20 * 60
        async let deviationsTask = repository.loadDeviationsSummary()
        async let timetableTask = repository.loadTimetable()
        async let overlayTask = loadRealtimeOverlay(nearNow: isNearNow)
        async let prewarmTask = prewarmNearbyOriginLiveStops(
            around: origin,
            preferLessWalking: preferLessWalking,
            enabled: isImmediateNow,
            date: date,
            calendar: calendar
        )

        let deviations = await deviationsTask
        let timetable = await timetableTask
        let realtimeOverlay = await overlayTask
        let prewarm = await prewarmTask
        let effectiveOverlay: RealtimeDelayOverlay? = if isImmediateNow && !prewarm.stopLiveDepartures.isEmpty {
            (realtimeOverlay ?? .empty).withStopLiveDepartures(prewarm.stopLiveDepartures)
        } else {
            realtimeOverlay
        }
        var options: [TripOption] = []

        if let timetable {
            options = raptor.plan(
                from: origin,
                originName: originName,
                to: destination,
                destinationName: destinationName,
                at: date,
                timeMode: timeMode,
                timetable: timetable,
                realtime: effectiveOverlay,
                deviations: deviations,
                preferLessWalking: preferLessWalking,
                avoidDeviations: avoidDeviations,
                maxTransfers: GTTConfig.maxTransfers,
                calendar: calendar
            )
        }

        if options.isEmpty {
            options = await fallbackPlanFromStops(
                from: origin,
                originName: originName,
                to: destination,
                destinationName: destinationName,
                at: date,
                deviations: deviations,
                preferLessWalking: preferLessWalking,
                avoidDeviations: avoidDeviations,
                calendar: calendar
            )
        }

        guard !options.isEmpty else { return [] }

        let topCandidates = selectTopCandidates(from: options, limit: 18)

        // Hydrate real road polylines & deviation status for all candidates IN PARALLEL.
        let enriched: [TripOption] = await withTaskGroup(of: (Int, TripOption).self) { group in
            for (idx, opt) in topCandidates.enumerated() {
                group.addTask {
                    let hydrated = await self.hydrateGeometryAndStatus(option: opt, at: date, avoidDeviations: avoidDeviations)
                    return (idx, hydrated)
                }
            }
            var pairs: [(Int, TripOption)] = []
            for await pair in group { pairs.append(pair) }
            return pairs.sorted { $0.0 < $1.0 }.map(\.1)
        }

        // Run parallel stop-arrivals prefetch + two-phase live verification + missed-transfer re-routing
        // for departures close to "now" (<= 20 min) and not in arriveBy mode.
        let verified: [TripOption]
        if isImmediateNow {
            var cache = await prefetchStopArrivals(for: enriched, existing: prewarm.cache)
            var liveVerified: [TripOption] = []
            for opt in enriched {
                let res = await verifier.verify(
                    option: opt,
                    liveClient: liveClient,
                    now: date,
                    includeScheduledTrips: includeScheduledTrips,
                    cache: cache,
                    calendar: calendar
                )
                cache = res.cache
                var candidate = res.option
                if let timetable,
                   let rerouted = await rerouteIfTransferMissed(
                       option: candidate,
                       originDate: date,
                       destination: destination,
                       destinationName: destinationName,
                       timetable: timetable,
                       realtimeOverlay: effectiveOverlay,
                       deviations: deviations,
                       preferLessWalking: preferLessWalking,
                       avoidDeviations: avoidDeviations,
                       includeScheduledTrips: includeScheduledTrips,
                       cache: &cache,
                       calendar: calendar
                   ) {
                    candidate = rerouted
                }
                if includeScheduledTrips || !candidate.hasNoUpcomingFirstDeparture {
                    liveVerified.append(candidate)
                }
            }
            verified = liveVerified
        } else {
            verified = enriched
        }

        let deduplicated = raptor.deduplicateAndSort(verified)
        return raptor.pruneDominatedOptions(deduplicated)
    }

    private func prewarmNearbyOriginLiveStops(
        around origin: GeoCoordinate,
        preferLessWalking: Bool,
        enabled: Bool,
        date: Date,
        calendar: Calendar
    ) async -> (cache: [String: StopArrivalsResponse], stopLiveDepartures: [String: [String: [Int]]]) {
        guard enabled, let stopIdx = try? await repository.loadStopIndex() else {
            return ([:], [:])
        }
        let walkRadius = preferLessWalking ? 450.0 : GTTConfig.defaultWalkRadiusMeters
        var nearby: [(stop: TransitStop, code: String, dist: Double)] = []
        for item in stopIdx.stops {
            guard let code = item.stop.code, !code.isEmpty else { continue }
            let isMetroOnly = !item.passages.isEmpty && item.passages.allSatisfy {
                $0.routeId == "METROU" || $0.routeId == "M1"
            }
            if isMetroOnly { continue }
            let d = origin.distance(to: item.stop.coordinate)
            if d <= walkRadius {
                nearby.append((item.stop, code, d))
            }
        }
        nearby.sort { $0.dist < $1.dist }
        let selected = Array(nearby.prefix(8))
        guard !selected.isEmpty else { return ([:], [:]) }

        var cache: [String: StopArrivalsResponse] = [:]
        var idByCode: [String: String] = [:]
        await withTaskGroup(of: (String, String, StopArrivalsResponse)?.self) { group in
            for target in selected where idByCode[target.code] == nil {
                idByCode[target.code] = target.stop.id
                group.addTask {
                    guard let res = await self.fetchStopArrivalsWithTimeout(
                        code: target.code,
                        stopId: target.stop.id,
                        timeoutMs: 2500
                    ) else {
                        return nil
                    }
                    return (target.code, target.stop.id, res)
                }
            }
            for await item in group {
                if let (code, _, res) = item {
                    cache[code] = res
                }
            }
        }

        let dayStart = calendar.startOfDay(for: date)
        var stopLiveDepartures: [String: [String: [Int]]] = [:]
        for (code, resp) in cache {
            guard let stopId = resp.stopId ?? idByCode[code] else { continue }
            var byLine: [String: [Int]] = [:]
            for lineArr in resp.lines {
                let norm = RouteKeyNormalizer.normalize(lineArr.linea)
                var secs: [Int] = []
                for arrival in lineArr.passaggi where arrival.isRealtime {
                    if let depDate = arrival.date(relativeTo: date, calendar: calendar) {
                        let sec = Int(depDate.timeIntervalSince(dayStart).rounded())
                        if sec >= 0 && sec <= 28 * 3600 {
                            secs.append(sec)
                        }
                    }
                }
                if !secs.isEmpty {
                    byLine[norm, default: []].append(contentsOf: secs)
                }
            }
            if !byLine.isEmpty {
                stopLiveDepartures[stopId] = byLine
            }
        }
        return (cache, stopLiveDepartures)
    }

    private func fetchStopArrivalsWithTimeout(code: String, stopId: String, timeoutMs: Int = 4500) async -> StopArrivalsResponse? {
        let client = liveClient
        return await withTaskGroup(of: StopArrivalsResponse?.self) { group in
            group.addTask {
                try? await client.fetchStopArrivals(stopCode: code, stopId: stopId)
            }
            group.addTask {
                try? await Task.sleep(for: .milliseconds(timeoutMs))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
    }

    private func prefetchStopArrivals(for options: [TripOption], existing: [String: StopArrivalsResponse] = [:]) async -> [String: StopArrivalsResponse] {
        var targets: [String: String] = [:]
        for opt in options {
            for leg in opt.transitLegs where !leg.isMetroStatic {
                if let stop = leg.fromStop, let code = stop.code, !code.isEmpty, existing[code] == nil, targets[code] == nil {
                    targets[code] = stop.id
                }
            }
        }
        guard !targets.isEmpty else { return existing }

        var cache = existing
        await withTaskGroup(of: (String, StopArrivalsResponse)?.self) { group in
            for (code, stopId) in targets {
                group.addTask {
                    guard let res = await self.fetchStopArrivalsWithTimeout(code: code, stopId: stopId) else {
                        return nil
                    }
                    return (code, res)
                }
            }
            for await pair in group {
                if let (code, res) = pair {
                    cache[code] = res
                }
            }
        }
        return cache
    }

    private func rerouteIfTransferMissed(
        option: TripOption,
        originDate: Date,
        destination: GeoCoordinate,
        destinationName: String,
        timetable: TimetableBundle,
        realtimeOverlay: RealtimeDelayOverlay?,
        deviations: NetworkDeviationsSummary?,
        preferLessWalking: Bool,
        avoidDeviations: Bool,
        includeScheduledTrips: Bool,
        cache: inout [String: StopArrivalsResponse],
        calendar: Calendar
    ) async -> TripOption? {
        guard option.transfers >= 1 else { return nil }

        // Find the first missed transfer leg with long wait (> 12 min) or no live departure.
        var missedLegIndex: Int?
        var missedCheck: TransferConnectionCheck?
        var seenTransit = 0
        for (idx, leg) in option.legs.enumerated() where leg.type == .transit {
            seenTransit += 1
            if seenTransit >= 2, let check = leg.transferCheck, check.status == .missed {
                let isLongOrMissing = (check.matchedDeparture == nil) || ((check.marginMinutes ?? 0) > 12)
                if isLongOrMissing {
                    missedLegIndex = idx
                    missedCheck = check
                    break
                }
            }
        }
        guard let missedIdx = missedLegIndex,
              let check = missedCheck,
              let origArr = option.arrivalTime else {
            return nil
        }

        let transferCoord = check.transferStop.coordinate
        let transferArrival = check.estimatedArrivalAtTransfer
        let tailOptions = raptor.plan(
            from: transferCoord,
            originName: check.transferStop.name,
            to: destination,
            destinationName: destinationName,
            at: transferArrival,
            timeMode: .departAt,
            timetable: timetable,
            realtime: realtimeOverlay,
            deviations: deviations,
            preferLessWalking: preferLessWalking,
            avoidDeviations: avoidDeviations,
            maxTransfers: 1,
            calendar: calendar
        )
        guard !tailOptions.isEmpty else { return nil }

        let topTails = Array(tailOptions.prefix(4))
        var hydratedTails: [TripOption] = []
        for t in topTails {
            hydratedTails.append(await hydrateGeometryAndStatus(option: t, at: transferArrival, avoidDeviations: avoidDeviations))
        }
        cache = await prefetchStopArrivals(for: hydratedTails, existing: cache)

        let prefixLegs = Array(option.legs[..<missedIdx])
        let usedKeys = Set(prefixLegs.compactMap { $0.line?.normalizedKey })
        let usedRouteIds = Set(prefixLegs.compactMap { $0.line?.routeId })

        var bestReplacement: TripOption?
        for tail in hydratedTails where !tail.transitLegs.isEmpty {
            let reusesPrefixLine = tail.transitLegs.contains { leg in
                guard let line = leg.line else { return false }
                return usedKeys.contains(line.normalizedKey) || usedRouteIds.contains(line.routeId)
            }
            if reusesPrefixLine {
                continue
            }
            let verifiedTail = await verifier.verify(
                option: tail,
                liveClient: liveClient,
                now: transferArrival,
                includeScheduledTrips: includeScheduledTrips,
                cache: cache,
                calendar: calendar
            )
            cache = verifiedTail.cache
            let candTail = verifiedTail.option
            guard let tailArr = candTail.arrivalTime,
                  tailArr <= origArr.addingTimeInterval(-4 * 60),
                  !candTail.hasNoUpcomingFirstDeparture else {
                continue
            }
            var combinedLegs = prefixLegs
            if let lastPrefix = combinedLegs.last,
               lastPrefix.type == .walk,
               let firstTail = candTail.legs.first,
               firstTail.type == .walk {
                let mergedWalk = TripLeg(
                    id: "\(lastPrefix.id)-m-\(firstTail.id)",
                    type: .walk,
                    fromName: lastPrefix.fromName,
                    toName: firstTail.toName,
                    fromStop: lastPrefix.fromStop,
                    toStop: firstTail.toStop,
                    points: lastPrefix.points + firstTail.points,
                    distanceMeters: lastPrefix.distanceMeters + firstTail.distanceMeters,
                    durationSeconds: lastPrefix.durationSeconds + firstTail.durationSeconds
                )
                combinedLegs[combinedLegs.count - 1] = mergedWalk
                combinedLegs.append(contentsOf: candTail.legs.dropFirst())
            } else {
                combinedLegs.append(contentsOf: candTail.legs)
            }
            let transitCount = combinedLegs.filter { $0.type == .transit }.count
            guard transitCount > 0, let depTime = option.departureTime else { continue }
            let totalSec = max(60, Int(tailArr.timeIntervalSince(depTime)))
            let totalWalk = combinedLegs.filter { $0.type == .walk }.reduce(0.0) { $0 + $1.distanceMeters }
            let anyDev = combinedLegs.contains { $0.hasDeviation }
            let anySkip = combinedLegs.contains { $0.hasSkippedStop }
            let devWeight = avoidDeviations ? GTTConfig.avoidDeviationsPenaltyMinutes : GTTConfig.deviationBasePenaltyMinutes
            let walkWeight = preferLessWalking ? 35.0 : 140.0
            let waitQueryMin = max(0.0, depTime.timeIntervalSince(originDate) / 60.0)
            let newTransfers = max(0, transitCount - 1)
            let score = Double(totalSec) / 60.0
                + waitQueryMin * 0.45
                + Double(newTransfers) * 4.0
                + totalWalk / walkWeight
                + (anyDev ? devWeight : 0.0)
                + (anySkip ? 35.0 : 0.0)
            let candidate = TripOption(
                id: "\(option.id)-rr-\(Int(tailArr.timeIntervalSince1970))",
                legs: combinedLegs,
                totalDurationSeconds: totalSec,
                totalWalkMeters: totalWalk,
                transfers: newTransfers,
                hasAnyDeviation: anyDev,
                hasSkippedStop: anySkip,
                scoreMinutes: score,
                departureTime: depTime,
                arrivalTime: tailArr
            )
            if bestReplacement == nil || candidate.scoreMinutes < bestReplacement!.scoreMinutes {
                bestReplacement = candidate
            }
        }
        return bestReplacement
    }

    private func selectTopCandidates(from options: [TripOption], limit: Int = 12) -> [TripOption] {
        guard options.count > limit else { return options }
        var selected = Array(options.prefix(limit))
        let existingTwoTransfers = selected.filter { $0.transfers == 2 }.count
        let desiredTwoTransfers = 3
        if existingTwoTransfers >= desiredTwoTransfers {
            return selected
        }
        let cutoffScore = (selected.last?.scoreMinutes ?? .infinity) + 6.0
        let extraTwoTransfers = Array(
            options.dropFirst(limit)
                .filter { $0.transfers == 2 && $0.scoreMinutes <= cutoffScore }
                .prefix(desiredTwoTransfers - existingTwoTransfers)
        )
        guard !extraTwoTransfers.isEmpty else { return selected }

        var needed = extraTwoTransfers.count
        for i in stride(from: selected.count - 1, through: 0, by: -1) where needed > 0 {
            if selected[i].transfers != 2 {
                selected.remove(at: i)
                needed -= 1
            }
        }
        selected.append(contentsOf: extraTwoTransfers)
        return selected.sorted { lhs, rhs in
            if lhs.scoreMinutes != rhs.scoreMinutes { return lhs.scoreMinutes < rhs.scoreMinutes }
            return lhs.totalDurationSeconds < rhs.totalDurationSeconds
        }
    }

    private func hydrateGeometryAndStatus(option: TripOption, at date: Date = Date(), avoidDeviations: Bool = false) async -> TripOption {
        var updatedLegs: [TripLeg] = []
        var anyDev = false
        var anySkipped = option.hasSkippedStop
        var scorePenalty = 0.0

        for leg in option.legs {
            guard leg.type == .transit,
                  let line = leg.line,
                  let fromStop = leg.fromStop,
                  let toStop = leg.toStop else {
                updatedLegs.append(leg)
                continue
            }

            let shapes = (try? await repository.loadShapes(routeId: line.routeId)) ?? []
            let slicedPoints = PolylineSlicer.resolveTransitGeometry(
                shapes: shapes,
                preferredDirection: leg.directionId,
                fromStop: fromStop,
                toStop: toStop
            )

            var legDev = leg.hasDeviation
            var legSkipped = leg.hasSkippedStop
            var summary = leg.deviationSummary

            if let status = try? await repository.loadLineStatus(line: line) {
                let targetShape = leg.directionId.flatMap { status.mainShape(directionId: $0) }
                    ?? leg.directionId.flatMap { dir in shapes.first(where: { $0.directionId == dir }) }
                let scopedReports = status.ongoingReports(forShapeId: targetShape?.shapeId, at: date)
                let skippedSet = status.ongoingSkippedStopIds(forShapeId: targetShape?.shapeId, at: date)

                if !scopedReports.isEmpty {
                    legDev = true
                    if summary == nil {
                        summary = scopedReports.first?.notice.headline ?? scopedReports.first?.notice.reason
                    }
                } else {
                    legDev = false
                    summary = nil
                }
                if skippedSet.contains(fromStop.id) || skippedSet.contains(toStop.id) {
                    legSkipped = true
                    anySkipped = true
                    scorePenalty += 35.0
                }
            }
            if legDev { anyDev = true }

            updatedLegs.append(
                leg.updating(
                    points: slicedPoints,
                    hasDeviation: legDev,
                    hasSkippedStop: legSkipped,
                    deviationSummary: summary
                )
            )
        }

        // Reconcile route-level summary deviation penalty against direction-scoped `stato/<route>.json`:
        // refund when deviation only affects the opposite direction, or apply when newly discovered.
        let devWeight = avoidDeviations
            ? GTTConfig.avoidDeviationsPenaltyMinutes
            : GTTConfig.deviationBasePenaltyMinutes
        if option.hasAnyDeviation && !anyDev {
            scorePenalty -= devWeight
        } else if !option.hasAnyDeviation && anyDev {
            scorePenalty += devWeight
        }

        return TripOption(
            id: option.id,
            legs: updatedLegs,
            totalDurationSeconds: option.totalDurationSeconds,
            totalWalkMeters: option.totalWalkMeters,
            transfers: option.transfers,
            hasAnyDeviation: anyDev,
            hasSkippedStop: anySkipped,
            scoreMinutes: max(1.0, option.scoreMinutes + scorePenalty),
            departureTime: option.departureTime,
            arrivalTime: option.arrivalTime
        )
    }

    private func nearbyFallbackStops(
        around point: GeoCoordinate,
        stopIdx: StopIndex,
        linesById: [String: TransitLine],
        walkRadius: Double,
        preferLessWalking: Bool
    ) -> [(SearchableStop, Double)] {
        var metroStops: [(SearchableStop, Double)] = []
        var surfaceStops: [(SearchableStop, Double)] = []
        let metroRadius = preferLessWalking ? 550.0 : GTTConfig.metroWalkRadiusMeters

        for item in stopIdx.stops {
            let isMetro = item.passages.contains { linesById[$0.routeId]?.isMetro == true }
            let d = point.distance(to: item.stop.coordinate)
            if isMetro && d <= metroRadius {
                metroStops.append((item, d))
            } else if !isMetro && d <= walkRadius {
                surfaceStops.append((item, d))
            }
        }

        metroStops.sort { $0.1 < $1.1 }
        surfaceStops.sort { $0.1 < $1.1 }
        return (metroStops + Array(surfaceStops.prefix(20))).sorted { $0.1 < $1.1 }
    }

    /// Fallback planner using `fermate.json` + real `percorsi/<routeId>.json` when `orari.bin.gz` is absent.
    /// Supports direct, 1-transfer, and 2-transfer routes, prioritizing lines closest to origin/destination.
    private func fallbackPlanFromStops(
        from origin: GeoCoordinate,
        originName: String,
        to destination: GeoCoordinate,
        destinationName: String,
        at date: Date,
        deviations: NetworkDeviationsSummary?,
        preferLessWalking: Bool,
        avoidDeviations: Bool = false,
        calendar: Calendar = TimeFormatterUtil.turinCalendar
    ) async -> [TripOption] {
        guard let lineIdx = try? await repository.loadLineIndex(),
              let stopIdx = try? await repository.loadStopIndex() else {
            return []
        }

        let linesById = Dictionary(lineIdx.lines.map { ($0.routeId, $0) }, uniquingKeysWith: { first, _ in first })
        let walkRadius = preferLessWalking ? 450.0 : GTTConfig.defaultWalkRadiusMeters

        let nearOrigin = nearbyFallbackStops(
            around: origin,
            stopIdx: stopIdx,
            linesById: linesById,
            walkRadius: walkRadius,
            preferLessWalking: preferLessWalking
        )
        let nearDest = nearbyFallbackStops(
            around: destination,
            stopIdx: stopIdx,
            linesById: linesById,
            walkRadius: walkRadius,
            preferLessWalking: preferLessWalking
        )

        var shapesCache: [String: [RouteShape]] = [:]

        // Direct connections sharing (routeId, directionId); keep best stop pair per normalized route.
        var bestDirectByRoute: [String: TripOption] = [:]

        for (oItem, oDist) in nearOrigin {
            for (dItem, dDist) in nearDest {
                if oItem.stop.id == dItem.stop.id { continue }
                for op in oItem.passages {
                    if !dItem.passages.contains(where: { $0.routeId == op.routeId && $0.directionId == op.directionId }) {
                        continue
                    }
                    guard let line = linesById[op.routeId] else { continue }
                    let shapes: [RouteShape]
                    if let hit = shapesCache[line.routeId] {
                        shapes = hit
                    } else {
                        let loaded = (try? await repository.loadShapes(routeId: line.routeId)) ?? []
                        shapesCache[line.routeId] = loaded
                        shapes = loaded
                    }
                    var matchedShape: RouteShape?
                    var origStopIdx = Int.max
                    var destStopIdx = -1
                    for shape in shapes where shape.directionId == op.directionId {
                        if let oi = shape.stops.firstIndex(where: { $0.id == oItem.stop.id }),
                           let di = shape.stops.firstIndex(where: { $0.id == dItem.stop.id }),
                           oi < di {
                            matchedShape = shape
                            origStopIdx = oi
                            destStopIdx = di
                            break
                        }
                    }
                    guard let matchedShape else { continue }

                    let sliced = PolylineSlicer.slice(points: matchedShape.points, from: oItem.stop.coordinate, to: dItem.stop.coordinate)
                        ?? [oItem.stop.coordinate, dItem.stop.coordinate]
                    let roadLen = PolylineSlicer.length(of: sliced)
                    let road1 = oDist * GTTConfig.walkDetourFactor
                    let road2 = dDist * GTTConfig.walkDetourFactor
                    let metroPen = line.isMetro ? GTTConfig.metroAccessPenaltySeconds : 0
                    let walk1Sec = max(60, Int(ceil(road1 / GTTConfig.walkingSpeedMetersPerSecond))) + metroPen
                    let walk2Sec = max(60, Int(ceil(road2 / GTTConfig.walkingSpeedMetersPerSecond))) + metroPen
                    let initialWait = line.isMetro ? 180 : 300
                    let rideSpeed = line.isMetro ? 8.8 : 4.2 // m/s
                    let rideSec = max(180, Int((roadLen / rideSpeed).rounded()))
                    let totalSec = walk1Sec + initialWait + rideSec + walk2Sec
                    let depDate = date.addingTimeInterval(TimeInterval(walk1Sec + initialWait))
                    let arrDate = depDate.addingTimeInterval(TimeInterval(rideSec))
                    let dev = deviations?.hasDeviation(routeId: line.routeId) ?? false

                    let legs: [TripLeg] = [
                        TripLeg(
                            type: .walk,
                            fromName: originName,
                            toName: oItem.stop.name,
                            toStop: oItem.stop,
                            points: [origin, oItem.stop.coordinate],
                            distanceMeters: road1,
                            durationSeconds: walk1Sec
                        ),
                        TripLeg(
                            type: .transit,
                            fromName: oItem.stop.name,
                            toName: dItem.stop.name,
                            fromStop: oItem.stop,
                            toStop: dItem.stop,
                            line: line,
                            directionId: matchedShape.directionId,
                            headsign: matchedShape.headsign.isEmpty ? nil : matchedShape.headsign,
                            points: sliced,
                            distanceMeters: roadLen,
                            durationSeconds: initialWait + rideSec,
                            waitSeconds: initialWait,
                            scheduledDeparture: depDate,
                            scheduledArrival: arrDate,
                            departureTimeLabel: TimeFormatterUtil.hhmm(depDate, calendar: calendar),
                            stopCount: max(1, destStopIdx - origStopIdx),
                            isRealtime: false,
                            isMetroStatic: line.isMetro,
                            hasDeviation: dev,
                            deviationSummary: deviations?.byRoute[line.routeId]?.shortReason
                        ),
                        TripLeg(
                            type: .walk,
                            fromName: dItem.stop.name,
                            toName: destinationName,
                            fromStop: dItem.stop,
                            points: [dItem.stop.coordinate, destination],
                            distanceMeters: road2,
                            durationSeconds: walk2Sec
                        ),
                    ]
                    let walkTotal = road1 + road2
                    let devPen = dev ? (avoidDeviations ? GTTConfig.avoidDeviationsPenaltyMinutes : GTTConfig.deviationBasePenaltyMinutes) : 0.0
                    let score = Double(totalSec) / 60.0 + walkTotal / (preferLessWalking ? 35.0 : 140.0) + devPen
                    let candidate = TripOption(
                        id: "fb-\(line.normalizedKey)-\(oItem.stop.id)-\(dItem.stop.id)",
                        legs: legs,
                        totalDurationSeconds: totalSec,
                        totalWalkMeters: walkTotal,
                        transfers: 0,
                        hasAnyDeviation: dev,
                        scoreMinutes: score,
                        departureTime: date,
                        arrivalTime: date.addingTimeInterval(TimeInterval(totalSec))
                    )
                    if let existing = bestDirectByRoute[line.normalizedKey] {
                        if candidate.scoreMinutes < existing.scoreMinutes {
                            bestDirectByRoute[line.normalizedKey] = candidate
                        }
                    } else {
                        bestDirectByRoute[line.normalizedKey] = candidate
                    }
                }
            }
        }

        var options: [TripOption] = Array(bestDirectByRoute.values)
        var seenRoutes = Set(bestDirectByRoute.keys)

        // Sort routes serving nearOrigin / nearDest by proximity (NOT by line number!)
        // so lines like 72 / 72/ right at the user's stop are never pushed out by distant low-number lines.
        var minOriginDistByRoute: [String: Double] = [:]
        for (item, dist) in nearOrigin {
            for p in item.passages {
                if let cur = minOriginDistByRoute[p.routeId] {
                    if dist < cur { minOriginDistByRoute[p.routeId] = dist }
                } else {
                    minOriginDistByRoute[p.routeId] = dist
                }
            }
        }
        var minDestDistByRoute: [String: Double] = [:]
        for (item, dist) in nearDest {
            for p in item.passages {
                if let cur = minDestDistByRoute[p.routeId] {
                    if dist < cur { minDestDistByRoute[p.routeId] = dist }
                } else {
                    minDestDistByRoute[p.routeId] = dist
                }
            }
        }

        let sortedOriginRoutes = minOriginDistByRoute.keys
            .compactMap { linesById[$0] }
            .sorted { lhs, rhs in
                let dl = minOriginDistByRoute[lhs.routeId] ?? .infinity
                let dr = minOriginDistByRoute[rhs.routeId] ?? .infinity
                if abs(dl - dr) > 35.0 { return dl < dr }
                return TransitLine.compare(lhs, rhs)
            }
            .map(\.routeId)

        let sortedDestRoutes = minDestDistByRoute.keys
            .compactMap { linesById[$0] }
            .sorted { lhs, rhs in
                let dl = minDestDistByRoute[lhs.routeId] ?? .infinity
                let dr = minDestDistByRoute[rhs.routeId] ?? .infinity
                if abs(dl - dr) > 35.0 { return dl < dr }
                return TransitLine.compare(lhs, rhs)
            }
            .map(\.routeId)

        // Check 1-transfer routes across up to 20 closest origin/destination lines (no early break at 8!).
        if options.count < 8 {
            let originRoutes = Array(sortedOriginRoutes.prefix(20))
            let destRoutes = Array(sortedDestRoutes.prefix(20))
            var transferAdded = 0

            for oRouteId in originRoutes where transferAdded < 24 {
                guard let oLine = linesById[oRouteId] else { continue }
                let oShapes: [RouteShape]
                if let hit = shapesCache[oRouteId] {
                    oShapes = hit
                } else {
                    let loaded = (try? await repository.loadShapes(routeId: oRouteId)) ?? []
                    shapesCache[oRouteId] = loaded
                    oShapes = loaded
                }
                guard !oShapes.isEmpty else { continue }
                for dRouteId in destRoutes where dRouteId != oRouteId && transferAdded < 24 {
                    guard let dLine = linesById[dRouteId] else { continue }
                    let sig = "\(oLine.normalizedKey)→\(dLine.normalizedKey)"
                    if seenRoutes.contains(sig) { continue }
                    let dShapes: [RouteShape]
                    if let hit = shapesCache[dRouteId] {
                        dShapes = hit
                    } else {
                        let loaded = (try? await repository.loadShapes(routeId: dRouteId)) ?? []
                        shapesCache[dRouteId] = loaded
                        dShapes = loaded
                    }
                    guard !dShapes.isEmpty else { continue }

                    if let built = buildOneTransferFallback(
                        oLine: oLine,
                        oShapes: oShapes,
                        dLine: dLine,
                        dShapes: dShapes,
                        nearOrigin: nearOrigin,
                        nearDest: nearDest,
                        origin: origin,
                        originName: originName,
                        destination: destination,
                        destinationName: destinationName,
                        date: date,
                        deviations: deviations,
                        preferLessWalking: preferLessWalking,
                        avoidDeviations: avoidDeviations,
                        calendar: calendar
                    ) {
                        seenRoutes.insert(sig)
                        options.append(built)
                        transferAdded += 1
                    }
                }
            }
        }

        // Also check 2-transfer routes (oLine -> midLine -> dLine, using closest routes).
        if options.filter({ $0.transfers == 2 }).count < 4 {
            let topOriginIds = Array(sortedOriginRoutes.prefix(8))
            let topDestIds = Array(sortedDestRoutes.prefix(8))

            for rId in topOriginIds + topDestIds where shapesCache[rId] == nil {
                shapesCache[rId] = (try? await repository.loadShapes(routeId: rId)) ?? []
            }

            let oShapeStops = topOriginIds.flatMap { (shapesCache[$0] ?? []).flatMap(\.stops) }
            let dShapeStops = topDestIds.flatMap { (shapesCache[$0] ?? []).flatMap(\.stops) }

            func routesNear(_ anchorStops: [TransitStop]) -> Set<String> {
                var matched = Set<String>()
                guard !anchorStops.isEmpty else { return matched }
                for item in stopIdx.stops {
                    let c = item.stop.coordinate
                    let nearAnchor = anchorStops.contains { a in
                        abs(a.coordinate.latitude - c.latitude) <= 0.0038 &&
                        abs(a.coordinate.longitude - c.longitude) <= 0.0050 &&
                        a.coordinate.distance(to: c) <= 350.0
                    }
                    if nearAnchor {
                        for p in item.passages {
                            matched.insert(p.routeId)
                        }
                    }
                }
                return matched
            }

            let routesFromO = routesNear(oShapeStops)
            let routesFromD = routesNear(dShapeStops)
            var midRouteIds = routesFromO.intersection(routesFromD)
                .compactMap { linesById[$0] }
                .sorted(by: TransitLine.compare)
                .map(\.routeId)
            for line in lineIdx.lines where line.isMetro && !midRouteIds.contains(line.routeId) {
                midRouteIds.insert(line.routeId, at: 0)
            }
            let cappedMidIds = Array(midRouteIds.prefix(6))
            for mId in cappedMidIds where shapesCache[mId] == nil {
                shapesCache[mId] = (try? await repository.loadShapes(routeId: mId)) ?? []
            }

            var twoTransferAdded = 0
            for oRouteId in topOriginIds where twoTransferAdded < 4 {
                guard let oLine = linesById[oRouteId], let oShapes = shapesCache[oRouteId], !oShapes.isEmpty else { continue }
                for midRouteId in cappedMidIds where midRouteId != oRouteId && twoTransferAdded < 4 {
                    guard let midLine = linesById[midRouteId], let midShapes = shapesCache[midRouteId], !midShapes.isEmpty else { continue }
                    for dRouteId in topDestIds where dRouteId != midRouteId && dRouteId != oRouteId && twoTransferAdded < 4 {
                        guard let dLine = linesById[dRouteId], let dShapes = shapesCache[dRouteId], !dShapes.isEmpty else { continue }
                        let sig = "\(oLine.normalizedKey)→\(midLine.normalizedKey)→\(dLine.normalizedKey)"
                        if seenRoutes.contains(sig) { continue }

                        if let built = buildTwoTransferFallback(
                            oLine: oLine,
                            oShapes: oShapes,
                            midLine: midLine,
                            midShapes: midShapes,
                            dLine: dLine,
                            dShapes: dShapes,
                            nearOrigin: nearOrigin,
                            nearDest: nearDest,
                            origin: origin,
                            originName: originName,
                            destination: destination,
                            destinationName: destinationName,
                            date: date,
                            deviations: deviations,
                            preferLessWalking: preferLessWalking,
                            avoidDeviations: avoidDeviations,
                            calendar: calendar
                        ) {
                            seenRoutes.insert(sig)
                            options.append(built)
                            twoTransferAdded += 1
                        }
                    }
                }
            }
        }

        return raptor.pruneDominatedOptions(raptor.deduplicateAndSort(options))
    }

    private func buildTwoTransferFallback(
        oLine: TransitLine,
        oShapes: [RouteShape],
        midLine: TransitLine,
        midShapes: [RouteShape],
        dLine: TransitLine,
        dShapes: [RouteShape],
        nearOrigin: [(SearchableStop, Double)],
        nearDest: [(SearchableStop, Double)],
        origin: GeoCoordinate,
        originName: String,
        destination: GeoCoordinate,
        destinationName: String,
        date: Date,
        deviations: NetworkDeviationsSummary?,
        preferLessWalking: Bool,
        avoidDeviations: Bool = false,
        calendar: Calendar = TimeFormatterUtil.turinCalendar
    ) -> TripOption? {
        var bestOption: TripOption?
        let maxTransferWalkMeters = preferLessWalking ? 250.0 : 350.0

        func bestLink(from stopsA: ArraySlice<TransitStop>, to stopsB: ArraySlice<TransitStop>) -> (idxA: Int, stopA: TransitStop, idxB: Int, stopB: TransitStop, dist: Double)? {
            var best: (idxA: Int, stopA: TransitStop, idxB: Int, stopB: TransitStop, dist: Double)?
            for (offsetA, stopA) in stopsA.enumerated() {
                let idxA = stopsA.startIndex + offsetA
                for (offsetB, stopB) in stopsB.enumerated() {
                    let idxB = stopsB.startIndex + offsetB
                    if stopA.id == stopB.id {
                        return (idxA, stopA, idxB, stopB, 0.0)
                    }
                    let cA = stopA.coordinate
                    let cB = stopB.coordinate
                    if abs(cA.latitude - cB.latitude) > 0.0038 || abs(cA.longitude - cB.longitude) > 0.0050 {
                        continue
                    }
                    let d = cA.distance(to: cB)
                    if d <= maxTransferWalkMeters && (best == nil || d < best!.dist) {
                        best = (idxA, stopA, idxB, stopB, d)
                    }
                }
            }
            return best
        }

        for (oItem, oDist) in nearOrigin.prefix(6) {
            for oShape in oShapes {
                guard let boardIdx = oShape.stops.firstIndex(where: { $0.id == oItem.stop.id }),
                      boardIdx + 1 < oShape.stops.count else { continue }

                for midShape in midShapes {
                    guard midShape.stops.count >= 2,
                          let link1 = bestLink(from: oShape.stops[(boardIdx + 1)...], to: midShape.stops[0..<(midShape.stops.count - 1)]) else {
                        continue
                    }

                    for (dItem, dDist) in nearDest.prefix(6) {
                        for dShape in dShapes {
                            guard let alightIdx = dShape.stops.firstIndex(where: { $0.id == dItem.stop.id }),
                                  alightIdx > 0,
                                  link1.idxB + 1 < midShape.stops.count,
                                  let link2 = bestLink(from: midShape.stops[(link1.idxB + 1)...], to: dShape.stops[0..<alightIdx]) else {
                                continue
                            }

                            let pts1 = PolylineSlicer.slice(points: oShape.points, from: oItem.stop.coordinate, to: link1.stopA.coordinate)
                                ?? [oItem.stop.coordinate, link1.stopA.coordinate]
                            let ptsMid = PolylineSlicer.slice(points: midShape.points, from: link1.stopB.coordinate, to: link2.stopA.coordinate)
                                ?? [link1.stopB.coordinate, link2.stopA.coordinate]
                            let pts2 = PolylineSlicer.slice(points: dShape.points, from: link2.stopB.coordinate, to: dItem.stop.coordinate)
                                ?? [link2.stopB.coordinate, dItem.stop.coordinate]

                            let len1 = PolylineSlicer.length(of: pts1)
                            let lenMid = PolylineSlicer.length(of: ptsMid)
                            let len2 = PolylineSlicer.length(of: pts2)

                            let road1 = oDist * GTTConfig.walkDetourFactor
                            let roadXfer1 = link1.dist * GTTConfig.walkDetourFactor
                            let roadXfer2 = link2.dist * GTTConfig.walkDetourFactor
                            let road2 = dDist * GTTConfig.walkDetourFactor
                            let metroOrigPen = oLine.isMetro ? GTTConfig.metroAccessPenaltySeconds : 0
                            let metroDestPen = dLine.isMetro ? GTTConfig.metroAccessPenaltySeconds : 0
                            let w1 = max(60, Int(ceil(road1 / GTTConfig.walkingSpeedMetersPerSecond))) + metroOrigPen
                            let xfer1Sec = link1.dist > 1.0 ? max(45, Int(ceil(roadXfer1 / GTTConfig.walkingSpeedMetersPerSecond))) : 0
                            let xfer2Sec = link2.dist > 1.0 ? max(45, Int(ceil(roadXfer2 / GTTConfig.walkingSpeedMetersPerSecond))) : 0
                            let w2 = max(60, Int(ceil(road2 / GTTConfig.walkingSpeedMetersPerSecond))) + metroDestPen

                            let r1 = max(180, Int((len1 / (oLine.isMetro ? 8.8 : 4.2)).rounded()))
                            let rMid = max(180, Int((lenMid / (midLine.isMetro ? 8.8 : 4.2)).rounded()))
                            let r2 = max(180, Int((len2 / (dLine.isMetro ? 8.8 : 4.2)).rounded()))

                            let initialWait = oLine.isMetro ? 180 : 300
                            let wait1 = (oLine.isMetro || midLine.isMetro) ? 240 : 300
                            let wait2 = (midLine.isMetro || dLine.isMetro) ? 240 : 300
                            let totalSec = w1 + initialWait + r1 + xfer1Sec + wait1 + rMid + xfer2Sec + wait2 + r2 + w2

                            let walkTotal = road1 + roadXfer1 + roadXfer2 + road2
                            let dev1 = deviations?.hasDeviation(routeId: oLine.routeId) ?? false
                            let devMid = deviations?.hasDeviation(routeId: midLine.routeId) ?? false
                            let dev2 = deviations?.hasDeviation(routeId: dLine.routeId) ?? false
                            let hasDev = dev1 || devMid || dev2
                            let devPen = hasDev ? (avoidDeviations ? GTTConfig.avoidDeviationsPenaltyMinutes : GTTConfig.deviationBasePenaltyMinutes) : 0.0
                            let score = Double(totalSec) / 60.0 + 8.0 + walkTotal / (preferLessWalking ? 35.0 : 140.0) + devPen
                            if let current = bestOption, score >= current.scoreMinutes { continue }

                            let dep1 = date.addingTimeInterval(TimeInterval(w1 + initialWait))
                            let arr1 = dep1.addingTimeInterval(TimeInterval(r1))
                            let depMid = arr1.addingTimeInterval(TimeInterval(xfer1Sec + wait1))
                            let arrMid = depMid.addingTimeInterval(TimeInterval(rMid))
                            let dep2 = arrMid.addingTimeInterval(TimeInterval(xfer2Sec + wait2))
                            let arr2 = dep2.addingTimeInterval(TimeInterval(r2))

                            var legs: [TripLeg] = [
                                TripLeg(type: .walk, fromName: originName, toName: oItem.stop.name, toStop: oItem.stop, points: [origin, oItem.stop.coordinate], distanceMeters: road1, durationSeconds: w1),
                                TripLeg(type: .transit, fromName: oItem.stop.name, toName: link1.stopA.name, fromStop: oItem.stop, toStop: link1.stopA, line: oLine, directionId: oShape.directionId, headsign: oShape.headsign, points: pts1, distanceMeters: len1, durationSeconds: initialWait + r1, waitSeconds: initialWait, scheduledDeparture: dep1, scheduledArrival: arr1, departureTimeLabel: TimeFormatterUtil.hhmm(dep1, calendar: calendar), stopCount: link1.idxA - boardIdx, isMetroStatic: oLine.isMetro, hasDeviation: dev1, deviationSummary: deviations?.byRoute[oLine.routeId]?.shortReason),
                            ]
                            if xfer1Sec > 0 {
                                legs.append(TripLeg(type: .walk, fromName: link1.stopA.name, toName: link1.stopB.name, fromStop: link1.stopA, toStop: link1.stopB, points: [link1.stopA.coordinate, link1.stopB.coordinate], distanceMeters: roadXfer1, durationSeconds: xfer1Sec))
                            }
                            legs.append(TripLeg(type: .transit, fromName: link1.stopB.name, toName: link2.stopA.name, fromStop: link1.stopB, toStop: link2.stopA, line: midLine, directionId: midShape.directionId, headsign: midShape.headsign, points: ptsMid, distanceMeters: lenMid, durationSeconds: rMid + wait1, waitSeconds: wait1, scheduledDeparture: depMid, scheduledArrival: arrMid, departureTimeLabel: TimeFormatterUtil.hhmm(depMid, calendar: calendar), stopCount: link2.idxA - link1.idxB, isMetroStatic: midLine.isMetro, hasDeviation: devMid, deviationSummary: deviations?.byRoute[midLine.routeId]?.shortReason))
                            if xfer2Sec > 0 {
                                legs.append(TripLeg(type: .walk, fromName: link2.stopA.name, toName: link2.stopB.name, fromStop: link2.stopA, toStop: link2.stopB, points: [link2.stopA.coordinate, link2.stopB.coordinate], distanceMeters: roadXfer2, durationSeconds: xfer2Sec))
                            }
                            legs.append(TripLeg(type: .transit, fromName: link2.stopB.name, toName: dItem.stop.name, fromStop: link2.stopB, toStop: dItem.stop, line: dLine, directionId: dShape.directionId, headsign: dShape.headsign, points: pts2, distanceMeters: len2, durationSeconds: r2 + wait2, waitSeconds: wait2, scheduledDeparture: dep2, scheduledArrival: arr2, departureTimeLabel: TimeFormatterUtil.hhmm(dep2, calendar: calendar), stopCount: alightIdx - link2.idxB, isMetroStatic: dLine.isMetro, hasDeviation: dev2, deviationSummary: deviations?.byRoute[dLine.routeId]?.shortReason))
                            legs.append(TripLeg(type: .walk, fromName: dItem.stop.name, toName: destinationName, fromStop: dItem.stop, points: [dItem.stop.coordinate, destination], distanceMeters: road2, durationSeconds: w2))

                            bestOption = TripOption(
                                id: "fb2-\(oLine.normalizedKey)-\(midLine.normalizedKey)-\(dLine.normalizedKey)-\(link1.stopA.id)-\(link2.stopA.id)",
                                legs: legs,
                                totalDurationSeconds: totalSec,
                                totalWalkMeters: walkTotal,
                                transfers: 2,
                                hasAnyDeviation: dev1 || devMid || dev2,
                                scoreMinutes: score,
                                departureTime: date,
                                arrivalTime: date.addingTimeInterval(TimeInterval(totalSec))
                            )
                        }
                    }
                }
            }
        }
        return bestOption
    }

    private func buildOneTransferFallback(
        oLine: TransitLine,
        oShapes: [RouteShape],
        dLine: TransitLine,
        dShapes: [RouteShape],
        nearOrigin: [(SearchableStop, Double)],
        nearDest: [(SearchableStop, Double)],
        origin: GeoCoordinate,
        originName: String,
        destination: GeoCoordinate,
        destinationName: String,
        date: Date,
        deviations: NetworkDeviationsSummary?,
        preferLessWalking: Bool,
        avoidDeviations: Bool = false,
        calendar: Calendar = TimeFormatterUtil.turinCalendar
    ) -> TripOption? {
        var bestOption: TripOption?
        let maxTransferWalkMeters = preferLessWalking ? 250.0 : 350.0

        for (oItem, oDist) in nearOrigin {
            for oShape in oShapes {
                guard let boardIdx = oShape.stops.firstIndex(where: { $0.id == oItem.stop.id }),
                      boardIdx + 1 < oShape.stops.count else { continue }
                for (dItem, dDist) in nearDest {
                    for dShape in dShapes {
                        guard let alightIdx = dShape.stops.firstIndex(where: { $0.id == dItem.stop.id }),
                              alightIdx > 0 else { continue }
                        let destCandidates = Array(dShape.stops[0..<alightIdx].enumerated())

                        for tIdx in (boardIdx + 1)..<oShape.stops.count {
                            let hub = oShape.stops[tIdx]
                            var bestHub2: (idx: Int, stop: TransitStop, dist: Double)?

                            for (dHubIdx, candidate) in destCandidates {
                                if candidate.id == hub.id {
                                    bestHub2 = (dHubIdx, candidate, 0.0)
                                    break
                                }
                                let dist = hub.coordinate.distance(to: candidate.coordinate)
                                if dist <= maxTransferWalkMeters {
                                    if bestHub2 == nil || dist < bestHub2!.dist {
                                        bestHub2 = (dHubIdx, candidate, dist)
                                    }
                                }
                            }

                            guard let matchedHub2 = bestHub2 else { continue }
                            let hub2 = matchedHub2.stop
                            let xferDist = matchedHub2.dist
                            let leg1Pts = PolylineSlicer.slice(points: oShape.points, from: oItem.stop.coordinate, to: hub.coordinate)
                                ?? [oItem.stop.coordinate, hub.coordinate]
                            let leg2Pts = PolylineSlicer.slice(points: dShape.points, from: hub2.coordinate, to: dItem.stop.coordinate)
                                ?? [hub2.coordinate, dItem.stop.coordinate]
                            let len1 = PolylineSlicer.length(of: leg1Pts)
                            let len2 = PolylineSlicer.length(of: leg2Pts)
                            let road1 = oDist * GTTConfig.walkDetourFactor
                            let roadXfer = xferDist * GTTConfig.walkDetourFactor
                            let road2 = dDist * GTTConfig.walkDetourFactor
                            let metroOrigPen = oLine.isMetro ? GTTConfig.metroAccessPenaltySeconds : 0
                            let metroDestPen = dLine.isMetro ? GTTConfig.metroAccessPenaltySeconds : 0
                            let w1 = max(60, Int(ceil(road1 / GTTConfig.walkingSpeedMetersPerSecond))) + metroOrigPen
                            let w2 = max(60, Int(ceil(road2 / GTTConfig.walkingSpeedMetersPerSecond))) + metroDestPen
                            let xferWalkSec = xferDist > 1.0 ? max(45, Int(ceil(roadXfer / GTTConfig.walkingSpeedMetersPerSecond))) : 0
                            let r1 = max(180, Int((len1 / (oLine.isMetro ? 8.8 : 4.2)).rounded()))
                            let r2 = max(180, Int((len2 / (dLine.isMetro ? 8.8 : 4.2)).rounded()))
                            let initialWait = oLine.isMetro ? 180 : 300
                            let transferWait = (oLine.isMetro || dLine.isMetro) ? 240 : 300
                            let totalSec = w1 + initialWait + r1 + xferWalkSec + transferWait + r2 + w2

                            let dep1 = date.addingTimeInterval(TimeInterval(w1 + initialWait))
                            let arr1 = dep1.addingTimeInterval(TimeInterval(r1))
                            let dep2 = arr1.addingTimeInterval(TimeInterval(xferWalkSec + transferWait))
                            let arr2 = dep2.addingTimeInterval(TimeInterval(r2))

                            let dev1 = deviations?.hasDeviation(routeId: oLine.routeId) ?? false
                            let dev2 = deviations?.hasDeviation(routeId: dLine.routeId) ?? false
                            let hasDev = dev1 || dev2
                            let devPen = hasDev ? (avoidDeviations ? GTTConfig.avoidDeviationsPenaltyMinutes : GTTConfig.deviationBasePenaltyMinutes) : 0.0
                            let walkTotal = road1 + roadXfer + road2
                            let score = Double(totalSec) / 60.0 + 4.0 + walkTotal / (preferLessWalking ? 35.0 : 140.0) + devPen

                            if let currentBest = bestOption, score >= currentBest.scoreMinutes {
                                continue
                            }

                            var legs: [TripLeg] = [
                                TripLeg(type: .walk, fromName: originName, toName: oItem.stop.name, toStop: oItem.stop, points: [origin, oItem.stop.coordinate], distanceMeters: road1, durationSeconds: w1),
                                TripLeg(type: .transit, fromName: oItem.stop.name, toName: hub.name, fromStop: oItem.stop, toStop: hub, line: oLine, directionId: oShape.directionId, headsign: oShape.headsign, points: leg1Pts, distanceMeters: len1, durationSeconds: initialWait + r1, waitSeconds: initialWait, scheduledDeparture: dep1, scheduledArrival: arr1, departureTimeLabel: TimeFormatterUtil.hhmm(dep1, calendar: calendar), stopCount: tIdx - boardIdx, isMetroStatic: oLine.isMetro, hasDeviation: dev1, deviationSummary: deviations?.byRoute[oLine.routeId]?.shortReason),
                            ]
                            if xferWalkSec > 0 {
                                legs.append(
                                    TripLeg(type: .walk, fromName: hub.name, toName: hub2.name, fromStop: hub, toStop: hub2, points: [hub.coordinate, hub2.coordinate], distanceMeters: roadXfer, durationSeconds: xferWalkSec)
                                )
                            }
                            legs.append(
                                TripLeg(type: .transit, fromName: hub2.name, toName: dItem.stop.name, fromStop: hub2, toStop: dItem.stop, line: dLine, directionId: dShape.directionId, headsign: dShape.headsign, points: leg2Pts, distanceMeters: len2, durationSeconds: r2 + transferWait, waitSeconds: transferWait, scheduledDeparture: dep2, scheduledArrival: arr2, departureTimeLabel: TimeFormatterUtil.hhmm(dep2, calendar: calendar), stopCount: alightIdx - matchedHub2.idx, isMetroStatic: dLine.isMetro, hasDeviation: dev2, deviationSummary: deviations?.byRoute[dLine.routeId]?.shortReason)
                            )
                            legs.append(
                                TripLeg(type: .walk, fromName: dItem.stop.name, toName: destinationName, fromStop: dItem.stop, points: [dItem.stop.coordinate, destination], distanceMeters: road2, durationSeconds: w2)
                            )

                            bestOption = TripOption(
                                id: "fb1-\(oLine.normalizedKey)-\(dLine.normalizedKey)-\(hub.id)-\(hub2.id)",
                                legs: legs,
                                totalDurationSeconds: totalSec,
                                totalWalkMeters: walkTotal,
                                transfers: 1,
                                hasAnyDeviation: dev1 || dev2,
                                scoreMinutes: score,
                                departureTime: date,
                                arrivalTime: date.addingTimeInterval(TimeInterval(totalSec))
                            )
                        }
                    }
                }
            }
        }
        return bestOption
    }
}
