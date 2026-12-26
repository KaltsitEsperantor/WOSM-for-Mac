import Foundation
import WOSMNative

/// Static application metadata shared by the GUI and CLI entry points.
public enum AppInfo {
    /// Marketing version mirrored from the original WPF project.
    public static let version = WOSMNativeVersionString()

    /// Product name shown in the UI.
    public static let name = "WOSM"

    /// Resource bundle shipped inside the executable's resource directory.
    public static var resources: Bundle { .module }

    /// URL of a resource subdirectory (e.g. "Assets", "Localization", "Themes").
    public static func resourceDirectory(_ name: String) -> URL? {
        if let url = resources.url(forResource: name, withExtension: nil, subdirectory: "Resources") {
            return url
        }
        return resources.url(forResource: name, withExtension: nil)
    }
}
