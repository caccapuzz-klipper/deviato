import Foundation

/// High-level trip planner orchestrator:
/// 1. Uses RAPTOR on `orari.bin.gz` (calendar-aware, max 2 transfers, Metro M1 1200m static)
///    or falls back to direct/1-transfer routing over `fermate.json` + real shapes.
/// 2. Slices exact GTFS road geometries from `percorsi/<routeId>.json` via `PolylineSlicer`.
/// 3. Attaches active deviation warnings from `stato/<routeId>.json`.
/// 4. Runs two-phase live transfer verification via `TransferConnectionVerifier`.
public actor TripPlannerService {
    private let repository: GTTDataRepository
    private let liveClient: any GTTLiveArrivalsFetching
    private let raptor = RaptorRouter()
    private let verifier = TransferConnectionVerifier()

    public init(repository: GTTDataRepository, liveClient: any GTTLiveArrivalsFetching = GTTLiveClient()) {
        self.repository = repository
        self.liveClient = liveClient
    }

    public func planTrips(
        from origin: GeoCoordinate,
        originName: String = "La tua posizione",
        to destination: GeoCoordinate,
        destinationName: String = "Destinazione",
        at date: Date = Date(),
        preferLessWalking: Bool = false,
        includeScheduledTrips: Bool = true
    ) async -> [TripOption] {
        let deviations = await repository.loadDeviationsSummary()
        var options: [TripOption] = []

        if let timetable = await repository.loadTimetable() {
            options = raptor.plan(
                from: origin,
                originName: originName,
                to: destination,
                destinationName: destinationName,
                at: date,
                timetable: timetable,
                deviations: deviations,
                preferLessWalking: preferLessWalking,
                maxTransfers: GTTConfig.maxTransfers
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
                preferLessWalking: preferLessWalking
            )
        }

        guard !options.isEmpty else { return [] }

        let topCandidates = Array(options.prefix(10))

        // Hydrate real road polylines & deviation status for all candidates IN PARALLEL.
        let enriched: [TripOption] = await withTaskGroup(of: (Int, TripOption).self) { group in
            for (idx, opt) in topCandidates.enumerated() {
                group.addTask {
                    let hydrated = await self.hydrateGeometryAndStatus(option: opt)
                    return (idx, hydrated)
                }
            }
            var pairs: [(Int, TripOption)] = []
            for await pair in group { pairs.append(pair) }
            return pairs.sorted { $0.0 < $1.0 }.map(\.1)
        }

        // Run two-phase live verification (sharing stop arrival cache across options).
        var cache: [String: StopArrivalsResponse] = [:]
        var verified: [TripOption] = []
        for opt in enriched {
            let res = await verifier.verify(
                option: opt,
                liveClient: liveClient,
                now: date,
                includeScheduledTrips: includeScheduledTrips,
                cache: cache
            )
            cache = res.cache
            if includeScheduledTrips || !res.option.hasNoUpcomingFirstDeparture {
                verified.append(res.option)
            }
        }

        return verified.sorted { lhs, rhs in
            if lhs.scoreMinutes != rhs.scoreMinutes { return lhs.scoreMinutes < rhs.scoreMinutes }
            return lhs.totalDurationSeconds < rhs.totalDurationSeconds
        }
    }

    private func hydrateGeometryAndStatus(option: TripOption) async -> TripOption {
        var updatedLegs: [TripLeg] = []
        var anyDev = option.hasAnyDeviation
        var anySkipped = option.hasSkippedStop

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

            if let status = try? await repository.loadLineStatus(line: line), status.hasActiveDeviation {
                legDev = true
                anyDev = true
                if summary == nil {
                    summary = status.reports.first?.notice.headline ?? status.reports.first?.notice.reason
                }
                let skippedSet = status.allSkippedStopIds
                if skippedSet.contains(fromStop.id) || skippedSet.contains(toStop.id) {
                    legSkipped = true
                    anySkipped = true
                }
            }

            updatedLegs.append(
                leg.updating(
                    points: slicedPoints,
                    hasDeviation: legDev,
                    hasSkippedStop: legSkipped,
                    deviationSummary: summary
                )
            )
        }

        return TripOption(
            id: option.id,
            legs: updatedLegs,
            totalDurationSeconds: option.totalDurationSeconds,
            totalWalkMeters: option.totalWalkMeters,
            transfers: option.transfers,
            hasAnyDeviation: anyDev,
            hasSkippedStop: anySkipped,
            scoreMinutes: option.scoreMinutes,
            departureTime: option.departureTime,
            arrivalTime: option.arrivalTime
        )
    }

    /// Fallback planner using `fermate.json` + real `percorsi/<routeId>.json` when `orari.bin.gz` is absent.
    /// Supports direct routes and 1-transfer hubs, always slicing real road polylines.
    private func fallbackPlanFromStops(
        from origin: GeoCoordinate,
        originName: String,
        to destination: GeoCoordinate,
        destinationName: String,
        at date: Date,
        deviations: NetworkDeviationsSummary?,
        preferLessWalking: Bool
    ) async -> [TripOption] {
        guard let lineIdx = try? await repository.loadLineIndex(),
              let stopIdx = try? await repository.loadStopIndex() else {
            return []
        }

        let linesById = Dictionary(uniqueKeysWithValues: lineIdx.lines.map { ($0.routeId, $0) })
        let walkRadius = preferLessWalking ? 500.0 : GTTConfig.defaultWalkRadiusMeters

        let nearOrigin = stopIdx.stops
            .compactMap { item -> (SearchableStop, Double)? in
                let isMetro = item.passages.contains { linesById[$0.routeId]?.isMetro == true }
                let maxR = isMetro ? GTTConfig.metroWalkRadiusMeters : walkRadius
                let d = origin.distance(to: item.stop.coordinate)
                return d <= maxR ? (item, d) : nil
            }
            .sorted { $0.1 < $1.1 }
            .prefix(20)

        let nearDest = stopIdx.stops
            .compactMap { item -> (SearchableStop, Double)? in
                let isMetro = item.passages.contains { linesById[$0.routeId]?.isMetro == true }
                let maxR = isMetro ? GTTConfig.metroWalkRadiusMeters : walkRadius
                let d = item.stop.coordinate.distance(to: destination)
                return d <= maxR ? (item, d) : nil
            }
            .sorted { $0.1 < $1.1 }
            .prefix(20)

        // Direct connections sharing (routeId, directionId).
        var options: [TripOption] = []
        var seenRoutes = Set<String>()

        for (oItem, oDist) in nearOrigin {
            for (dItem, dDist) in nearDest {
                if oItem.stop.id == dItem.stop.id { continue }
                for op in oItem.passages {
                    if !dItem.passages.contains(where: { $0.routeId == op.routeId && $0.directionId == op.directionId }) {
                        continue
                    }
                    guard let line = linesById[op.routeId], seenRoutes.insert(line.normalizedKey).inserted else { continue }
                    let shapes = (try? await repository.loadShapes(routeId: line.routeId)) ?? []
                    guard let matchedShape = shapes.first(where: { shape in
                        shape.directionId == op.directionId &&
                        (shape.stops.firstIndex(where: { $0.id == oItem.stop.id }) ?? Int.max) <
                        (shape.stops.firstIndex(where: { $0.id == dItem.stop.id }) ?? -1)
                    }) else { continue }

                    let sliced = PolylineSlicer.slice(points: matchedShape.points, from: oItem.stop.coordinate, to: dItem.stop.coordinate)
                        ?? [oItem.stop.coordinate, dItem.stop.coordinate]
                    let roadLen = PolylineSlicer.length(of: sliced)
                    let walk1Sec = max(60, Int(ceil(oDist / GTTConfig.walkingSpeedMetersPerSecond)))
                    let walk2Sec = max(60, Int(ceil(dDist / GTTConfig.walkingSpeedMetersPerSecond)))
                    let rideSpeed = line.isMetro ? 8.8 : 4.2 // m/s
                    let rideSec = max(180, Int((roadLen / rideSpeed).rounded()))
                    let totalSec = walk1Sec + rideSec + walk2Sec
                    let depDate = date.addingTimeInterval(TimeInterval(walk1Sec))
                    let arrDate = depDate.addingTimeInterval(TimeInterval(rideSec))
                    let dev = deviations?.hasDeviation(routeId: line.routeId) ?? false

                    let legs: [TripLeg] = [
                        TripLeg(
                            type: .walk,
                            fromName: originName,
                            toName: oItem.stop.name,
                            toStop: oItem.stop,
                            points: [origin, oItem.stop.coordinate],
                            distanceMeters: oDist,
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
                            durationSeconds: rideSec,
                            scheduledDeparture: depDate,
                            scheduledArrival: arrDate,
                            departureTimeLabel: TimeFormatterUtil.hhmm(depDate),
                            stopCount: 1,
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
                            distanceMeters: dDist,
                            durationSeconds: walk2Sec
                        ),
                    ]
                    let walkTotal = oDist + dDist
                    let score = Double(totalSec) / 60.0 + walkTotal / (preferLessWalking ? 35.0 : 140.0)
                    options.append(
                        TripOption(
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
                    )
                }
            }
        }

        // Also check 1-transfer routes (prioritizing Metro M1 + major lines) so scheduled & multi-leg options always appear.
        if options.count < 8 {
            let originRoutes = Array(Set(nearOrigin.flatMap { $0.0.passages.map(\.routeId) }))
                .sorted { (linesById[$0]?.isMetro == true ? 0 : 1) < (linesById[$1]?.isMetro == true ? 0 : 1) }
                .prefix(10)
            let destRoutes = Array(Set(nearDest.flatMap { $0.0.passages.map(\.routeId) }))
                .sorted { (linesById[$0]?.isMetro == true ? 0 : 1) < (linesById[$1]?.isMetro == true ? 0 : 1) }
                .prefix(10)
            var transferAdded = 0

            for oRouteId in originRoutes where transferAdded < 8 {
                guard let oLine = linesById[oRouteId],
                      let oShapes = try? await repository.loadShapes(routeId: oRouteId) else { continue }
                for dRouteId in destRoutes where dRouteId != oRouteId && transferAdded < 8 {
                    guard let dLine = linesById[dRouteId],
                          let dShapes = try? await repository.loadShapes(routeId: dRouteId) else { continue }
                    let sig = "\(oLine.normalizedKey)→\(dLine.normalizedKey)"
                    if seenRoutes.contains(sig) { continue }

                    if let built = buildOneTransferFallback(
                        oLine: oLine,
                        oShapes: oShapes,
                        dLine: dLine,
                        dShapes: dShapes,
                        nearOrigin: Array(nearOrigin),
                        nearDest: Array(nearDest),
                        origin: origin,
                        originName: originName,
                        destination: destination,
                        destinationName: destinationName,
                        date: date,
                        deviations: deviations,
                        preferLessWalking: preferLessWalking
                    ) {
                        seenRoutes.insert(sig)
                        options.append(built)
                        transferAdded += 1
                    }
                }
            }
        }

        return raptor.deduplicateAndSort(options)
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
        preferLessWalking: Bool
    ) -> TripOption? {
        for (oItem, oDist) in nearOrigin {
            for oShape in oShapes {
                guard let boardIdx = oShape.stops.firstIndex(where: { $0.id == oItem.stop.id }) else { continue }
                for (dItem, dDist) in nearDest {
                    for dShape in dShapes {
                        guard let alightIdx = dShape.stops.firstIndex(where: { $0.id == dItem.stop.id }) else { continue }
                        let destStopIds = Dictionary(uniqueKeysWithValues: dShape.stops[0..<alightIdx].enumerated().map { ($1.id, $0) })
                        for tIdx in (boardIdx + 1)..<oShape.stops.count {
                            let hub = oShape.stops[tIdx]
                            if let dHubIdx = destStopIds[hub.id] {
                                let hub2 = dShape.stops[dHubIdx]
                                let leg1Pts = PolylineSlicer.slice(points: oShape.points, from: oItem.stop.coordinate, to: hub.coordinate)
                                    ?? [oItem.stop.coordinate, hub.coordinate]
                                let leg2Pts = PolylineSlicer.slice(points: dShape.points, from: hub2.coordinate, to: dItem.stop.coordinate)
                                    ?? [hub2.coordinate, dItem.stop.coordinate]
                                let len1 = PolylineSlicer.length(of: leg1Pts)
                                let len2 = PolylineSlicer.length(of: leg2Pts)
                                let w1 = max(60, Int(ceil(oDist / GTTConfig.walkingSpeedMetersPerSecond)))
                                let w2 = max(60, Int(ceil(dDist / GTTConfig.walkingSpeedMetersPerSecond)))
                                let r1 = max(180, Int((len1 / (oLine.isMetro ? 8.8 : 4.2)).rounded()))
                                let r2 = max(180, Int((len2 / (dLine.isMetro ? 8.8 : 4.2)).rounded()))
                                let transferWait = 300
                                let totalSec = w1 + r1 + transferWait + r2 + w2

                                let dep1 = date.addingTimeInterval(TimeInterval(w1))
                                let arr1 = dep1.addingTimeInterval(TimeInterval(r1))
                                let dep2 = arr1.addingTimeInterval(TimeInterval(transferWait))
                                let arr2 = dep2.addingTimeInterval(TimeInterval(r2))

                                let dev1 = deviations?.hasDeviation(routeId: oLine.routeId) ?? false
                                let dev2 = deviations?.hasDeviation(routeId: dLine.routeId) ?? false
                                let walkTotal = oDist + dDist
                                let score = Double(totalSec) / 60.0 + 4.0 + walkTotal / (preferLessWalking ? 35.0 : 140.0)

                                return TripOption(
                                    id: "fb1-\(oLine.normalizedKey)-\(dLine.normalizedKey)-\(hub.id)",
                                    legs: [
                                        TripLeg(type: .walk, fromName: originName, toName: oItem.stop.name, toStop: oItem.stop, points: [origin, oItem.stop.coordinate], distanceMeters: oDist, durationSeconds: w1),
                                        TripLeg(type: .transit, fromName: oItem.stop.name, toName: hub.name, fromStop: oItem.stop, toStop: hub, line: oLine, directionId: oShape.directionId, headsign: oShape.headsign, points: leg1Pts, distanceMeters: len1, durationSeconds: r1, scheduledDeparture: dep1, scheduledArrival: arr1, departureTimeLabel: TimeFormatterUtil.hhmm(dep1), stopCount: tIdx - boardIdx, isMetroStatic: oLine.isMetro, hasDeviation: dev1, deviationSummary: deviations?.byRoute[oLine.routeId]?.shortReason),
                                        TripLeg(type: .transit, fromName: hub2.name, toName: dItem.stop.name, fromStop: hub2, toStop: dItem.stop, line: dLine, directionId: dShape.directionId, headsign: dShape.headsign, points: leg2Pts, distanceMeters: len2, durationSeconds: r2 + transferWait, waitSeconds: transferWait, scheduledDeparture: dep2, scheduledArrival: arr2, departureTimeLabel: TimeFormatterUtil.hhmm(dep2), stopCount: alightIdx - dHubIdx, isMetroStatic: dLine.isMetro, hasDeviation: dev2, deviationSummary: deviations?.byRoute[dLine.routeId]?.shortReason),
                                        TripLeg(type: .walk, fromName: dItem.stop.name, toName: destinationName, fromStop: dItem.stop, points: [dItem.stop.coordinate, destination], distanceMeters: dDist, durationSeconds: w2),
                                    ],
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
        }
        return nil
    }
}
