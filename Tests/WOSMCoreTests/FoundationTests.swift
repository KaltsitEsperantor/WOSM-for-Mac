import XCTest
@testable import WOSMCore

final class LocalizationTests: XCTestCase {
    override func tearDown() {
        LocalizationService.shared.applyLanguage("en")
        super.tearDown()
    }

    func testNormalizeLanguageId() {
        XCTAssertEqual(LocalizationService.normalizeLanguageId(nil), "system")
        XCTAssertEqual(LocalizationService.normalizeLanguageId("  "), "system")
        XCTAssertEqual(LocalizationService.normalizeLanguageId("SYSTEM"), "system")
        XCTAssertEqual(LocalizationService.normalizeLanguageId("zh-CN"), "zh-Hans")
        XCTAssertEqual(LocalizationService.normalizeLanguageId("zh-TW"), "zh-Hant")
        XCTAssertEqual(LocalizationService.normalizeLanguageId("de-DE"), "de")
        XCTAssertEqual(LocalizationService.normalizeLanguageId("xx"), "system")
    }

    func testResolveSystemLanguageId() {
        XCTAssertEqual(LocalizationService.resolveSystemLanguageId("zh-Hant-TW"), "zh-Hant")
        XCTAssertEqual(LocalizationService.resolveSystemLanguageId("zh-HK"), "zh-Hant")
        XCTAssertEqual(LocalizationService.resolveSystemLanguageId("zh-Hans-CN"), "zh-Hans")
        XCTAssertEqual(LocalizationService.resolveSystemLanguageId("zh-CN"), "zh-Hans")
        XCTAssertEqual(LocalizationService.resolveSystemLanguageId("ja-JP"), "ja")
        XCTAssertEqual(LocalizationService.resolveSystemLanguageId("de-DE"), "de")
        XCTAssertEqual(LocalizationService.resolveSystemLanguageId("ru-RU"), "ru")
        XCTAssertEqual(LocalizationService.resolveSystemLanguageId("fr-FR"), "en")
    }

    func testLanguageSwitchingLoadsStringsAndFallsBackToKey() {
        LocalizationService.shared.applyLanguage("en")
        XCTAssertEqual(L10n.t("Common.Save"), "Save")
        XCTAssertEqual(L10n.t("No.Such.Key"), "No.Such.Key")
        LocalizationService.shared.applyLanguage("zh-Hans")
        XCTAssertEqual(LocalizationService.shared.resolvedLanguageId, "zh-Hans")
        XCTAssertEqual(L10n.t("Common.Save"), "保存")
        // Keys missing in a partial translation fall back to English.
        LocalizationService.shared.applyLanguage("ce")
        XCTAssertFalse(L10n.t("Common.Save").isEmpty)
        LocalizationService.shared.applyLanguage("en")
    }

    func testPresetNamesAreLocalized() {
        LocalizationService.shared.applyLanguage("zh-Hans")
        XCTAssertEqual(PresetNameLocalizer.name("Address"), "地址")
        XCTAssertEqual(PresetNameLocalizer.name("Accountant", context: "office"), "会计")
        XCTAssertEqual(PresetNameLocalizer.name("Nonexistent Preset"), "Nonexistent Preset")
        LocalizationService.shared.applyLanguage("en")
        XCTAssertEqual(PresetNameLocalizer.name("Address"), "Address")
    }
}

final class LoggerTests: XCTestCase {
    func testRedactSensitiveData() {
        let input = "https://example.test/tile?access_token=super-secret&x=1 {\"AccessToken\":\"super-secret\"} Authorization: Bearer super-secret"
        let redacted = Logger.redactSensitiveData(input)
        XCTAssertTrue(redacted.contains("access_token=***"))
        XCTAssertTrue(redacted.contains("\"AccessToken\":\"***\""))
        XCTAssertTrue(redacted.contains("Authorization: Bearer ***"))
        XCTAssertFalse(redacted.contains("super-secret"))
        XCTAssertEqual(
            Logger.redactSensitiveData("https://example.test/?api_key=abc$1xyz"),
            "https://example.test/?api_key=***")
    }

    func testLoggerWritesToOverriddenLogDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("wosm-log-\(UUID().uuidString)")
        AppPaths.rootOverride = root
        defer {
            AppPaths.rootOverride = nil
            try? FileManager.default.removeItem(at: root)
        }
        Logger.startup("hello startup")
        Logger.info("hello info")
        let startup = try String(contentsOf: AppPaths.startupLogFile, encoding: .utf8)
        let requests = try String(contentsOf: AppPaths.tileRequestsLogFile, encoding: .utf8)
        XCTAssertTrue(startup.contains("hello startup"))
        XCTAssertTrue(requests.contains("INFO: hello info"))
    }
}

final class AtomicFileTests: XCTestCase {
    func testFailedWriteLeavesOriginalIntactAndRemovesTempFile() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wosm-atomic-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("data.json")
        try AtomicFile.writeAllText("original", to: target)

        struct Boom: Error {}
        XCTAssertThrowsError(try AtomicFile.write(to: target) { temp in
            try Data("partial".utf8).write(to: temp)
            throw Boom()
        })

        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "original")
        let remaining = try FileManager.default.contentsOfDirectory(atPath: directory.path)
        XCTAssertEqual(remaining, ["data.json"])
        XCTAssertFalse(try Data(contentsOf: target).starts(with: [0xEF, 0xBB, 0xBF]))
    }

    func testWriteReplacesContentAtomically() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent("wosm-atomic-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: directory) }
        let target = directory.appendingPathComponent("nested/settings.json")
        try AtomicFile.writeAllText("first", to: target)
        try AtomicFile.writeAllText("second", to: target)
        XCTAssertEqual(try String(contentsOf: target, encoding: .utf8), "second")
    }

    func testPathsResolvePreferCurrentAndFallBackToLegacy() {
        let current = URL(fileURLWithPath: "/tmp/wosm-test-current-\(UUID().uuidString).json")
        let legacy = URL(fileURLWithPath: "/tmp/wosm-test-legacy-\(UUID().uuidString).json")
        XCTAssertEqual(AppPaths.resolveReadPath(current: current, legacy: legacy), current)
        try? Data("{}".utf8).write(to: legacy)
        defer { try? FileManager.default.removeItem(at: legacy) }
        XCTAssertEqual(AppPaths.resolveReadPath(current: current, legacy: legacy), legacy)
        try? Data("{}".utf8).write(to: current)
        defer { try? FileManager.default.removeItem(at: current) }
        XCTAssertEqual(AppPaths.resolveReadPath(current: current, legacy: legacy), current)
    }
}
