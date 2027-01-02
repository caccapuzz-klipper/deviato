import Foundation

public struct GuidanceLocationFix: Sendable, Equatable {
    public let coordinate: GeoCoordinate
    public let horizontalAccuracy: Double
    public let speedMetersPerSecond: Double?
    public let timestamp: Date

    public init(
        coordinate: GeoCoordinate,
        horizontalAccuracy: Double = 10.0,
        speedMetersPerSecond: Double? = nil,
        timestamp: Date = Date()
    ) {
        self.coordinate = coordinate
        self.horizontalAccuracy = horizontalAccuracy
        self.speedMetersPerSecond = speedMetersPerSecond
        self.timestamp = timestamp
    }
}

public struct AlightAlert: Sendable, Equatable {
    public let legId: String
    public let stopName: String
    public let isFinalDestination: Bool
    public let nextLineName: String?
    public let nextPalinaCode: String?

    public init(
        legId: String,
        stopName: String,
        isFinalDestination: Bool,
        nextLineName: String? = nil,
        nextPalinaCode: String? = nil
    ) {
        self.legId = legId
        self.stopName = stopName
        self.isFinalDestination = isFinalDestination
        self.nextLineName = nextLineName
        self.nextPalinaCode = nextPalinaCode
    }
}

public struct GuidanceProgressSnapshot: Sendable, Equatable {
    public let stepIndex: Int
    public let stepProgress: Double
    public let overallProgress: Double
    public let remainingWalkMeters: Double?
    public let remainingStops: Int?
    public let nextStopName: String?
    public let approachingAlightAlert: AlightAlert?
    public let needsReroute: Bool
    public let rerouteReason: String?
    public let isGPSDegraded: Bool

    public init(
        stepIndex: Int,
        stepProgress: Double,
        overallProgress: Double,
        remainingWalkMeters: Double? = nil,
        remainingStops: Int? = nil,
        nextStopName: String? = nil,
        approachingAlightAlert: AlightAlert? = nil,
        needsReroute: Bool = false,
        rerouteReason: String? = nil,
        isGPSDegraded: Bool = false
    ) {
        self.stepIndex = stepIndex
        self.stepProgress = stepProgress
        self.overallProgress = overallProgress
        self.remainingWalkMeters = remainingWalkMeters
        self.remainingStops = remainingStops
        self.nextStopName = nextStopName
        self.approachingAlightAlert = approachingAlightAlert
        self.needsReroute = needsReroute
        self.rerouteReason = rerouteReason
        self.isGPSDegraded = isGPSDegraded
    }
}

/// Pure, `Sendable`, GPS-driven turn-by-turn state machine for active transit guidance.
/// Tracks walk/transit progression, computes remaining stops, protects against Metro M1 tunnel
/// GPS jitter (`horizontalAccuracy > 65m`), fires 1-stop-before alighting alerts, and detects off-route/missed-bus conditions.
public struct GuidanceTracker: Sendable {
    public static let maxTrustedAccuracyMeters: Double = 65.0
    public static let walkArrivalThresholdMeters: Double = 45.0
    public static let transitArrivalThresholdMeters: Double = 60.0
    public static let approachAlertDistanceMeters: Double = 180.0
    public static let offRouteThresholdMeters: Double = 180.0
    public static let rerouteCooldownSeconds: TimeInterval = 45.0
    public static let missedBusGraceSeconds: TimeInterval = 300.0

    public private(set) var option: TripOption
    public private(set) var currentStepIndex: Int
    private var stopsByLegId: [String: [TransitStop]]
    private var highestStopPosByLegId: [String: Int] = [:]
    private var didMoveAlongTransitByLegId: [String: Bool] = [:]
    private var firedAlertLegIds: Set<String> = []
    private var consecutiveOffRouteCount = 0
    private var lastRerouteTriggerAt: Date = .distantPast
    private var lastGoodSnapshot: GuidanceProgressSnapshot

    public init(
        option: TripOption,
        initialStepIndex: Int = 0,
        stopsByLegId: [String: [TransitStop]] = [:]
    ) {
        self.option = option
        let safeIdx = option.legs.isEmpty ? 0 : max(0, min(initialStepIndex, option.legs.count - 1))
        self.currentStepIndex = safeIdx
        self.stopsByLegId = stopsByLegId
        let total = max(1, option.legs.count)
        self.lastGoodSnapshot = GuidanceProgressSnapshot(
            stepIndex: safeIdx,
            stepProgress: 0.0,
            overallProgress: Double(safeIdx) / Double(total)
        )
    }

    public mutating func updateStops(_ orderedStops: [TransitStop], forLegId legId: String) {
        guard orderedStops.count >= 2 else { return }
        stopsByLegId[legId] = orderedStops
    }

    public mutating func setManualStep(_ index: Int) {
        guard !option.legs.isEmpty else { return }
        currentStepIndex = max(0, min(index, option.legs.count - 1))
        consecutiveOffRouteCount = 0
        let total = max(1, option.legs.count)
        lastGoodSnapshot = GuidanceProgressSnapshot(
            stepIndex: currentStepIndex,
            stepProgress: 0.0,
            overallProgress: Double(currentStepIndex) / Double(total)
        )
    }

    public mutating func process(_ fix: GuidanceLocationFix) -> GuidanceProgressSnapshot {
        guard !option.legs.isEmpty, currentStepIndex < option.legs.count else {
            return lastGoodSnapshot
        }

        if !fix.coordinate.isPlausibleInTurin || fix.horizontalAccuracy < 0 || fix.horizontalAccuracy > Self.maxTrustedAccuracyMeters {
            return GuidanceProgressSnapshot(
                stepIndex: lastGoodSnapshot.stepIndex,
                stepProgress: lastGoodSnapshot.stepProgress,
                overallProgress: lastGoodSnapshot.overallProgress,
                remainingWalkMeters: lastGoodSnapshot.remainingWalkMeters,
                remainingStops: lastGoodSnapshot.remainingStops,
                nextStopName: lastGoodSnapshot.nextStopName,
                approachingAlightAlert: nil,
                needsReroute: false,
                rerouteReason: nil,
                isGPSDegraded: true
            )
        }

        let snap = evaluateCurrentStep(fix: fix, allowAutoAdvance: true)
        lastGoodSnapshot = snap
        return snap
    }

    private mutating func evaluateCurrentStep(fix: GuidanceLocationFix, allowAutoAdvance: Bool) -> GuidanceProgressSnapshot {
        let leg = option.legs[currentStepIndex]
        let totalSteps = max(1, option.legs.count)

        if leg.type == .walk {
            let startCoord = leg.fromStop?.coordinate ?? leg.points.first ?? fix.coordinate
            let targetCoord = leg.toStop?.coordinate ?? leg.points.last ?? fix.coordinate
            let distRemaining = fix.coordinate.distance(to: targetCoord)

            if allowAutoAdvance,
               distRemaining <= Self.walkArrivalThresholdMeters,
               currentStepIndex + 1 < option.legs.count {
                currentStepIndex += 1
                consecutiveOffRouteCount = 0
                return evaluateCurrentStep(fix: fix, allowAutoAdvance: false)
            }

            let span = max(20.0, startCoord.distance(to: targetCoord))
            let stepProg = min(1.0, max(0.0, (span - distRemaining) / span))
            let overallProg = min(1.0, max(0.05, (Double(currentStepIndex) + stepProg) / Double(totalSteps)))

            let pathPoints = leg.points.count >= 2 ? leg.points : [startCoord, targetCoord]
            let offRouteDist = Self.distanceFromPointToPolylineMeters(fix.coordinate, polyline: pathPoints)
            var needsReroute = false
            var rerouteReason: String?
            if offRouteDist > Self.offRouteThresholdMeters {
                consecutiveOffRouteCount += 1
                if consecutiveOffRouteCount >= 2,
                   fix.timestamp.timeIntervalSince(lastRerouteTriggerAt) >= Self.rerouteCooldownSeconds {
                    needsReroute = true
                    rerouteReason = "Ti sei allontanato dal percorso"
                    lastRerouteTriggerAt = fix.timestamp
                    consecutiveOffRouteCount = 0
                }
            } else {
                consecutiveOffRouteCount = 0
            }

            return GuidanceProgressSnapshot(
                stepIndex: currentStepIndex,
                stepProgress: stepProg,
                overallProgress: overallProg,
                remainingWalkMeters: distRemaining,
                remainingStops: nil,
                nextStopName: leg.toStop?.cleanName ?? leg.toName,
                approachingAlightAlert: nil,
                needsReroute: needsReroute,
                rerouteReason: rerouteReason,
                isGPSDegraded: false
            )
        } else {
            // Transit leg
            let orderedStops = orderedStopsForTransitLeg(leg)
            let boardCoord = leg.fromStop?.coordinate ?? orderedStops.first?.coordinate ?? leg.points.first
            let alightStop = leg.toStop ?? orderedStops.last
            let alightCoord = alightStop?.coordinate ?? leg.points.last

            let distFromBoard = boardCoord.map { fix.coordinate.distance(to: $0) } ?? .greatestFiniteMagnitude
            let distToAlight = alightCoord.map { fix.coordinate.distance(to: $0) } ?? .greatestFiniteMagnitude

            if distFromBoard > 90.0 {
                didMoveAlongTransitByLegId[leg.id] = true
            }

            var currentPos = highestStopPosByLegId[leg.id] ?? 0
            if orderedStops.count >= 2 {
                var bestIdx = currentPos
                var bestDist = Double.greatestFiniteMagnitude
                for idx in currentPos..<orderedStops.count {
                    let d = fix.coordinate.distance(to: orderedStops[idx].coordinate)
                    if d < bestDist {
                        bestDist = d
                        bestIdx = idx
                    }
                }
                if bestDist <= 140.0 && bestIdx > currentPos {
                    currentPos = bestIdx
                    highestStopPosByLegId[leg.id] = bestIdx
                    if bestIdx > 0 {
                        didMoveAlongTransitByLegId[leg.id] = true
                    }
                }
            }

            let movedAlong = didMoveAlongTransitByLegId[leg.id] ?? false
            let canAdvanceFromStopCount = orderedStops.count <= 2 || currentPos >= orderedStops.count - 2 || movedAlong
            if allowAutoAdvance,
               distToAlight <= Self.transitArrivalThresholdMeters,
               canAdvanceFromStopCount,
               currentStepIndex + 1 < option.legs.count {
                currentStepIndex += 1
                consecutiveOffRouteCount = 0
                return evaluateCurrentStep(fix: fix, allowAutoAdvance: false)
            }

            let totalStopSpan = max(1, (orderedStops.count >= 3 ? orderedStops.count - 1 : max(1, leg.stopCount)))
            let remainingStops: Int
            let nextStopName: String?
            let stepProg: Double
            if orderedStops.count >= 3 {
                remainingStops = max(0, (orderedStops.count - 1) - currentPos)
                let nextIdx = min(orderedStops.count - 1, currentPos + 1)
                nextStopName = orderedStops[nextIdx].cleanName
                stepProg = min(1.0, max(0.0, Double(currentPos) / Double(orderedStops.count - 1)))
            } else if let bCoord = boardCoord, let aCoord = alightCoord {
                let totalSpan = max(80.0, bCoord.distance(to: aCoord))
                stepProg = min(1.0, max(0.0, (totalSpan - distToAlight) / totalSpan))
                remainingStops = max(0, Int(ceil(Double(totalStopSpan) * (1.0 - stepProg))))
                nextStopName = alightStop?.cleanName ?? leg.toName
            } else {
                stepProg = 0.0
                remainingStops = leg.stopCount
                nextStopName = alightStop?.cleanName ?? leg.toName
            }

            let overallProg = min(1.0, max(0.05, (Double(currentStepIndex) + stepProg) / Double(totalSteps)))

            var alert: AlightAlert?
            let nearByStops = orderedStops.count >= 3 && remainingStops <= 1 && (currentPos > 0 || distToAlight <= 260.0)
            let nearByDistance = distToAlight <= Self.approachAlertDistanceMeters
            if !firedAlertLegIds.contains(leg.id) && (nearByStops || nearByDistance) {
                firedAlertLegIds.insert(leg.id)
                let remaining = option.legs.dropFirst(currentStepIndex + 1)
                let nextTransit = remaining.first(where: { $0.type == .transit })
                alert = AlightAlert(
                    legId: leg.id,
                    stopName: alightStop?.cleanName ?? leg.toName,
                    isFinalDestination: nextTransit == nil,
                    nextLineName: nextTransit?.line?.shortName,
                    nextPalinaCode: nextTransit?.fromStop?.code
                )
            }

            var needsReroute = false
            var rerouteReason: String?
            if !movedAlong,
               let schedDep = leg.scheduledDeparture,
               fix.timestamp.timeIntervalSince(schedDep) > Self.missedBusGraceSeconds,
               distFromBoard <= 80.0,
               fix.timestamp.timeIntervalSince(lastRerouteTriggerAt) >= Self.rerouteCooldownSeconds {
                needsReroute = true
                rerouteReason = "Corsa delle \(leg.departureTimeLabel ?? "") probabilmente persa"
                lastRerouteTriggerAt = fix.timestamp
            }

            return GuidanceProgressSnapshot(
                stepIndex: currentStepIndex,
                stepProgress: stepProg,
                overallProgress: overallProg,
                remainingWalkMeters: nil,
                remainingStops: remainingStops,
                nextStopName: nextStopName,
                approachingAlightAlert: alert,
                needsReroute: needsReroute,
                rerouteReason: rerouteReason,
                isGPSDegraded: false
            )
        }
    }

    private func orderedStopsForTransitLeg(_ leg: TripLeg) -> [TransitStop] {
        if let loaded = stopsByLegId[leg.id], loaded.count >= 2 {
            return loaded
        }
        return [leg.fromStop, leg.toStop].compactMap { $0 }
    }

    /// Minimum distance in meters from `point` to any segment in `polyline` using local equirectangular projection.
    public static func distanceFromPointToPolylineMeters(_ point: GeoCoordinate, polyline: [GeoCoordinate]) -> Double {
        guard let first = polyline.first else { return 0 }
        if polyline.count == 1 { return point.distance(to: first) }

        let latScale = 111_132.0
        let lonScale = 111_320.0 * cos(point.latitude * .pi / 180.0)
        var minDist = Double.greatestFiniteMagnitude

        for i in 0..<(polyline.count - 1) {
            let a = polyline[i]
            let b = polyline[i + 1]
            let ax = (a.longitude - point.longitude) * lonScale
            let ay = (a.latitude - point.latitude) * latScale
            let bx = (b.longitude - point.longitude) * lonScale
            let by = (b.latitude - point.latitude) * latScale

            let dx = bx - ax
            let dy = by - ay
            let lenSq = dx * dx + dy * dy
            let t: Double
            if lenSq <= 1e-6 {
                t = 0.0
            } else {
                t = min(1.0, max(0.0, -(ax * dx + ay * dy) / lenSq))
            }
            let cx = ax + t * dx
            let cy = ay + t * dy
            let d = sqrt(cx * cx + cy * cy)
            if d < minDist { minDist = d }
        }
        return minDist
    }
}
