import Foundation

/// Google Encoded Polyline codec (default precision = 6, matching GTT published data).
public enum PolylineCodec {
    public static func decode(_ encoded: String, precision: Int = 6) -> [GeoCoordinate] {
        guard !encoded.isEmpty else { return [] }
        let factor = pow(10.0, Double(precision))
        let bytes = Array(encoded.utf8)
        var index = 0
        var lat = 0
        var lon = 0
        var coordinates: [GeoCoordinate] = []
        coordinates.reserveCapacity(bytes.count / 4)

        while index < bytes.count {
            guard let dLat = decodeDelta(bytes: bytes, index: &index),
                  let dLon = decodeDelta(bytes: bytes, index: &index) else {
                break
            }
            lat += dLat
            lon += dLon
            coordinates.append(
                GeoCoordinate(
                    latitude: Double(lat) / factor,
                    longitude: Double(lon) / factor
                )
            )
        }
        return coordinates
    }

    public static func encode(_ coordinates: [GeoCoordinate], precision: Int = 6) -> String {
        let factor = pow(10.0, Double(precision))
        var result = ""
        var prevLat = 0
        var prevLon = 0

        for coord in coordinates {
            let lat = Int((coord.latitude * factor).rounded())
            let lon = Int((coord.longitude * factor).rounded())
            encodeDelta(lat - prevLat, into: &result)
            encodeDelta(lon - prevLon, into: &result)
            prevLat = lat
            prevLon = lon
        }
        return result
    }

    private static func decodeDelta(bytes: [UInt8], index: inout Int) -> Int? {
        var result = 0
        var shift = 0
        var byte: Int
        repeat {
            guard index < bytes.count else { return nil }
            byte = Int(bytes[index]) - 63
            index += 1
            result |= (byte & 0x1F) << shift
            shift += 5
        } while byte >= 0x20
        return (result & 1) != 0 ? ~(result >> 1) : (result >> 1)
    }

    private static func encodeDelta(_ value: Int, into output: inout String) {
        var v = value < 0 ? ~(value << 1) : (value << 1)
        while v >= 0x20 {
            let scalar = UnicodeScalar(((0x20 | (v & 0x1F)) + 63))!
            output.append(Character(scalar))
            v >>= 5
        }
        let scalar = UnicodeScalar(v + 63)!
        output.append(Character(scalar))
    }
}

/// Projects stops onto real GTFS `shapes.txt` polylines and slices exact road geometry
/// between boarding and alighting stops (preventing straight diagonal lines).
public enum PolylineSlicer {
    public struct ProjectionResult: Sendable, Equatable {
        public let segmentIndex: Int
        public let projectedPoint: GeoCoordinate
        public let distanceFromPointMeters: Double
        public let progressMeters: Double
    }

    /// Computes cumulative arc-length distances for each vertex in `points`.
    public static func cumulativeDistances(_ points: [GeoCoordinate]) -> [Double] {
        guard !points.isEmpty else { return [] }
        var cum = Array(repeating: 0.0, count: points.count)
        for i in 1..<points.count {
            cum[i] = cum[i - 1] + points[i - 1].distance(to: points[i])
        }
        return cum
    }

    /// Total polyline length in meters.
    public static func length(of points: [GeoCoordinate]) -> Double {
        guard points.count >= 2 else { return 0 }
        var total = 0.0
        for i in 1..<points.count {
            total += points[i - 1].distance(to: points[i])
        }
        return total
    }

    /// Projects `target` onto the closest segment of `points` using a local equirectangular metric plane.
    public static func project(_ target: GeoCoordinate, onto points: [GeoCoordinate], cumulative: [Double]? = nil) -> ProjectionResult? {
        guard !points.isEmpty else { return nil }
        if points.count == 1 {
            return ProjectionResult(
                segmentIndex: 0,
                projectedPoint: points[0],
                distanceFromPointMeters: target.distance(to: points[0]),
                progressMeters: 0
            )
        }

        let cum = cumulative ?? cumulativeDistances(points)
        let cosLat = cos(GTTConfig.refLatitude * .pi / 180.0)
        let metersPerDegLat = 111_320.0
        let metersPerDegLon = 111_320.0 * cosLat

        func toXY(_ c: GeoCoordinate) -> (Double, Double) {
            ((c.longitude - target.longitude) * metersPerDegLon, (c.latitude - target.latitude) * metersPerDegLat)
        }

        var bestDist = Double.infinity
        var bestSeg = 0
        var bestPoint = points[0]
        var bestProgress = 0.0

        for i in 0..<(points.count - 1) {
            let a = points[i]
            let b = points[i + 1]
            let (ax, ay) = toXY(a)
            let (bx, by) = toXY(b)
            let dx = bx - ax
            let dy = by - ay
            let lenSq = dx * dx + dy * dy
            let t: Double
            if lenSq < 1e-9 {
                t = 0.0
            } else {
                // Target is at (0, 0) in local XY plane.
                t = max(0.0, min(1.0, -(ax * dx + ay * dy) / lenSq))
            }
            let px = ax + t * dx
            let py = ay + t * dy
            let dist = sqrt(px * px + py * py)
            if dist < bestDist {
                bestDist = dist
                bestSeg = i
                bestPoint = GeoCoordinate(
                    latitude: a.latitude + t * (b.latitude - a.latitude),
                    longitude: a.longitude + t * (b.longitude - a.longitude)
                )
                let segLen = cum[i + 1] - cum[i]
                bestProgress = cum[i] + t * segLen
            }
        }

        return ProjectionResult(
            segmentIndex: bestSeg,
            projectedPoint: bestPoint,
            distanceFromPointMeters: bestDist,
            progressMeters: bestProgress
        )
    }

    /// Slices the exact forward road segment from `from` to `to` along `points`.
    /// Returns `nil` if `from` does not precede `to` along the polyline.
    public static func slice(points: [GeoCoordinate], from: GeoCoordinate, to: GeoCoordinate) -> [GeoCoordinate]? {
        guard points.count >= 2 else { return nil }
        let cum = cumulativeDistances(points)
        guard let start = project(from, onto: points, cumulative: cum),
              let end = project(to, onto: points, cumulative: cum),
              end.progressMeters > start.progressMeters else {
            return nil
        }

        var result: [GeoCoordinate] = [start.projectedPoint]
        if start.segmentIndex < end.segmentIndex {
            for idx in (start.segmentIndex + 1)...end.segmentIndex {
                let candidate = points[idx]
                if let last = result.last, last.distance(to: candidate) > 0.5 {
                    result.append(candidate)
                }
            }
        }
        if let last = result.last, last.distance(to: end.projectedPoint) > 0.5 {
            result.append(end.projectedPoint)
        } else if result.count == 1 {
            result.append(end.projectedPoint)
        }
        return result.count >= 2 ? result : nil
    }

    /// Resolves the best real GTFS road geometry between `fromStop` and `toStop`
    /// using the loaded shapes for a line.
    public static func resolveTransitGeometry(
        shapes: [RouteShape],
        preferredDirection: Int?,
        fromStop: TransitStop,
        toStop: TransitStop,
        maxProjectionDistanceMeters: Double = 180.0
    ) -> [GeoCoordinate] {
        guard !shapes.isEmpty else {
            return [fromStop.coordinate, toStop.coordinate]
        }

        let orderedShapes = shapes.sorted { lhs, rhs in
            let lPref = (preferredDirection != nil && lhs.directionId == preferredDirection) ? 1 : 0
            let rPref = (preferredDirection != nil && rhs.directionId == preferredDirection) ? 1 : 0
            if lPref != rPref { return lPref > rPref }
            return lhs.tripCount > rhs.tripCount
        }

        // 1. Exact stop-ID sequence match (fromIdx < toIdx).
        for shape in orderedShapes where shape.points.count >= 2 {
            if let fromIdx = shape.stops.firstIndex(where: { $0.id == fromStop.id }),
               let toIdx = shape.stops.firstIndex(where: { $0.id == toStop.id }),
               fromIdx < toIdx,
               let sliced = slice(points: shape.points, from: fromStop.coordinate, to: toStop.coordinate) {
                return sliced
            }
        }

        // 2. Fallback: geometric projection on all shapes (pick closest forward match).
        var bestSliced: [GeoCoordinate]?
        var bestError = Double.infinity
        for shape in orderedShapes where shape.points.count >= 2 {
            let cum = cumulativeDistances(shape.points)
            guard let start = project(fromStop.coordinate, onto: shape.points, cumulative: cum),
                  let end = project(toStop.coordinate, onto: shape.points, cumulative: cum),
                  end.progressMeters > start.progressMeters,
                  start.distanceFromPointMeters <= maxProjectionDistanceMeters,
                  end.distanceFromPointMeters <= maxProjectionDistanceMeters else {
                continue
            }
            let err = start.distanceFromPointMeters + end.distanceFromPointMeters
            if err < bestError,
               let sliced = slice(points: shape.points, from: fromStop.coordinate, to: toStop.coordinate) {
                bestError = err
                bestSliced = sliced
            }
        }

        return bestSliced ?? [fromStop.coordinate, toStop.coordinate]
    }
}
