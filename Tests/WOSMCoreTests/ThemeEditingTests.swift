import XCTest
@testable import WOSMCore

final class ThemeEditingTests: XCTestCase {
    private var temporaryRoot: URL!

    override func setUp() {
        super.setUp()
        temporaryRoot = URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
            .appendingPathComponent("wosm-theme-tests-\(UUID().uuidString)", isDirectory: true)
        try? FileManager.default.createDirectory(at: temporaryRoot, withIntermediateDirectories: true)
        AppPaths.rootOverride = temporaryRoot
        ThemeService.shared.reloadCatalog()
    }

    override func tearDown() {
        AppPaths.rootOverride = nil
        ThemeService.shared.reloadCatalog()
        if let temporaryRoot = temporaryRoot {
            try? FileManager.default.removeItem(at: temporaryRoot)
        }
        super.tearDown()
    }

    func testDefaultPalettesPassValidation() {
        XCTAssertNoThrow(try ThemeService.validatePaletteColors(ThemeService.defaultColors(forBase: "light")))
        XCTAssertNoThrow(try ThemeService.validatePaletteColors(ThemeService.defaultColors(forBase: "dark")))
        XCTAssertTrue(ThemeService.isValidHexColor("#A0b1C2"))
        XCTAssertFalse(ThemeService.isValidHexColor("A0B1C2"))
        XCTAssertFalse(ThemeService.isValidHexColor("#A0B1C"))
        XCTAssertFalse(ThemeService.isValidHexColor("#A0B1CG"))
        XCTAssertEqual(ThemeService.contrastRatio("#000000", "#FFFFFF") ?? 0, 21.0, accuracy: 0.01)
    }

    func testLowContrastMissingAndInvalidColorsAreRejected() {
        var lowContrast = ThemeService.defaultColors(forBase: "light")
        lowContrast["text"] = lowContrast["window"]
        XCTAssertThrowsError(try ThemeService.validatePaletteColors(lowContrast))

        var missing = ThemeService.defaultColors(forBase: "light")
        missing.removeValue(forKey: "error")
        XCTAssertThrowsError(try ThemeService.validatePaletteColors(missing))

        var invalid = ThemeService.defaultColors(forBase: "light")
        invalid["accent"] = "blue"
        XCTAssertThrowsError(try ThemeService.validatePaletteColors(invalid))
    }

    func testSaveEditAndDeleteUserTheme() throws {
        let source = try XCTUnwrap(ThemeService.shared.theme(withId: "light"))
        var colors = ThemeService.defaultColors(forBase: "dark")
        colors["accent"] = "#FF8800"
        let saved = try ThemeService.shared.saveUserTheme(
            existing: nil, source: source, name: "Midnight", author: "Tester", version: "1.0",
            baseTheme: "dark", fontFamily: "Menlo", colors: colors)
        XCTAssertTrue(saved.id.hasPrefix("custom-"))
        XCTAssertFalse(saved.isBuiltIn)
        XCTAssertEqual(saved.name, "Midnight")
        XCTAssertEqual(saved.author, "Tester")
        XCTAssertEqual(saved.fontFamily, "Menlo")
        XCTAssertEqual(saved.palette.accent, RGBAColor(hex: "#FF8800"))
        XCTAssertEqual(Set(saved.colors.keys), Set(ThemeService.colorTokenKeys))
        XCTAssertNotNil(ThemeService.shared.theme(withId: saved.id))
        XCTAssertTrue(FileManager.default.fileExists(atPath: AppPaths.themesDirectory.appendingPathComponent(saved.id).appendingPathComponent("theme.json").path))

        let edited = try ThemeService.shared.saveUserTheme(
            existing: saved, source: saved, name: "Midnight 2", author: "Tester", version: "1.0",
            baseTheme: "dark", fontFamily: "Menlo", colors: colors)
        XCTAssertEqual(edited.id, saved.id)
        XCTAssertEqual(edited.name, "Midnight 2")

        try ThemeService.shared.deleteTheme(edited)
        XCTAssertNil(ThemeService.shared.theme(withId: edited.id))
    }

    func testBuiltInThemeCannotBeDeletedOrEditedInPlace() throws {
        let light = try XCTUnwrap(ThemeService.shared.theme(withId: "light"))
        XCTAssertThrowsError(try ThemeService.shared.deleteTheme(light))
        let colors = ThemeService.defaultColors(forBase: "light")
        XCTAssertThrowsError(try ThemeService.shared.saveUserTheme(
            existing: light, source: light, name: "X", author: "Y", version: "1.0",
            baseTheme: "light", fontFamily: "Segoe UI", colors: colors))
    }

    func testValidationRequiresNameAndAuthor() {
        let colors = ThemeService.defaultColors(forBase: "light")
        XCTAssertThrowsError(try ThemeService.shared.saveUserTheme(
            existing: nil, source: nil, name: "   ", author: "A", version: "1.0",
            baseTheme: "light", fontFamily: "Segoe UI", colors: colors))
        XCTAssertThrowsError(try ThemeService.shared.saveUserTheme(
            existing: nil, source: nil, name: "Theme", author: "", version: "1.0",
            baseTheme: "light", fontFamily: "Segoe UI", colors: colors))
    }
}
