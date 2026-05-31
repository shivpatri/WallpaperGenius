import Foundation

enum WallpaperGeniusConstants {
    static let appGroupIdentifier = "group.com.shivpatri.wallpapergenius"
    static let defaultGeminiModel = "gemini-2.5-flash"
    static let compatibleGeminiModels = [
        "gemini-2.5-flash",
        "gemini-2.5-pro",
        "gemini-2.5-flash-lite",
        "gemini-2.0-flash",
        "gemini-2.0-flash-lite",
        "gemini-3-pro-preview"
    ]

    static var defaultImageDirectory: String {
        NSString(string: "~/Pictures/WallpaperGenius").expandingTildeInPath
    }
}
