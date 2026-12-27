import AppKit
import WOSMCore

/// Renders the bundled Lucide SVG icons (same icon family as the original WPF app's
/// MahApps.Metro.IconPacks.Lucide) into template NSImages without any dependency.
enum LucideIcon {
    private static var cache: [String: NSImage] = [:]

    /// Returns a template image for the given Lucide icon name (e.g. "folder-open").
    static func image(_ name: String, size: CGFloat = 18) -> NSImage? {
        let key = "\(name)@\(size)"
        if let cached = cache[key] { return cached }
        guard let url = AppInfo.resourceDirectory("Icons")?.appendingPathComponent("\(name).svg"),
              let svg = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        let path = parseSVG(svg)
        let scale = NSScreen.main?.backingScaleFactor ?? 2
        let pixels = Int(ceil(size * scale))
        guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: pixels, pixelsHigh: pixels,
                                         bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                         colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0),
              let context = NSGraphicsContext(bitmapImageRep: rep) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context
        let cg = context.cgContext
        cg.setAllowsAntialiasing(true)
        cg.setShouldAntialias(true)
        // 24x24 viewBox with y pointing down, scaled to the requested pixel size.
        cg.translateBy(x: 0, y: CGFloat(pixels))
        cg.scaleBy(x: CGFloat(pixels) / 24.0, y: -CGFloat(pixels) / 24.0)
        cg.addPath(path.cgPath)
        cg.setStrokeColor(NSColor.black.cgColor)
        cg.setLineWidth(2.0)
        cg.setLineCap(.round)
        cg.setLineJoin(.round)
        cg.strokePath()
        context.flushGraphics()
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: size, height: size))
        rep.size = NSSize(width: size, height: size)
        image.addRepresentation(rep)
        image.isTemplate = true
        cache[key] = image
        return image
    }

    // MARK: - SVG parsing

    private static func parseSVG(_ svg: String) -> NSBezierPath {
        let path = NSBezierPath()
        // Path elements
        for d in attributeValues(in: svg, tag: "path", attribute: "d") {
            appendPathData(d, to: path)
        }
        for tag in matches(of: "circle", in: svg) {
            let values = attributes(tag)
            if let cx = double(values["cx"]), let cy = double(values["cy"]), let r = double(values["r"]) {
                path.appendOval(in: CGRect(x: cx - r, y: cy - r, width: r * 2, height: r * 2))
            }
        }
        for tag in matches(of: "ellipse", in: svg) {
            let values = attributes(tag)
            if let cx = double(values["cx"]), let cy = double(values["cy"]), let rx = double(values["rx"]), let ry = double(values["ry"]) {
                path.appendOval(in: CGRect(x: cx - rx, y: cy - ry, width: rx * 2, height: ry * 2))
            }
        }
        for tag in matches(of: "line", in: svg) {
            let v = attributes(tag)
            if let x1 = double(v["x1"]), let y1 = double(v["y1"]), let x2 = double(v["x2"]), let y2 = double(v["y2"]) {
                path.move(to: CGPoint(x: x1, y: y1))
                path.line(to: CGPoint(x: x2, y: y2))
            }
        }
        for tag in matches(of: "rect", in: svg) {
            let v = attributes(tag)
            guard let x = double(v["x"]), let y = double(v["y"]), let w = double(v["width"]), let h = double(v["height"]) else { continue }
            let rx = min(double(v["rx"]) ?? double(v["ry"]) ?? 0, w / 2, h / 2)
            let rect = CGRect(x: x, y: y, width: w, height: h)
            if rx > 0 {
                path.appendRoundedRect(rect, xRadius: rx, yRadius: rx)
            } else {
                path.appendRect(rect)
            }
        }
        for tag in matches(of: "polyline", in: svg) + matches(of: "polygon", in: svg) {
            let v = attributes(tag)
            guard let points = v["points"] else { continue }
            let numbers = parseNumbers(points)
            var index = 0
            var first = true
            while index + 1 < numbers.count {
                let point = CGPoint(x: numbers[index], y: numbers[index + 1])
                if first { path.move(to: point); first = false } else { path.line(to: point) }
                index += 2
            }
            if tag.contains("<polygon") { path.close() }
        }
        return path
    }

    private static func matches(of tag: String, in text: String) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: "<\(tag)\\b[^>]*>", options: []) else { return [] }
        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, options: [], range: range).compactMap { Range($0.range, in: text).map { String(text[$0]) } }
    }

    private static func attributes(_ tag: String) -> [String: String] {
        var result: [String: String] = [:]
        guard let regex = try? NSRegularExpression(pattern: "([a-zA-Z][\\w:-]*)\\s*=\\s*\"([^\"]*)\"", options: []) else { return result }
        let range = NSRange(tag.startIndex..<tag.endIndex, in: tag)
        for match in regex.matches(in: tag, options: [], range: range) {
            if let keyRange = Range(match.range(at: 1), in: tag), let valueRange = Range(match.range(at: 2), in: tag) {
                result[String(tag[keyRange])] = String(tag[valueRange])
            }
        }
        return result
    }

    private static func attributeValues(in text: String, tag: String, attribute: String) -> [String] {
        matches(of: tag, in: text).compactMap { attributes($0)[attribute] }
    }

    private static func double(_ text: String?) -> CGFloat? {
        guard let text = text else { return nil }
        return CGFloat(Double(text.trimmingCharacters(in: .whitespacesAndNewlines)) ?? 0)
    }

    // MARK: - Path data

    private struct Tokenizer {
        let chars: [Character]
        var index = 0

        init(_ text: String) { chars = Array(text) }

        mutating func skipSeparators() {
            while index < chars.count && (chars[index] == " " || chars[index] == "," || chars[index] == "\n" || chars[index] == "\t" || chars[index] == "\r") { index += 1 }
        }

        var isAtEnd: Bool { index >= chars.count }

        mutating func peekCommand() -> Character? {
            skipSeparators()
            guard index < chars.count, chars[index].isLetter else { return nil }
            return chars[index]
        }

        mutating func takeCommand() -> Character? {
            guard let c = peekCommand() else { return nil }
            index += 1
            return c
        }

        mutating func hasNumber() -> Bool {
            skipSeparators()
            guard index < chars.count else { return false }
            let c = chars[index]
            return c.isNumber || c == "-" || c == "+" || c == "."
        }

        mutating func number() -> CGFloat? {
            skipSeparators()
            let start = index
            if index < chars.count && (chars[index] == "+" || chars[index] == "-") { index += 1 }
            var seenDot = false
            var seenDigit = false
            while index < chars.count {
                let c = chars[index]
                if c.isNumber { seenDigit = true; index += 1 }
                else if c == "." && !seenDot { seenDot = true; index += 1 }
                else if (c == "e" || c == "E") && seenDigit {
                    index += 1
                    if index < chars.count && (chars[index] == "+" || chars[index] == "-") { index += 1 }
                } else { break }
            }
            guard index > start, let value = Double(String(chars[start..<index])) else { return nil }
            return CGFloat(value)
        }
    }

    private static func parseNumbers(_ text: String) -> [CGFloat] {
        var tokenizer = Tokenizer(text)
        var values: [CGFloat] = []
        while tokenizer.hasNumber() {
            if let n = tokenizer.number() { values.append(n) } else { break }
        }
        return values
    }

    private static func appendPathData(_ data: String, to path: NSBezierPath) {
        var tokenizer = Tokenizer(data)
        var current = CGPoint.zero
        var subpathStart = CGPoint.zero
        var lastControl: CGPoint?
        var lastCommand: Character = " "
        var command: Character = " "
        while true {
            if let next = tokenizer.peekCommand() {
                command = tokenizer.takeCommand() ?? command
                if command == "z" || command == "Z" {
                    path.close()
                    current = subpathStart
                    lastControl = nil
                    lastCommand = command
                    continue
                }
            } else if command == " " || !tokenizer.hasNumber() {
                break
            }
            let relative = command.isLowercase
            let upper = Character(command.uppercased())
            switch upper {
            case "M":
                guard let x = tokenizer.number(), let y = tokenizer.number() else { return }
                let point = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.move(to: point)
                current = point
                subpathStart = point
                // Subsequent coordinate pairs are implicit line-to commands.
                command = relative ? "l" : "L"
                lastControl = nil
            case "L":
                guard let x = tokenizer.number(), let y = tokenizer.number() else { return }
                let point = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                path.line(to: point)
                current = point
                lastControl = nil
            case "H":
                guard let x = tokenizer.number() else { return }
                let point = CGPoint(x: relative ? current.x + x : x, y: current.y)
                path.line(to: point)
                current = point
                lastControl = nil
            case "V":
                guard let y = tokenizer.number() else { return }
                let point = CGPoint(x: current.x, y: relative ? current.y + y : y)
                path.line(to: point)
                current = point
                lastControl = nil
            case "C":
                guard let x1 = tokenizer.number(), let y1 = tokenizer.number(),
                      let x2 = tokenizer.number(), let y2 = tokenizer.number(),
                      let x = tokenizer.number(), let y = tokenizer.number() else { return }
                let base = relative ? current : .zero
                let c1 = CGPoint(x: base.x + x1, y: base.y + y1)
                let c2 = CGPoint(x: base.x + x2, y: base.y + y2)
                let end = CGPoint(x: base.x + x, y: base.y + y)
                path.curve(to: end, controlPoint1: c1, controlPoint2: c2)
                lastControl = c2
                current = end
            case "S":
                guard let x2 = tokenizer.number(), let y2 = tokenizer.number(),
                      let x = tokenizer.number(), let y = tokenizer.number() else { return }
                let base = relative ? current : .zero
                let reflected: CGPoint
                if let lc = lastControl, ["C", "S"].contains(lastCommand.uppercased()) {
                    reflected = CGPoint(x: 2 * current.x - lc.x, y: 2 * current.y - lc.y)
                } else {
                    reflected = current
                }
                let c2 = CGPoint(x: base.x + x2, y: base.y + y2)
                let end = CGPoint(x: base.x + x, y: base.y + y)
                path.curve(to: end, controlPoint1: reflected, controlPoint2: c2)
                lastControl = c2
                current = end
            case "A":
                guard let rx = tokenizer.number(), let ry = tokenizer.number(),
                      let rotation = tokenizer.number(), let largeArc = tokenizer.number(),
                      let sweep = tokenizer.number(), let x = tokenizer.number(), let y = tokenizer.number() else { return }
                let end = relative ? CGPoint(x: current.x + x, y: current.y + y) : CGPoint(x: x, y: y)
                appendArc(from: current, to: end, rx: rx, ry: ry, rotationDegrees: rotation, largeArc: largeArc != 0, sweep: sweep != 0, to: path)
                current = end
                lastControl = nil
            default:
                // Unsupported command: stop parsing safely.
                return
            }
            lastCommand = command
        }
    }

    /// SVG elliptical arc (endpoint parameterization) sampled into line segments.
    private static func appendArc(from start: CGPoint, to end: CGPoint, rx rxIn: CGFloat, ry ryIn: CGFloat, rotationDegrees: CGFloat, largeArc: Bool, sweep: Bool, to path: NSBezierPath) {
        var rx = abs(rxIn), ry = abs(ryIn)
        if rx < 1e-6 || ry < 1e-6 || start == end {
            path.line(to: end)
            return
        }
        let phi = rotationDegrees * .pi / 180
        let cosPhi = cos(phi), sinPhi = sin(phi)
        let dx = (start.x - end.x) / 2, dy = (start.y - end.y) / 2
        let x1p = cosPhi * dx + sinPhi * dy
        let y1p = -sinPhi * dx + cosPhi * dy
        let lambda = (x1p * x1p) / (rx * rx) + (y1p * y1p) / (ry * ry)
        if lambda > 1 {
            let scale = sqrt(lambda)
            rx *= scale
            ry *= scale
        }
        let rx2 = rx * rx, ry2 = ry * ry
        let num = max(0, rx2 * ry2 - rx2 * y1p * y1p - ry2 * x1p * x1p)
        let den = rx2 * y1p * y1p + ry2 * x1p * x1p
        var coefficient = den > 0 ? sqrt(num / den) : 0
        if largeArc == sweep { coefficient = -coefficient }
        let cxp = coefficient * (rx * y1p / ry)
        let cyp = coefficient * (-ry * x1p / rx)
        let cx = cosPhi * cxp - sinPhi * cyp + (start.x + end.x) / 2
        let cy = sinPhi * cxp + cosPhi * cyp + (start.y + end.y) / 2
        func angle(_ ux: CGFloat, _ uy: CGFloat, _ vx: CGFloat, _ vy: CGFloat) -> CGFloat {
            let dot = ux * vx + uy * vy
            let len = sqrt(ux * ux + uy * uy) * sqrt(vx * vx + vy * vy)
            var a = acos(min(1, max(-1, dot / max(len, 1e-12))))
            if ux * vy - uy * vx < 0 { a = -a }
            return a
        }
        let theta1 = angle(1, 0, (x1p - cxp) / rx, (y1p - cyp) / ry)
        var delta = angle((x1p - cxp) / rx, (y1p - cyp) / ry, (-x1p - cxp) / rx, (-y1p - cyp) / ry)
        if !sweep && delta > 0 { delta -= 2 * .pi }
        if sweep && delta < 0 { delta += 2 * .pi }
        let steps = max(4, Int(abs(delta) / (.pi / 16)))
        for i in 1...steps {
            let t = theta1 + delta * CGFloat(i) / CGFloat(steps)
            let px = rx * cos(t), py = ry * sin(t)
            let point = CGPoint(x: cosPhi * px - sinPhi * py + cx, y: sinPhi * px + cosPhi * py + cy)
            if i == steps { path.line(to: end) } else { path.line(to: point) }
        }
    }
}

extension NSBezierPath {
    /// Converts to a CGPath (NSBezierPath.cgPath is macOS 14+).
    var cgPath: CGPath {
        let result = CGMutablePath()
        var points = [CGPoint](repeating: .zero, count: 3)
        for i in 0..<elementCount {
            let type = element(at: i, associatedPoints: &points)
            switch type {
            case .moveTo: result.move(to: points[0])
            case .lineTo: result.addLine(to: points[0])
            case .curveTo: result.addCurve(to: points[2], control1: points[0], control2: points[1])
            case .closePath: result.closeSubpath()
            case .quadraticCurveTo: result.addQuadCurve(to: points[1], control: points[0])
            @unknown default: break
            }
        }
        return result
    }
}
