import Foundation
import WOSMCore

/// Minimal command-line interface for headless import/convert workflows, matching the
/// original WOSM `help`, `import` and `convert` commands. Unknown first arguments fall
/// through to the GUI (Finder may pass `-psn_...`).
enum CLIHandler {
    static func runIfRequested(arguments: [String]) -> Int32? {
        let args = arguments.dropFirst().filter { !$0.hasPrefix("-psn_") }
        guard let first = args.first?.lowercased() else { return nil }
        switch first {
        case "help", "--help", "-h":
            printHelp()
            return 0
        case "version", "--version", "-v":
            print("\(AppInfo.name) \(AppInfo.version) (macOS)")
            return 0
        case "import", "convert":
            return runImportOrConvert(command: first, arguments: Array(args.dropFirst()))
        default:
            return nil
        }
    }

    private static func printHelp() {
        print("""
        \(AppInfo.name) \(AppInfo.version) — OpenStreetMap editor for macOS

        Usage:
          WOSM [--help | --version]
          WOSM import --input <file> [--output <file>]
          WOSM convert --input <file> --output <file> [--projection <id>] [--wkt <wkt>]

        Commands:
          import    Read a map file and report its contents (validates the file).
          convert   Read a map file and save it in the format implied by --output's extension
                    (.geojson, .osm, .gpx, .kml, .gml).

        Supported import formats: .geojson/.json, .osm, .gpx, .kml, .kmz, .gml
        Options:
          --projection <id>   Source projection for projected input (e.g. epsg:3857, epsg:25833)
          --wkt <wkt>         Custom source projection WKT (together with --projection custom:wkt)
        """)
    }

    private static func runImportOrConvert(command: String, arguments: [String]) -> Int32 {
        var input: String?
        var output: String?
        var projection = ProjectionService.wgs84Id
        var wkt = ""
        var index = 0
        while index < arguments.count {
            let arg = arguments[index]
            func next() -> String? {
                index += 1
                return index < arguments.count ? arguments[index] : nil
            }
            switch arg {
            case "--input", "-i": input = next()
            case "--output", "-o": output = next()
            case "--projection", "-p": projection = next() ?? projection
            case "--wkt": wkt = next() ?? wkt
            default:
                FileHandle.standardError.write(Data("Unknown option: \(arg)\n".utf8))
                return 2
            }
            index += 1
        }
        guard let inputPath = input else {
            FileHandle.standardError.write(Data("Missing --input\n".utf8))
            return 2
        }
        if command == "convert" && output == nil {
            FileHandle.standardError.write(Data("Missing --output\n".utf8))
            return 2
        }
        var options = SpatialImportOptions()
        options.sourceProjectionId = projection
        options.customProjectionWkt = wkt
        do {
            let document = try SpatialDataService.importDocumentSync(path: inputPath, options: options) { progress in
                FileHandle.standardError.write(Data("\r\(progress.stage): \(progress.featuresRead) features".utf8))
            }
            FileHandle.standardError.write(Data("\r".utf8))
            print("Imported \(document.features.count) features from \(inputPath)")
            if command == "convert", let outputPath = output {
                try SpatialDataService.saveSync(document: document, to: outputPath)
                print("Saved \(outputPath)")
            }
            return 0
        } catch {
            FileHandle.standardError.write(Data("Error: \(error.localizedDescription)\n".utf8))
            return 1
        }
    }
}
