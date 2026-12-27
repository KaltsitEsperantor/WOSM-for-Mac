import Foundation

/// Byte-level tile image header validation (no decode). Rejects oversized images and
/// mismatched media types before any pixels are decoded.
public enum TileImageValidator {
    public static let maxResponseBytes = 8 * 1024 * 1024
    public static let maxDimension = 2048
    public static let maxPixelCount = 2048 * 2048

    /// Returns the lowercase file extension including the dot (".png", ".jpg", ".gif", ".bmp")
    /// or nil when the data is not a valid tile image for the given media type.
    public static func validate(_ data: Data, mediaType: String?) -> String? {
        guard let ext = validateCachedFile(data) else { return nil }
        let normalizedType = (mediaType ?? "").split(separator: ";").first.map { $0.trimmingCharacters(in: .whitespaces).lowercased() } ?? ""
        let allowed: [String: Set<String>] = [
            ".png": ["image/png", "image/x-png"],
            ".jpg": ["image/jpeg", "image/jpg"],
            ".gif": ["image/gif"],
            ".bmp": ["image/bmp", "image/x-ms-bmp"],
        ]
        guard let types = allowed[ext], types.contains(normalizedType) else { return nil }
        return ext
    }

    public static func validateCachedFile(_ data: Data) -> String? {
        guard !data.isEmpty, data.count <= maxResponseBytes else { return nil }
        if let size = pngSize(data) { return check(size) ? ".png" : nil }
        if let size = gifSize(data) { return check(size) ? ".gif" : nil }
        if let size = bmpSize(data) { return check(size) ? ".bmp" : nil }
        if let size = jpegSize(data) { return check(size) ? ".jpg" : nil }
        return nil
    }

    private static func check(_ size: (width: Int, height: Int)) -> Bool {
        size.width > 0 && size.height > 0 && size.width <= maxDimension && size.height <= maxDimension
            && size.width * size.height <= maxPixelCount
    }

    private static func pngSize(_ data: Data) -> (Int, Int)? {
        guard data.count >= 24 else { return nil }
        let b = [UInt8](data.prefix(24))
        let signature: [UInt8] = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A]
        guard Array(b[0..<8]) == signature else { return nil }
        guard b[12] == 0x49, b[13] == 0x48, b[14] == 0x44, b[15] == 0x52 else { return nil }
        let width = Int(be32(b, 16))
        let height = Int(be32(b, 20))
        return (width, height)
    }

    private static func gifSize(_ data: Data) -> (Int, Int)? {
        guard data.count >= 10 else { return nil }
        let b = [UInt8](data.prefix(10))
        let header = String(bytes: b[0..<6], encoding: .ascii)
        guard header == "GIF87a" || header == "GIF89a" else { return nil }
        let width = Int(UInt16(b[6]) | (UInt16(b[7]) << 8))
        let height = Int(UInt16(b[8]) | (UInt16(b[9]) << 8))
        return (width, height)
    }

    private static func bmpSize(_ data: Data) -> (Int, Int)? {
        guard data.count >= 26 else { return nil }
        let b = [UInt8](data.prefix(26))
        guard b[0] == 0x42, b[1] == 0x4D else { return nil }
        let rawWidth = Int32(bitPattern: le32(b, 18))
        let rawHeight = Int32(bitPattern: le32(b, 22))
        let width = Int(rawWidth)
        let height = rawHeight == Int32.min ? 0 : abs(Int(rawHeight))
        return (width, height)
    }

    private static func jpegSize(_ data: Data) -> (Int, Int)? {
        guard data.count >= 4 else { return nil }
        let bytes = [UInt8](data)
        guard bytes[0] == 0xFF, bytes[1] == 0xD8 else { return nil }
        var offset = 2
        while offset + 1 < bytes.count {
            if bytes[offset] != 0xFF {
                offset += 1
                continue
            }
            while offset < bytes.count && bytes[offset] == 0xFF { offset += 1 }
            guard offset < bytes.count else { return nil }
            let marker = bytes[offset]
            offset += 1
            if marker == 0xD8 || marker == 0xD9 || marker == 0x01 || (marker >= 0xD0 && marker <= 0xD7) { continue }
            if marker == 0xDA || marker == 0xD9 { return nil } // start of scan before any SOF
            guard offset + 1 < bytes.count else { return nil }
            let length = Int(UInt16(bytes[offset]) << 8 | UInt16(bytes[offset + 1]))
            if length < 2 || offset + length > bytes.count { return nil }
            let isSOF: [UInt8] = [0xC0, 0xC1, 0xC2, 0xC3, 0xC5, 0xC6, 0xC7, 0xC9, 0xCA, 0xCB, 0xCD, 0xCE, 0xCF]
            if isSOF.contains(marker) {
                guard length >= 7 else { return nil }
                let height = Int(UInt16(bytes[offset + 3]) << 8 | UInt16(bytes[offset + 4]))
                let width = Int(UInt16(bytes[offset + 5]) << 8 | UInt16(bytes[offset + 6]))
                return (width, height)
            }
            offset += length
        }
        return nil
    }

    private static func be32(_ b: [UInt8], _ offset: Int) -> UInt32 {
        (UInt32(b[offset]) << 24) | (UInt32(b[offset + 1]) << 16) | (UInt32(b[offset + 2]) << 8) | UInt32(b[offset + 3])
    }

    private static func le32(_ b: [UInt8], _ offset: Int) -> UInt32 {
        UInt32(b[offset]) | (UInt32(b[offset + 1]) << 8) | (UInt32(b[offset + 2]) << 16) | (UInt32(b[offset + 3]) << 24)
    }
}
