import Foundation

/// Two-phase live transfer verification:
/// - Phase 1 (Leg 0 — boarding stop): fetches real departure time from `getTransitiOld`
///   (except Metro M1 which stays static) and computes realistic arrival time at the
///   transfer stop using the GTFS ride duration (or road-shape length at urban speed).
///   If no upcoming departures exist on leg 0, penalizes the itinerary by +40 min.
/// - Phase 2 (1st and 2nd transfers): adds walking transfer margin (min 2 min) and checks
///   `getTransitiOld` at the transfer stop for the first compatible vehicle >= earliestBoardTime.
public struct TransferConnectionVerifier: Sendable {
    public init() {}

    public func verify(
        option: TripOption,
        liveClient: any GTTLiveArrivalsFetching,
        now: Date = Date(),
        minTransferMinutes: Int = GTTConfig.minTransferMinutes,
        includeScheduledTrips: Bool = true,
        cache: [String: StopArrivalsResponse] = [:]
    ) async -> (option: TripOption, cache: [String: StopArrivalsResponse]) {
        guard !option.transitLegs.isEmpty else { return (option, cache) }

        var localCache = cache
        let startTime = option.departureTime ?? now
        var cursorTime = startTime
        var updatedLegs: [TripLeg] = []
        var transitIndex = 0
        var penaltyMinutes = 0.0

        for leg in option.legs {
            if leg.type == .walk {
                updatedLegs.add(leg)
                cursorTime = cursorTime.addingTimeInterval(TimeInterval(leg.durationSeconds))
                continue
            }

            let isFirstTransit = (transitIndex == 0)
            transitIndex += 1
            let rideSec = leg.rideSeconds

            // Metro M1 RULE: always static GTFS schedule, never live GPS.
            if leg.isMetroStatic {
                let dep: Date
                if let scheduled = leg.scheduledDeparture, scheduled >= cursorTime.addingTimeInterval(-60) {
                    dep = scheduled
                } else {
                    let wait = leg.waitSeconds > 0 ? leg.waitSeconds : (isFirstTransit ? 180 : minTransferMinutes * 60)
                    dep = cursorTime.addingTimeInterval(TimeInterval(wait))
                }
                let arr = dep.addingTimeInterval(TimeInterval(rideSec))
                let check: TransferConnectionCheck?
                if !isFirstTransit, let stop = leg.fromStop {
                    let margin = Int(floor(dep.timeIntervalSince(cursorTime) / 60.0))
                    check = TransferConnectionCheck(
                        transferStop: stop,
                        lineName: leg.line?.shortName ?? "M1",
                        estimatedArrivalAtTransfer: cursorTime,
                        matchedDeparture: dep,
                        departureLabel: leg.departureTimeLabel ?? TimeFormatterUtil.hhmm(dep),
                        marginMinutes: margin,
                        isRealtime: false,
                        status: .scheduledOnly,
                        checkedAt: now
                    )
                } else {
                    check = nil
                }

                updatedLegs.append(
                    leg.updating(
                        durationSeconds: max(60, Int(arr.timeIntervalSince(cursorTime))),
                        waitSeconds: max(0, Int(dep.timeIntervalSince(cursorTime))),
                        scheduledDeparture: dep,
                        scheduledArrival: arr,
                        departureTimeLabel: leg.departureTimeLabel ?? TimeFormatterUtil.hhmm(dep),
                        isRealtime: false,
                        transferCheck: check
                    )
                )
                cursorTime = arr
                continue
            }

            // Bus / Tram leg: query live palina if stop code is present.
            guard let stop = leg.fromStop, let line = leg.line, let code = stop.code, !code.isEmpty else {
                let dep = leg.scheduledDeparture ?? cursorTime.addingTimeInterval(TimeInterval(leg.waitSeconds))
                let arr = dep.addingTimeInterval(TimeInterval(rideSec))
                updatedLegs.append(leg.updating(scheduledDeparture: dep, scheduledArrival: arr))
                cursorTime = arr
                continue
            }

            let arrivi: StopArrivalsResponse?
            if let cached = localCache[code] {
                arrivi = cached
            } else if let fetched = try? await liveClient.fetchStopArrivals(stopCode: code, stopId: stop.id) {
                localCache[code] = fetched
                arrivi = fetched
            } else {
                arrivi = nil
            }

            guard let arrivi else {
                let dep = leg.scheduledDeparture ?? cursorTime.addingTimeInterval(TimeInterval(leg.waitSeconds))
                let arr = dep.addingTimeInterval(TimeInterval(rideSec))
                updatedLegs.append(leg.updating(scheduledDeparture: dep, scheduledArrival: arr))
                cursorTime = arr
                continue
            }

            if isFirstTransit {
                // PHASE 1: Validate boarding departure at origin stop.
                let earliest = cursorTime.addingTimeInterval(-60)
                if let match = findBestDeparture(in: arrivi, line: line, expectedHeadsign: leg.headsign, earliestBoardTime: earliest, refNow: now) {
                    let dep = match.departure
                    let arr = dep.addingTimeInterval(TimeInterval(rideSec))
                    let newWait = max(0, Int(dep.timeIntervalSince(cursorTime)))
                    updatedLegs.append(
                        leg.updating(
                            durationSeconds: newWait + rideSec,
                            waitSeconds: newWait,
                            scheduledDeparture: dep,
                            scheduledArrival: arr,
                            departureTimeLabel: TimeFormatterUtil.hhmm(dep),
                            isRealtime: match.isRealtime,
                            noUpcomingDeparture: false
                        )
                    )
                    cursorTime = arr
                } else {
                    // When includeScheduledTrips is true, keep scheduled routes visible right after live ones
                    // (light +8 min tie-breaker). Otherwise apply the full +40 min penalty.
                    penaltyMinutes += includeScheduledTrips ? 8.0 : GTTConfig.noUpcomingDeparturePenaltyMinutes
                    let dep = leg.scheduledDeparture ?? cursorTime.addingTimeInterval(TimeInterval(leg.waitSeconds))
                    let arr = dep.addingTimeInterval(TimeInterval(rideSec))
                    updatedLegs.append(
                        leg.updating(
                            scheduledDeparture: dep,
                            scheduledArrival: arr,
                            isRealtime: false,
                            noUpcomingDeparture: true
                        )
                    )
                    cursorTime = arr
                }
            } else {
                // PHASE 2: Validate 1st / 2nd transfer arrival at the transfer stop.
                let estimatedArrival = cursorTime
                let requiredBuffer = max(minTransferMinutes, GTTConfig.minTransferMinutes)
                let earliestBoard = estimatedArrival.addingTimeInterval(TimeInterval(requiredBuffer * 60))

                if let match = findBestDeparture(in: arrivi, line: line, expectedHeadsign: leg.headsign, earliestBoardTime: earliestBoard, refNow: now) {
                    let matchedDep = match.departure
                    let margin = Int(floor(matchedDep.timeIntervalSince(estimatedArrival) / 60.0))
                    let missedPlanned: Bool
                    if let planned = leg.scheduledDeparture {
                        missedPlanned = matchedDep > planned.addingTimeInterval(120)
                    } else {
                        missedPlanned = false
                    }

                    let status: TransferStatus
                    if missedPlanned {
                        status = .missed
                    } else if margin <= 2 {
                        status = .tight
                    } else {
                        status = .comfortable
                    }

                    let newWait = max(0, Int(matchedDep.timeIntervalSince(estimatedArrival)))
                    let newArr = matchedDep.addingTimeInterval(TimeInterval(rideSec))
                    let check = TransferConnectionCheck(
                        transferStop: stop,
                        lineName: match.matchedLineName,
                        estimatedArrivalAtTransfer: estimatedArrival,
                        matchedDeparture: matchedDep,
                        departureLabel: TimeFormatterUtil.hhmm(matchedDep),
                        marginMinutes: margin,
                        isRealtime: match.isRealtime,
                        status: status,
                        checkedAt: now
                    )

                    updatedLegs.append(
                        leg.updating(
                            durationSeconds: newWait + rideSec,
                            waitSeconds: newWait,
                            scheduledDeparture: matchedDep,
                            scheduledArrival: newArr,
                            departureTimeLabel: TimeFormatterUtil.hhmm(matchedDep),
                            isRealtime: match.isRealtime,
                            transferCheck: check
                        )
                    )
                    cursorTime = newArr
                } else {
                    let check = TransferConnectionCheck(
                        transferStop: stop,
                        lineName: line.shortName,
                        estimatedArrivalAtTransfer: estimatedArrival,
                        matchedDeparture: includeScheduledTrips ? leg.scheduledDeparture : nil,
                        departureLabel: includeScheduledTrips ? leg.departureTimeLabel : nil,
                        marginMinutes: nil,
                        isRealtime: false,
                        status: includeScheduledTrips ? .scheduledOnly : .missed,
                        checkedAt: now
                    )
                    penaltyMinutes += includeScheduledTrips ? 4.0 : 15.0
                    let fallbackArr = leg.scheduledArrival ?? estimatedArrival.addingTimeInterval(TimeInterval(leg.durationSeconds))
                    updatedLegs.append(leg.updating(isRealtime: false, transferCheck: check))
                    cursorTime = fallbackArr
                }
            }
        }

        let totalSec = max(60, Int(cursorTime.timeIntervalSince(startTime)))
        let updated = TripOption(
            id: option.id,
            legs: updatedLegs,
            totalDurationSeconds: totalSec,
            totalWalkMeters: option.totalWalkMeters,
            transfers: option.transfers,
            hasAnyDeviation: option.hasAnyDeviation,
            hasSkippedStop: option.hasSkippedStop,
            scoreMinutes: option.scoreMinutes + penaltyMinutes,
            departureTime: startTime,
            arrivalTime: cursorTime
        )
        return (updated, localCache)
    }

    private struct DepartureMatch {
        let departure: Date
        let isRealtime: Bool
        let matchedLineName: String
    }

    private func findBestDeparture(
        in response: StopArrivalsResponse,
        line: TransitLine,
        expectedHeadsign: String?,
        earliestBoardTime: Date,
        refNow: Date
    ) -> DepartureMatch? {
        let matchingLines = response.lines.filter { candidate in
            RouteKeyNormalizer.matches(candidate.linea, line.shortName) ||
            (candidate.lineaAlias.map { RouteKeyNormalizer.matches($0, line.shortName) } ?? false)
        }
        guard !matchingLines.isEmpty else { return nil }

        let directionFiltered = matchingLines.filter {
            RouteKeyNormalizer.isDirectionCompatible(arrivalDirection: $0.direzione, expectedHeadsign: expectedHeadsign)
        }
        let pool = directionFiltered.isEmpty ? matchingLines : directionFiltered

        var best: DepartureMatch?
        for arrLine in pool {
            for arrival in arrLine.passaggi {
                guard let date = arrival.date(relativeTo: refNow), date >= earliestBoardTime else {
                    continue
                }
                if let current = best {
                    if date < current.departure || (date == current.departure && arrival.isRealtime && !current.isRealtime) {
                        best = DepartureMatch(departure: date, isRealtime: arrival.isRealtime, matchedLineName: arrLine.linea)
                    }
                } else {
                    best = DepartureMatch(departure: date, isRealtime: arrival.isRealtime, matchedLineName: arrLine.linea)
                }
            }
        }
        return best
    }
}

private extension Array {
    mutating func add(_ element: Element) {
        append(element)
    }
}
