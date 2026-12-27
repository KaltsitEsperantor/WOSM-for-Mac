import Foundation

/// Geometry helpers backing the align, orthogonalize, simplify, mirror and circle tools.
public enum GeometryTools {
    /// Axis-aligns a ring/line: the longest edge picks the initial axis and each following
    /// segment alternates between horizontal and vertical, keeping the closest original coordinate.
    public static func orthogonalize(_ part: [GeoPoint]) -> [GeoPoint] {
        guard part.count >= 3 else { return part }
        let closed = part.first == part.last
        var points = closed ? Array(part.dropLast()) : part
        if closed && points.count % 2 == 1 { points.removeLast() } // orthogonal rings need an even vertex count
        guard points.count >= (closed ? 4 : 3) else { return part }

        // Start from the longest edge so the main building side stays horizontal/vertical.
        var bestIndex = 0
        var bestLength = -1.0
        let edgeCount = closed ? points.count : points.count - 1
        for i in 0..<edgeCount {
            let a = points[i]
            let b = points[(i + 1) % points.count]
            let frame = LocalMetricFrame.create(origin: a)
            let d = frame.delta(from: a, to: b)
            let length = d.x * d.x + d.y * d.y
            if length > bestLength {
                bestLength = length
                bestIndex = i
            }
        }
        if bestIndex != 0 { points = Array(points[bestIndex...]) + Array(points[..<bestIndex]) }

        let firstDelta = LocalMetricFrame.create(origin: points[0]).delta(from: points[0], to: points[1])
        let firstIsHorizontal = abs(firstDelta.x) >= abs(firstDelta.y)
        var result: [GeoPoint] = [points[0]]
        for i in 1..<points.count {
            let previous = result[i - 1]
            let current = points[i]
            let horizontal = (i % 2 == 1) ? firstIsHorizontal : !firstIsHorizontal
            let next: GeoPoint
            if horizontal {
                next = GeoPoint(longitude: current.longitude, latitude: previous.latitude)
            } else {
                next = GeoPoint(longitude: previous.longitude, latitude: current.latitude)
            }
            result.append(next)
        }
        if closed {
            // The closing edge has the opposite orientation of the last processed edge.
            let lastEdgeHorizontal = ((points.count - 1) % 2 == 1) ? firstIsHorizontal : !firstIsHorizontal
            let closingIsHorizontal = !lastEdgeHorizontal
            let last = result[result.count - 1]
            if closingIsHorizontal {
                result[result.count - 1] = GeoPoint(longitude: last.longitude, latitude: result[0].latitude)
            } else {
                result[result.count - 1] = GeoPoint(longitude: result[0].longitude, latitude: last.latitude)
            }
            result.append(result[0])
        }
        return result
    }

    /// Moves every point radially onto a circle centered at the centroid (mean radius).
    public static func alignInCircle(_ part: [GeoPoint]) -> [GeoPoint] {
        guard part.count >= 3 else { return part }
        let closed = part.first == part.last
        var points = closed ? Array(part.dropLast()) : part
        guard points.count >= 3 else { return part }
        let center = GeoPoint(
            longitude: points.reduce(0) { $0 + $1.longitude } / Double(points.count),
            latitude: points.reduce(0) { $0 + $1.latitude } / Double(points.count))
        let frame = LocalMetricFrame.create(origin: center)
        var local: [LocalPoint] = points.map { frame.project($0) }
        let radius = local.reduce(0) { $0 + sqrt($1.x * $1.x + $1.y * $1.y) } / Double(local.count)
        guard radius > 0 else { return part }
        for i in local.indices {
            let d = sqrt(local[i].x * local[i].x + local[i].y * local[i].y)
            if d > 1e-9 {
                local[i] = LocalPoint(x: local[i].x / d * radius, y: local[i].y / d * radius)
            } else {
                local[i] = LocalPoint(x: radius, y: 0)
            }
        }
        var result = local.map { frame.unproject($0) }
        if closed { result.append(result[0]) }
        return result
    }

    /// Projects points onto the straight line between the first and last point.
    public static func alignInLine(_ part: [GeoPoint]) -> [GeoPoint] {
        guard part.count >= 2, let first = part.first, let last = part.last, first != last else { return part }
        let frame = LocalMetricFrame.create(origin: first)
        let a = frame.project(first)
        let b = frame.project(last)
        let dx = b.x - a.x
        let dy = b.y - a.y
        let lengthSquared = dx * dx + dy * dy
        guard lengthSquared > 0 else { return part }
        return part.map { point in
            let p = frame.project(point)
            let t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / lengthSquared
            return frame.unproject(LocalPoint(x: a.x + dx * t, y: a.y + dy * t))
        }
    }

    /// Spaces vertices evenly along the existing path between the first and last vertex.
    public static func distributeAlongLine(_ part: [GeoPoint]) -> [GeoPoint] {
        guard part.count >= 3 else { return part }
        let cumulative = cumulativeLengths(part)
        let total = cumulative.last ?? 0
        guard total > 0 else { return part }
        let frame = LocalMetricFrame.create(origin: part[0])
        var result: [GeoPoint] = [part[0]]
        for i in 1..<(part.count - 1) {
            let target = total * Double(i) / Double(part.count - 1)
            var seg = 0
            while seg < cumulative.count - 2 && cumulative[seg + 1] < target { seg += 1 }
            let segStart = cumulative[seg]
            let segEnd = cumulative[seg + 1]
            let t = segEnd > segStart ? (target - segStart) / (segEnd - segStart) : 0
            // Interpolate in geographic space (short segments: linear is adequate).
            let a = part[seg]
            let b = part[seg + 1]
            result.append(GeoPoint(longitude: a.longitude + (b.longitude - a.longitude) * t, latitude: a.latitude + (b.latitude - a.latitude) * t))
        }
        _ = frame
        result.append(part[part.count - 1])
        return result
    }

    private static func cumulativeLengths(_ part: [GeoPoint]) -> [Double] {
        guard let first = part.first else { return [] }
        let frame = LocalMetricFrame.create(origin: first)
        var result: [Double] = [0]
        var total = 0.0
        for i in 1..<part.count {
            let a = frame.project(part[i - 1])
            let b = frame.project(part[i])
            total += sqrt((b.x - a.x) * (b.x - a.x) + (b.y - a.y) * (b.y - a.y))
            result.append(total)
        }
        return result
    }

    /// Douglas-Peucker simplification with a tolerance in meters.
    public static func simplify(_ part: [GeoPoint], toleranceMeters: Double = 0.5) -> [GeoPoint] {
        guard part.count > 2 else { return part }
        let frame = LocalMetricFrame.create(origin: part[0])
        let local = part.map { frame.project($0) }
        var keep = Set<Int>([0, part.count - 1])
        func recurse(_ start: Int, _ end: Int) {
            guard end > start + 1 else { return }
            let a = local[start]
            let b = local[end]
            let dx = b.x - a.x
            let dy = b.y - a.y
            let length = sqrt(dx * dx + dy * dy)
            var maxDistance = -1.0
            var maxIndex = start
            for i in (start + 1)..<end {
                let p = local[i]
                let distance: Double
                if length < 1e-9 {
                    distance = sqrt((p.x - a.x) * (p.x - a.x) + (p.y - a.y) * (p.y - a.y))
                } else {
                    distance = abs(dy * p.x - dx * p.y + b.x * a.y - b.y * a.x) / length
                }
                if distance > maxDistance {
                    maxDistance = distance
                    maxIndex = i
                }
            }
            if maxDistance > toleranceMeters {
                keep.insert(maxIndex)
                recurse(start, maxIndex)
                recurse(maxIndex, end)
            }
        }
        recurse(0, part.count - 1)
        return keep.sorted().map { part[$0] }
    }

    /// Mirrors a point east-west across the given longitude.
    public static func mirrorEastWest(_ point: GeoPoint, acrossLongitude center: Double) -> GeoPoint {
        GeoPoint(longitude: 2 * center - point.longitude, latitude: point.latitude)
    }

    /// Builds a regular polygon approximating a circle with the given diameter endpoints.
    public static func circle(center: GeoPoint, radiusMeters: Double, segments: Int = 32) -> [GeoPoint] {
        let frame = LocalMetricFrame.create(origin: center)
        var ring: [GeoPoint] = []
        let count = max(8, segments)
        for i in 0..<count {
            let angle = Double(i) / Double(count) * 2 * Double.pi
            ring.append(frame.unproject(LocalPoint(x: cos(angle) * radiusMeters, y: sin(angle) * radiusMeters)))
        }
        ring.append(ring[0])
        return ring
    }
}
