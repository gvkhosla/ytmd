import AppKit
import CoreText
import SwiftUI

/// Inter is the app's only typeface. It ships inside the bundle and is
/// registered for this process at launch; nothing is installed system-wide.
/// Unbundled debug runs (`swift run`) fall back to the repo copy, then SF.
enum InterFont {
    private static var registered = false

    static func register() {
        guard !registered else { return }
        registered = true
        for url in candidates() {
            CTFontManagerRegisterFontsForURL(url as CFURL, .process, nil)
        }
    }

    private static func candidates() -> [URL] {
        let names = ["InterVariable.ttf", "InterVariable-Italic.ttf"]
        var directories: [URL] = []
        if let resources = Bundle.main.resourceURL {
            directories.append(resources.appendingPathComponent("Fonts"))
        }
        // Debug builds run from .build/<config>/ytmd inside mac/app.
        let executable = URL(fileURLWithPath: CommandLine.arguments[0]).resolvingSymlinksInPath()
        var dir = executable.deletingLastPathComponent()
        for _ in 0..<5 {
            directories.append(dir.appendingPathComponent("Resources/Fonts"))
            dir = dir.deletingLastPathComponent()
        }
        for directory in directories {
            let urls = names.map { directory.appendingPathComponent($0) }
            if urls.allSatisfy({ FileManager.default.fileExists(atPath: $0.path) }) { return urls }
        }
        return []
    }

    /// The variable font's PostScript name. Weight comes from the `wght` axis.
    static let name = "InterVariable"
    static var isAvailable: Bool { NSFont(name: name, size: 12) != nil }
}

extension Font {
    /// Inter at a fixed size that still scales with the macOS text-size setting.
    static func inter(_ size: CGFloat, _ weight: Font.Weight = .regular, relativeTo style: Font.TextStyle = .body) -> Font {
        InterFont.isAvailable
            ? .custom(InterFont.name, size: size, relativeTo: style).weight(weight)
            : .system(size: size, weight: weight)
    }
}
