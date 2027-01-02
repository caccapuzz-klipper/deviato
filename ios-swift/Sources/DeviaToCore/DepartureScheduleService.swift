import Foundation

/// Builds a complete Google Maps-style departures board (`LegDeparturesBoard`) for a transit leg:
/// - Lists up to 12 upcoming departures (merging live GPS + scheduled GTFS / GTT times).
/// - Provides full stop-by-stop schedules (including previous stops before boarding) for every run.
public struct DepartureScheduleService: Sendable {
    public init() {}

    public func loadBoard(
        for leg: TripLeg,
        at referenceDate: Date = Date(),
        repository: GTTDataRepository,
        liveClient: any GTTLiveArrivalsFetching,
        calendar: Calendar = .current
    ) async -> LegDeparturesBoard? {
        guard let line = leg.line, let boardingStop = leg.fromStop else {
            return nil
        }

        let shapes = (try? await repository.loadShapes(routeId: line.routeId)) ?? []
        let lineStatus = try? await repository.loadLineStatus(line: line)
        let preferredDir = leg.directionId

        let selectedShape: RouteShape? = {
            if let dir = preferredDir {
                if let match = shapes
                    .filter({ $0.directionId == dir && $0.stops.contains(where: { $0.id == boardingStop.id }) })
                    .max(by: { $0.tripCount < $1.tripCount }) {
                    return match
                }
            }
            if let anyContaining = shapes
                .filter({ $0.stops.contains(where: { $0.id == boardingStop.id }) })
                .max(by: { $0.tripCount < $1.tripCount }) {
                return anyContaining
            }
            if let dir = preferredDir, let main = lineStatus?.mainShape(directionId: dir) {
                return main
            }
            return shapes.max(by: { $0.tripCount < $1.tripCount })
        }()

        let effectiveDirection = preferredDir ?? selectedShape?.directionId ?? 0
        let headsign = (leg.headsign?.isEmpty == false ? leg.headsign : nil)
            ?? (selectedShape?.headsign.isEmpty == false ? selectedShape?.headsign : nil)
            ?? line.longName
            ?? line.shortName

        let reports = lineStatus?.ongoingReports(forShapeId: selectedShape?.shapeId, at: referenceDate) ?? []
        let skippedStopIds = lineStatus?.ongoingSkippedStopIds(forShapeId: selectedShape?.shapeId, at: referenceDate) ?? []

        let targetLines = leg.alternativeLines.isEmpty ? [line] : leg.alternativeLines

        var gtfsRuns: [ScheduledDepartureRun] = []
        if let timetable = await repository.loadTimetable() {
            gtfsRuns = extractGTFSRuns(
                from: timetable,
                lines: targetLines,
                directionId: preferredDir,
                boardingStop: boardingStop,
                defaultHeadsign: headsign,
                referenceDate: referenceDate,
                skippedStopIds: skippedStopIds,
                calendar: calendar
            )
        }

        var mergedByTimeLabel: [String: ScheduledDepartureRun] = [:]
        var pureLiveByTimeLabel: [String: ScheduledDepartureRun] = [:]
        for run in gtfsRuns {
            insertOrUpgrade(run, into: &mergedByTimeLabel)
        }

        // Fetch live + scheduled GTT stop arrivals for non-metro lines from recent (-15 min) through upcoming (+75 min)
        // so 2nd/3rd transfer legs also get live GTT ETAs when inspected.
        let deltaFromNow = referenceDate.timeIntervalSinceNow
        if !leg.isMetroStatic,
           deltaFromNow >= -15 * 60 && deltaFromNow <= 75 * 60,
           let stopCode = boardingStop.code,
           !stopCode.isEmpty,
           let arrivi = try? await liveClient.fetchStopArrivals(stopCode: stopCode, stopId: boardingStop.id) {
            let matchingLines = arrivi.lines.filter { candidate in
                targetLines.contains { target in
                    RouteKeyNormalizer.matches(candidate.linea, target.shortName) ||
                    (candidate.lineaAlias.map { RouteKeyNormalizer.matches($0, target.shortName) } ?? false)
                }
            }
            let dirFiltered = matchingLines.filter {
                RouteKeyNormalizer.isDirectionCompatible(
                    arrivalDirection: $0.direzione,
                    arrivalShortDirection: $0.direzioneBreve,
                    expectedHeadsign: headsign
                )
            }
            let pool = dirFiltered.isEmpty ? matchingLines : dirFiltered
            let rtCutoff = referenceDate.addingTimeInterval(-60)
            let prCutoff = referenceDate.addingTimeInterval(-30)
            var consumedGTFSLabels = Set<String>()

            for arrLine in pool {
                for arrival in arrLine.passaggi {
                    let cutoff = arrival.isRealtime ? rtCutoff : prCutoff
                    guard let depDate = arrival.date(relativeTo: referenceDate, calendar: calendar),
                          depDate >= cutoff else {
                        continue
                    }
                    let label = TimeFormatterUtil.hhmm(depDate, calendar: calendar)
                    let resolvedHeadsign = arrLine.direzione.isEmpty ? headsign : arrLine.direzione

                    // Match nearest unconsumed GTFS run within ±8 min to preserve exact stop-by-stop deltas,
                    // and remove the replaced GTFS slot so shifted live trips never leave a ghost scheduled copy.
                    let matchedGTFS = gtfsRuns
                        .filter { !consumedGTFSLabels.contains($0.timeLabel) }
                        .min { lhs, rhs in
                            abs(lhs.departureDate.timeIntervalSince(depDate)) < abs(rhs.departureDate.timeIntervalSince(depDate))
                        }
                    let stops: [DepartureStopTime]
                    if let gtfs = matchedGTFS,
                       abs(gtfs.departureDate.timeIntervalSince(depDate)) <= 8 * 60 {
                        consumedGTFSLabels.insert(gtfs.timeLabel)
                        mergedByTimeLabel.removeValue(forKey: gtfs.timeLabel)
                        let shift = depDate.timeIntervalSince(gtfs.departureDate)
                        stops = shiftStops(
                            gtfs.stops,
                            by: shift,
                            isRealtime: arrival.isRealtime,
                            referenceDate: referenceDate,
                            calendar: calendar
                        )
                    } else if let shape = selectedShape {
                        stops = buildEstimatedStops(
                            for: shape,
                            boardingStop: boardingStop,
                            departureDate: depDate,
                            isMetro: line.isMetro,
                            isRealtime: arrival.isRealtime,
                            skippedStopIds: skippedStopIds,
                            referenceDate: referenceDate,
                            calendar: calendar
                        )
                    } else {
                        stops = [
                            DepartureStopTime(
                                stop: boardingStop,
                                stopIndex: 0,
                                scheduledTime: depDate,
                                timeLabel: label,
                                isRealtime: arrival.isRealtime,
                                isBoardingStop: true,
                                isBeforeBoarding: false,
                                isSkipped: skippedStopIds.contains(boardingStop.id)
                            ),
                        ]
                    }

                    let run = ScheduledDepartureRun(
                        id: "\(label)-\(arrival.isRealtime ? "rt" : "pr")",
                        departureDate: depDate,
                        timeLabel: label,
                        isRealtime: arrival.isRealtime,
                        headsign: resolvedHeadsign,
                        stops: stops
                    )
                    insertOrUpgrade(run, into: &mergedByTimeLabel)
                    if arrival.isRealtime {
                        insertOrUpgrade(run, into: &pureLiveByTimeLabel)
                    }
                }
            }
        }

        // Fallback when neither GTFS nor live arrivals returned runs (e.g. Metro M1 without orari.bin.gz).
        if mergedByTimeLabel.isEmpty {
            let fallbackDates: [(date: Date, isRealtime: Bool)]
            if !leg.upcomingDepartures.isEmpty {
                fallbackDates = leg.upcomingDepartures.compactMap { dep in
                    guard let d = dep.departureDate else { return nil }
                    return (d, leg.isMetroStatic ? false : dep.isRealtime)
                }
            } else if let scheduled = leg.scheduledDeparture {
                fallbackDates = [(scheduled, leg.isMetroStatic ? false : leg.isRealtime)]
            } else {
                fallbackDates = [(referenceDate, false)]
            }

            for entry in fallbackDates {
                let label = TimeFormatterUtil.hhmm(entry.date, calendar: calendar)
                let stops: [DepartureStopTime]
                if let shape = selectedShape {
                    stops = buildEstimatedStops(
                        for: shape,
                        boardingStop: boardingStop,
                        departureDate: entry.date,
                        isMetro: line.isMetro,
                        isRealtime: entry.isRealtime,
                        skippedStopIds: skippedStopIds,
                        referenceDate: referenceDate,
                        calendar: calendar
                    )
                } else {
                    stops = [
                        DepartureStopTime(
                            stop: boardingStop,
                            stopIndex: 0,
                            scheduledTime: entry.date,
                            timeLabel: label,
                            isRealtime: entry.isRealtime,
                            isBoardingStop: true,
                            isBeforeBoarding: false,
                            isSkipped: skippedStopIds.contains(boardingStop.id)
                        ),
                    ]
                }
                let run = ScheduledDepartureRun(
                    id: "\(label)-fb",
                    departureDate: entry.date,
                    timeLabel: label,
                    isRealtime: entry.isRealtime,
                    headsign: headsign,
                    stops: stops
                )
                insertOrUpgrade(run, into: &mergedByTimeLabel)
            }
        }

        let runs = Array(
            mergedByTimeLabel.values
                .sorted { $0.departureDate < $1.departureDate }
                .prefix(12)
        )
        let pureLiveRuns = leg.isMetroStatic
            ? []
            : Array(
                pureLiveByTimeLabel.values
                    .sorted { $0.departureDate < $1.departureDate }
                    .prefix(12)
            )
        let sortedGTFS = Array(
            gtfsRuns
                .sorted { $0.departureDate < $1.departureDate }
                .prefix(16)
        )
        let pureScheduledRuns = sortedGTFS.isEmpty
            ? runs.filter { !$0.isRealtime }
            : sortedGTFS

        return LegDeparturesBoard(
            line: line,
            boardingStop: boardingStop,
            directionId: effectiveDirection,
            headsign: headsign,
            shape: selectedShape,
            reports: reports,
            skippedStopIds: skippedStopIds,
            runs: runs,
            liveRuns: pureLiveRuns,
            scheduledRuns: pureScheduledRuns
        )
    }

    // MARK: - Helpers

    private func insertOrUpgrade(_ candidate: ScheduledDepartureRun, into map: inout [String: ScheduledDepartureRun]) {
        if let existing = map[candidate.timeLabel] {
            if candidate.isRealtime && !existing.isRealtime {
                map[candidate.timeLabel] = candidate
            } else if candidate.isRealtime == existing.isRealtime && candidate.stops.count > existing.stops.count {
                map[candidate.timeLabel] = candidate
            }
        } else {
            map[candidate.timeLabel] = candidate
        }
    }

    private func extractGTFSRuns(
        from timetable: TimetableBundle,
        lines: [TransitLine],
        directionId: Int?,
        boardingStop: TransitStop,
        defaultHeadsign: String,
        referenceDate: Date,
        skippedStopIds: Set<String>,
        calendar: Calendar
    ) -> [ScheduledDepartureRun] {
        if let handle = timetable.rustHandle {
            return RustRaptorEngine.stopDepartures(
                handle: handle,
                stopId: boardingStop.id,
                lines: lines,
                directionId: directionId,
                defaultHeadsign: defaultHeadsign,
                referenceDate: referenceDate,
                calendarStartDate: timetable.calendarStartDate,
                skippedStopIds: skippedStopIds,
                calendar: calendar
            )
        }
        guard let boardStopIdx = timetable.stopIndexById[boardingStop.id] else {
            return []
        }

        let comps = calendar.dateComponents([.hour, .minute], from: referenceDate)
        let refMinute = (comps.hour ?? 0) * 60 + (comps.minute ?? 0)
        let todayStart = calendar.startOfDay(for: referenceDate)
        let todayMask = ServiceDayMask.forDate(referenceDate, calendar: calendar)

        var queries: [(serviceDate: Date, dayMask: Int, startOfDay: Date, baseMin: Int)] = [
            (referenceDate, todayMask, todayStart, refMinute),
        ]
        if refMinute < 120, let yesterday = calendar.date(byAdding: .day, value: -1, to: referenceDate) {
            queries.append((
                yesterday,
                ServiceDayMask.forDate(yesterday, calendar: calendar),
                calendar.startOfDay(for: yesterday),
                refMinute + 1440
            ))
        }

        var collected: [ScheduledDepartureRun] = []

        for q in queries {
            let minBound = q.baseMin - 2
            let maxBound = q.baseMin + 240

            for entry in timetable.patternsByStop[boardStopIdx] {
                let pattern = timetable.patterns[entry.patternIdx]
                let matchesLine = lines.contains { line in
                    pattern.routeId == line.routeId ||
                    RouteKeyNormalizer.matches(pattern.shortName, line.shortName)
                }
                guard matchesLine else { continue }
                if let directionId, pattern.directionId != directionId { continue }

                let boardPos = entry.stopPos
                for trip in pattern.trips where trip.runsOn(
                    date: q.serviceDate,
                    calendarStart: timetable.calendarStartDate,
                    fallbackMask: q.dayMask,
                    calendar: calendar
                ) {
                    guard boardPos < trip.departureMinutes.count else { continue }
                    let depMin = trip.departureMinutes[boardPos]
                    guard depMin >= minBound && depMin <= maxBound else { continue }

                    let depDate = q.startOfDay.addingTimeInterval(TimeInterval(depMin * 60))
                    let depLabel = TimeFormatterUtil.formatMinutesOfDay(depMin)
                    let stopCount = pattern.stopIndices.count
                    var stopTimes: [DepartureStopTime] = []
                    stopTimes.reserveCapacity(stopCount)

                    for pos in 0..<stopCount {
                        let sIdx = pattern.stopIndices[pos]
                        guard sIdx >= 0 && sIdx < timetable.stops.count else { continue }
                        let stop = timetable.stops[sIdx].toTransitStop()
                        let rawMin: Int
                        if pos < trip.departureMinutes.count {
                            rawMin = (pos == stopCount - 1 && pos < trip.arrivalMinutes.count)
                                ? trip.arrivalMinutes[pos]
                                : trip.departureMinutes[pos]
                        } else if pos < trip.arrivalMinutes.count {
                            rawMin = trip.arrivalMinutes[pos]
                        } else {
                            rawMin = depMin
                        }
                        let tDate = q.startOfDay.addingTimeInterval(TimeInterval(rawMin * 60))
                        stopTimes.append(
                            DepartureStopTime(
                                stop: stop,
                                stopIndex: pos,
                                scheduledTime: tDate,
                                timeLabel: TimeFormatterUtil.formatMinutesOfDay(rawMin),
                                isRealtime: false,
                                isBoardingStop: pos == boardPos,
                                isBeforeBoarding: pos < boardPos,
                                isSkipped: skippedStopIds.contains(stop.id)
                            )
                        )
                    }

                    collected.append(
                        ScheduledDepartureRun(
                            id: "\(trip.tripId)-\(depLabel)",
                            departureDate: depDate,
                            timeLabel: depLabel,
                            isRealtime: false,
                            headsign: pattern.headsign.isEmpty ? defaultHeadsign : pattern.headsign,
                            stops: stopTimes
                        )
                    )
                }
            }
        }

        return collected
    }

    private func shiftStops(
        _ stops: [DepartureStopTime],
        by delta: TimeInterval,
        isRealtime: Bool,
        referenceDate: Date,
        calendar: Calendar
    ) -> [DepartureStopTime] {
        stops.map { item in
            let shifted = item.scheduledTime.addingTimeInterval(delta)
            let isPastBeforeBoard = item.isBeforeBoarding && shifted < referenceDate
            return DepartureStopTime(
                id: item.id,
                stop: item.stop,
                stopIndex: item.stopIndex,
                scheduledTime: shifted,
                timeLabel: TimeFormatterUtil.hhmm(shifted, calendar: calendar),
                isRealtime: isPastBeforeBoard ? false : isRealtime,
                isBoardingStop: item.isBoardingStop,
                isBeforeBoarding: item.isBeforeBoarding,
                isSkipped: item.isSkipped
            )
        }
    }

    private func buildEstimatedStops(
        for shape: RouteShape,
        boardingStop: TransitStop,
        departureDate: Date,
        isMetro: Bool,
        isRealtime: Bool,
        skippedStopIds: Set<String>,
        referenceDate: Date,
        calendar: Calendar
    ) -> [DepartureStopTime] {
        let stops = shape.stops
        guard !stops.isEmpty else {
            return [
                DepartureStopTime(
                    stop: boardingStop,
                    stopIndex: 0,
                    scheduledTime: departureDate,
                    timeLabel: TimeFormatterUtil.hhmm(departureDate, calendar: calendar),
                    isRealtime: isRealtime,
                    isBoardingStop: true,
                    isBeforeBoarding: false,
                    isSkipped: skippedStopIds.contains(boardingStop.id)
                ),
            ]
        }

        let boardIdx: Int = {
            if let exact = stops.firstIndex(where: { $0.id == boardingStop.id }) {
                return exact
            }
            return stops.enumerated().min { lhs, rhs in
                lhs.element.coordinate.distance(to: boardingStop.coordinate) <
                    rhs.element.coordinate.distance(to: boardingStop.coordinate)
            }?.offset ?? 0
        }()

        let speed = isMetro ? 8.8 : 4.2
        var cumSec = Array(repeating: 0, count: stops.count)
        for i in 1..<stops.count {
            let sliced = PolylineSlicer.slice(
                points: shape.points,
                from: stops[i - 1].coordinate,
                to: stops[i].coordinate
            )
            let dist = sliced.map(PolylineSlicer.length(of:)) ?? stops[i - 1].coordinate.distance(to: stops[i].coordinate)
            let hopSec = max(35, Int((dist / speed).rounded()))
            cumSec[i] = cumSec[i - 1] + hopSec
        }

        let boardOffset = cumSec[boardIdx]
        return stops.enumerated().map { idx, stop in
            let deltaSec = TimeInterval(cumSec[idx] - boardOffset)
            let time = departureDate.addingTimeInterval(deltaSec)
            let isBefore = idx < boardIdx
            let isPastBeforeBoard = isBefore && time < referenceDate
            return DepartureStopTime(
                stop: stop,
                stopIndex: idx,
                scheduledTime: time,
                timeLabel: TimeFormatterUtil.hhmm(time, calendar: calendar),
                isRealtime: isPastBeforeBoard ? false : isRealtime,
                isBoardingStop: idx == boardIdx,
                isBeforeBoarding: isBefore,
                isSkipped: skippedStopIds.contains(stop.id)
            )
        }
    }
}
