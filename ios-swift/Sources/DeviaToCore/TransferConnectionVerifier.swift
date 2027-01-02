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
        cache: [String: StopArrivalsResponse] = [:],
        calendar: Calendar = TimeFormatterUtil.turinCalendar
    ) async -> (option: TripOption, cache: [String: StopArrivalsResponse]) {
        guard !option.transitLegs.isEmpty else { return (option, cache) }

        var localCache = cache
        let originalStart = option.departureTime ?? now
        var startTime = originalStart
        let initialWalkSeconds: Int = (option.legs.first?.type == .walk) ? (option.legs.first?.durationSeconds ?? 0) : 0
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
                        departureLabel: leg.departureTimeLabel ?? TimeFormatterUtil.hhmm(dep, calendar: calendar),
                        marginMinutes: margin,
                        isRealtime: false,
                        status: .scheduledOnly,
                        checkedAt: now
                    )
                } else {
                    check = nil
                }

                let updatedUpcoming = mergeUpcomingDepartures(
                    liveMatches: [],
                    existingScheduled: leg.upcomingDepartures,
                    selectedDate: dep,
                    isMetroStatic: true,
                    calendar: calendar
                )

                updatedLegs.append(
                    leg.updating(
                        durationSeconds: max(60, Int(arr.timeIntervalSince(cursorTime))),
                        waitSeconds: max(0, Int(dep.timeIntervalSince(cursorTime))),
                        scheduledDeparture: dep,
                        scheduledArrival: arr,
                        departureTimeLabel: leg.departureTimeLabel ?? TimeFormatterUtil.hhmm(dep, calendar: calendar),
                        isRealtime: false,
                        transferCheck: check,
                        upcomingDepartures: updatedUpcoming
                    )
                )
                cursorTime = arr
                continue
            }

            // Bus / Tram leg: query live palina if stop code is present.
            guard let stop = leg.fromStop, let line = leg.line, let code = stop.code, !code.isEmpty else {
                let dep = leg.scheduledDeparture ?? cursorTime.addingTimeInterval(TimeInterval(leg.waitSeconds))
                let arr = dep.addingTimeInterval(TimeInterval(rideSec))
                let updatedUpcoming = mergeUpcomingDepartures(
                    liveMatches: [],
                    existingScheduled: leg.upcomingDepartures,
                    selectedDate: dep,
                    isMetroStatic: false,
                    calendar: calendar
                )
                updatedLegs.append(leg.updating(scheduledDeparture: dep, scheduledArrival: arr, upcomingDepartures: updatedUpcoming))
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
                let updatedUpcoming = mergeUpcomingDepartures(
                    liveMatches: [],
                    existingScheduled: leg.upcomingDepartures,
                    selectedDate: dep,
                    isMetroStatic: false,
                    calendar: calendar
                )
                updatedLegs.append(leg.updating(scheduledDeparture: dep, scheduledArrival: arr, upcomingDepartures: updatedUpcoming))
                cursorTime = arr
                continue
            }

            let targetLines = leg.alternativeLines.isEmpty ? [line] : leg.alternativeLines

            if isFirstTransit {
                // PHASE 1: Validate boarding departure at origin stop.
                // Prefer Live GPS departures arriving within 15 min of the earliest scheduled run.
                let earliestStopArrival = min(cursorTime, now.addingTimeInterval(TimeInterval(initialWalkSeconds)))
                let earliest = earliestStopArrival.addingTimeInterval(-60)
                let matches = findDepartures(in: arrivi, lines: targetLines, expectedHeadsign: leg.headsign, earliestBoardTime: earliest, refNow: now, calendar: calendar)
                if let match = selectPreferredMatch(from: matches) {
                    let dep = match.departure
                    if dep < cursorTime {
                        startTime = max(now, dep.addingTimeInterval(TimeInterval(-initialWalkSeconds)))
                        cursorTime = startTime.addingTimeInterval(TimeInterval(initialWalkSeconds))
                    }
                    if !match.isRealtime {
                        penaltyMinutes += includeScheduledTrips ? 22.0 : GTTConfig.noUpcomingDeparturePenaltyMinutes
                    }
                    let arr = dep.addingTimeInterval(TimeInterval(rideSec))
                    let newWait = max(0, Int(dep.timeIntervalSince(cursorTime)))
                    let matchedLine = targetLines.first(where: { RouteKeyNormalizer.matches($0.shortName, match.matchedLineName) }) ?? line
                    let merged = mergeUpcomingDepartures(
                        liveMatches: matches,
                        existingScheduled: leg.upcomingDepartures,
                        selectedDate: dep,
                        isMetroStatic: false,
                        calendar: calendar
                    )
                    updatedLegs.append(
                        leg.updating(
                            line: matchedLine,
                            durationSeconds: newWait + rideSec,
                            waitSeconds: newWait,
                            scheduledDeparture: dep,
                            scheduledArrival: arr,
                            departureTimeLabel: TimeFormatterUtil.hhmm(dep, calendar: calendar),
                            isRealtime: match.isRealtime,
                            noUpcomingDeparture: false,
                            upcomingDepartures: merged
                        )
                    )
                    cursorTime = arr
                } else {
                    // Strongly prioritize live-tracked surface routes over scheduled-only ones
                    // while keeping Metro M1 competitive on its static schedule.
                    penaltyMinutes += includeScheduledTrips ? 25.0 : GTTConfig.noUpcomingDeparturePenaltyMinutes
                    let dep = leg.scheduledDeparture ?? cursorTime.addingTimeInterval(TimeInterval(leg.waitSeconds))
                    let arr = dep.addingTimeInterval(TimeInterval(rideSec))
                    let merged = mergeUpcomingDepartures(
                        liveMatches: matches,
                        existingScheduled: leg.upcomingDepartures,
                        selectedDate: dep,
                        isMetroStatic: false,
                        calendar: calendar
                    )
                    updatedLegs.append(
                        leg.updating(
                            scheduledDeparture: dep,
                            scheduledArrival: arr,
                            isRealtime: false,
                            noUpcomingDeparture: true,
                            upcomingDepartures: merged
                        )
                    )
                    cursorTime = arr
                }
            } else {
                // PHASE 2: Validate 1st / 2nd transfer arrival at the transfer stop.
                let estimatedArrival = cursorTime
                let requiredBuffer = max(minTransferMinutes, GTTConfig.minTransferMinutes)
                let earliestBoard = estimatedArrival.addingTimeInterval(TimeInterval(requiredBuffer * 60))
                let matches = findDepartures(in: arrivi, lines: targetLines, expectedHeadsign: leg.headsign, earliestBoardTime: earliestBoard, refNow: now, calendar: calendar)

                if let match = selectPreferredMatch(from: matches) {
                    let matchedDep = match.departure
                    if !match.isRealtime {
                        penaltyMinutes += includeScheduledTrips ? 12.0 : 15.0
                    }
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
                    let matchedLine = targetLines.first(where: { RouteKeyNormalizer.matches($0.shortName, match.matchedLineName) }) ?? line
                    let check = TransferConnectionCheck(
                        transferStop: stop,
                        lineName: match.matchedLineName,
                        estimatedArrivalAtTransfer: estimatedArrival,
                        matchedDeparture: matchedDep,
                        departureLabel: TimeFormatterUtil.hhmm(matchedDep, calendar: calendar),
                        marginMinutes: margin,
                        isRealtime: match.isRealtime,
                        status: status,
                        checkedAt: now
                    )
                    let merged = mergeUpcomingDepartures(
                        liveMatches: matches,
                        existingScheduled: leg.upcomingDepartures,
                        selectedDate: matchedDep,
                        isMetroStatic: false,
                        calendar: calendar
                    )

                    updatedLegs.append(
                        leg.updating(
                            line: matchedLine,
                            durationSeconds: newWait + rideSec,
                            waitSeconds: newWait,
                            scheduledDeparture: matchedDep,
                            scheduledArrival: newArr,
                            departureTimeLabel: TimeFormatterUtil.hhmm(matchedDep, calendar: calendar),
                            isRealtime: match.isRealtime,
                            transferCheck: check,
                            upcomingDepartures: merged
                        )
                    )
                    cursorTime = newArr
                } else {
                    let estDep = max(earliestBoard, leg.scheduledDeparture ?? earliestBoard)
                    let estArr = estDep.addingTimeInterval(TimeInterval(rideSec))
                    let check = TransferConnectionCheck(
                        transferStop: stop,
                        lineName: line.shortName,
                        estimatedArrivalAtTransfer: estimatedArrival,
                        matchedDeparture: includeScheduledTrips ? estDep : nil,
                        departureLabel: includeScheduledTrips ? TimeFormatterUtil.hhmm(estDep, calendar: calendar) : nil,
                        marginMinutes: nil,
                        isRealtime: false,
                        status: includeScheduledTrips ? .scheduledOnly : .missed,
                        checkedAt: now
                    )
                    penaltyMinutes += includeScheduledTrips ? 14.0 : 15.0
                    let merged = mergeUpcomingDepartures(
                        liveMatches: matches,
                        existingScheduled: leg.upcomingDepartures,
                        selectedDate: estDep,
                        isMetroStatic: false,
                        calendar: calendar
                    )
                    updatedLegs.append(
                        leg.updating(
                            durationSeconds: max(60, Int(estArr.timeIntervalSince(estimatedArrival))),
                            waitSeconds: max(0, Int(estDep.timeIntervalSince(estimatedArrival))),
                            scheduledDeparture: estDep,
                            scheduledArrival: estArr,
                            departureTimeLabel: TimeFormatterUtil.hhmm(estDep, calendar: calendar),
                            isRealtime: false,
                            transferCheck: check,
                            upcomingDepartures: merged
                        )
                    )
                    cursorTime = estArr
                }
            }
        }

        let totalSec = max(60, Int(cursorTime.timeIntervalSince(startTime)))
        let durationDeltaMin = Double(totalSec - option.totalDurationSeconds) / 60.0
        let waitFromQueryDeltaMin = (startTime.timeIntervalSince(originalStart) / 60.0) * 0.45
        let updatedScore = max(1.0, option.scoreMinutes + durationDeltaMin + waitFromQueryDeltaMin + penaltyMinutes)
        let updated = TripOption(
            id: option.id,
            legs: updatedLegs,
            totalDurationSeconds: totalSec,
            totalWalkMeters: option.totalWalkMeters,
            transfers: option.transfers,
            hasAnyDeviation: option.hasAnyDeviation,
            hasSkippedStop: option.hasSkippedStop,
            scoreMinutes: updatedScore,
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

    private func selectPreferredMatch(from matches: [DepartureMatch]) -> DepartureMatch? {
        guard let firstAny = matches.first else { return nil }
        if let firstLive = matches.first(where: \.isRealtime),
           firstLive.departure.timeIntervalSince(firstAny.departure) <= 15 * 60 {
            return firstLive
        }
        return firstAny
    }

    private func findDepartures(
        in response: StopArrivalsResponse,
        lines: [TransitLine],
        expectedHeadsign: String?,
        earliestBoardTime: Date,
        refNow: Date,
        calendar: Calendar
    ) -> [DepartureMatch] {
        let matchingLines = response.lines.filter { candidate in
            lines.contains { line in
                RouteKeyNormalizer.matches(candidate.linea, line.shortName) ||
                (candidate.lineaAlias.map { RouteKeyNormalizer.matches($0, line.shortName) } ?? false)
            }
        }
        guard !matchingLines.isEmpty else { return [] }

        let directionFiltered = matchingLines.filter {
            RouteKeyNormalizer.isDirectionCompatible(
                arrivalDirection: $0.direzione,
                arrivalShortDirection: $0.direzioneBreve,
                expectedHeadsign: expectedHeadsign
            )
        }
        let pool = directionFiltered.isEmpty ? matchingLines : directionFiltered

        var byMinuteLabel: [String: DepartureMatch] = [:]
        for arrLine in pool {
            for arrival in arrLine.passaggi {
                guard let date = arrival.date(relativeTo: refNow, calendar: calendar), date >= earliestBoardTime else {
                    continue
                }
                let label = TimeFormatterUtil.hhmm(date, calendar: calendar)
                let cand = DepartureMatch(departure: date, isRealtime: arrival.isRealtime, matchedLineName: arrLine.linea)
                if let existing = byMinuteLabel[label] {
                    if cand.isRealtime && !existing.isRealtime {
                        byMinuteLabel[label] = cand
                    }
                } else {
                    byMinuteLabel[label] = cand
                }
            }
        }
        return Array(byMinuteLabel.values.sorted { $0.departure < $1.departure }.prefix(6))
    }

    private func mergeUpcomingDepartures(
        liveMatches: [DepartureMatch],
        existingScheduled: [UpcomingDeparture],
        selectedDate: Date?,
        isMetroStatic: Bool,
        calendar: Calendar
    ) -> [UpcomingDeparture] {
        if isMetroStatic {
            guard !existingScheduled.isEmpty else { return [] }
            return existingScheduled.map { item in
                let matched = selectedDate.flatMap { sel in
                    item.departureDate.map { abs($0.timeIntervalSince(sel)) <= 60 }
                } ?? item.isSelected
                return UpcomingDeparture(
                    timeLabel: item.timeLabel,
                    departureDate: item.departureDate,
                    isRealtime: false,
                    isSelected: matched
                )
            }
        }

        var remainingScheduled = existingScheduled
        // 1-to-1 fuzzy replacement: a live match consumes the nearest GTFS scheduled slot within ±8 min
        // so shifted live buses don't leave ghost scheduled duplicates alongside them.
        var consumedSchedIndices = Set<Int>()
        struct SchedPair {
            let matchIdx: Int
            let schedIdx: Int
            let deltaSec: TimeInterval
        }
        var schedPairs: [SchedPair] = []
        for (mIdx, match) in liveMatches.enumerated() where match.isRealtime {
            let mLabel = TimeFormatterUtil.hhmm(match.departure, calendar: calendar)
            for (sIdx, sched) in remainingScheduled.enumerated() {
                if sched.timeLabel == mLabel {
                    schedPairs.append(SchedPair(matchIdx: mIdx, schedIdx: sIdx, deltaSec: 0))
                } else if let sd = sched.departureDate {
                    let delta = abs(match.departure.timeIntervalSince(sd))
                    if delta <= 8 * 60 {
                        schedPairs.append(SchedPair(matchIdx: mIdx, schedIdx: sIdx, deltaSec: delta))
                    }
                }
            }
        }
        schedPairs.sort { $0.deltaSec < $1.deltaSec }
        var matchedLive = Set<Int>()
        for pair in schedPairs {
            if !matchedLive.contains(pair.matchIdx) && !consumedSchedIndices.contains(pair.schedIdx) {
                matchedLive.insert(pair.matchIdx)
                consumedSchedIndices.insert(pair.schedIdx)
            }
        }
        remainingScheduled = remainingScheduled.enumerated()
            .filter { !consumedSchedIndices.contains($0.offset) }
            .map(\.element)

        let cutoff = selectedDate?.addingTimeInterval(-60)
        if let cutoff {
            remainingScheduled = remainingScheduled.filter { item in
                guard let d = item.departureDate else { return true }
                return d >= cutoff
            }
        }

        var byLabel: [String: (date: Date?, isRealtime: Bool)] = [:]
        for item in remainingScheduled {
            byLabel[item.timeLabel] = (item.departureDate, false)
        }
        for match in liveMatches {
            if let cutoff, match.departure < cutoff {
                continue
            }
            let label = TimeFormatterUtil.hhmm(match.departure, calendar: calendar)
            if let existing = byLabel[label] {
                byLabel[label] = (match.departure, existing.isRealtime || match.isRealtime)
            } else {
                byLabel[label] = (match.departure, match.isRealtime)
            }
        }

        let sorted = byLabel.sorted { lhs, rhs in
            let dl = lhs.value.date ?? .distantFuture
            let dr = rhs.value.date ?? .distantFuture
            if dl != dr { return dl < dr }
            return lhs.key < rhs.key
        }

        let selectedLabel = selectedDate.map { TimeFormatterUtil.hhmm($0, calendar: calendar) }
        return sorted.prefix(5).map { label, info in
            let isSel: Bool
            if let sel = selectedDate, let d = info.date {
                isSel = abs(d.timeIntervalSince(sel)) <= 60
            } else {
                isSel = label == selectedLabel
            }
            return UpcomingDeparture(
                timeLabel: label,
                departureDate: info.date,
                isRealtime: info.isRealtime,
                isSelected: isSel
            )
        }
    }
}

private extension Array {
    mutating func add(_ element: Element) {
        append(element)
    }
}
