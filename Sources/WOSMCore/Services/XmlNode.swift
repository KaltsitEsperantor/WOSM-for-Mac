import Foundation

/// Minimal DOM tree built with Foundation's XMLParser, used by the OSM XML, GPX, KML and GML codecs.
public final class XmlNode {
    public let name: String
    public var attributes: [String: String]
    public var children: [XmlNode] = []
    public var text: String = ""

    public init(name: String, attributes: [String: String] = [:]) {
        self.name = name
        self.attributes = attributes
    }

    /// Element name without namespace prefix.
    public var localName: String {
        if let colon = name.firstIndex(of: ":") {
            return String(name[name.index(after: colon)...])
        }
        return name
    }

    public func attribute(_ key: String) -> String? {
        if let value = attributes[key] { return value }
        // Namespaced attribute (e.g. xlink:href) or case-insensitive fallback.
        for (k, v) in attributes where k.caseInsensitiveCompare(key) == .orderedSame || k.hasSuffix(":\(key)") {
            return v
        }
        return nil
    }

    public func children(_ local: String) -> [XmlNode] {
        children.filter { $0.localName == local }
    }

    public func first(_ local: String) -> XmlNode? {
        children.first { $0.localName == local }
    }

    /// Depth-first search for all descendants (excluding self) with the given local name.
    public func descendants(_ local: String, into result: inout [XmlNode]) {
        for child in children {
            if child.localName == local { result.append(child) }
            child.descendants(local, into: &result)
        }
    }

    public func descendants(_ local: String) -> [XmlNode] {
        var result: [XmlNode] = []
        descendants(local, into: &result)
        return result
    }

    public var trimmedText: String {
        text.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}

public enum XmlParseError: LocalizedError {
    case malformed(String)

    public var errorDescription: String? {
        switch self {
        case .malformed(let message): return "The XML file could not be parsed: \(message)"
        }
    }
}

public enum XmlReader {
    public static func parse(_ data: Data) throws -> XmlNode {
        let delegate = Builder()
        let parser = XMLParser(data: data)
        parser.delegate = delegate
        parser.shouldResolveExternalEntities = false
        guard parser.parse(), let root = delegate.root else {
            let message = parser.parserError?.localizedDescription ?? "unknown error"
            throw XmlParseError.malformed(message)
        }
        return root
    }

    private final class Builder: NSObject, XMLParserDelegate {
        var root: XmlNode?
        private var stack: [XmlNode] = []

        func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
            let node = XmlNode(name: elementName, attributes: attributeDict)
            if let parent = stack.last {
                parent.children.append(node)
            } else if root == nil {
                root = node
            }
            stack.append(node)
        }

        func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
            _ = stack.popLast()
        }

        func parser(_ parser: XMLParser, foundCharacters string: String) {
            stack.last?.text += string
        }
    }
}

/// XML escaping for writers.
public enum XmlEscape {
    public static func attribute(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
            .replacingOccurrences(of: "\"", with: "&quot;")
            .replacingOccurrences(of: "\n", with: "&#10;")
            .replacingOccurrences(of: "\r", with: "&#13;")
            .replacingOccurrences(of: "\t", with: "&#9;")
    }

    public static func text(_ value: String) -> String {
        value.replacingOccurrences(of: "&", with: "&amp;")
            .replacingOccurrences(of: "<", with: "&lt;")
            .replacingOccurrences(of: ">", with: "&gt;")
    }
}

/// Coordinate formatting shared by writers: trims trailing zeros, never uses exponent notation.
public enum GeoFormat {
    public static func number(_ value: Double, decimals: Int = 7) -> String {
        var text = String(format: "%.\(decimals)f", value)
        if text.contains(".") {
            while text.hasSuffix("0") { text.removeLast() }
            if text.hasSuffix(".") { text.removeLast() }
        }
        if text == "-0" { text = "0" }
        return text
    }
}
