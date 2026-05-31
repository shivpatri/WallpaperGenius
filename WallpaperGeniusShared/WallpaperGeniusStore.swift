import Foundation

final class WallpaperGeniusStore {
    static let shared = WallpaperGeniusStore()

    private let fileManager: FileManager
    private let jsonEncoder: JSONEncoder
    private let jsonDecoder: JSONDecoder

    init(fileManager: FileManager = .default) {
        self.fileManager = fileManager
        self.jsonEncoder = JSONEncoder()
        self.jsonDecoder = JSONDecoder()
        self.jsonEncoder.outputFormatting = [.prettyPrinted, .sortedKeys]
    }

    var containerURL: URL {
        writableContainerURL()
    }

    var sharedImageURL: URL {
        containerURL.appendingPathComponent("DailyWallpaper.jpg", isDirectory: false)
    }

    func loadSettings() -> WallpaperGeniusSettings {
        guard let data = try? Data(contentsOf: settingsURL),
              let settings = try? jsonDecoder.decode(WallpaperGeniusSettings.self, from: data) else {
            return .default
        }

        return settings
    }

    func saveSettings(_ settings: WallpaperGeniusSettings) throws {
        let data = try jsonEncoder.encode(settings)
        try write(data, to: settingsURL)
    }

    func loadCard() -> WallpaperLearningCard {
        guard let data = try? Data(contentsOf: cardURL),
              let card = try? jsonDecoder.decode(WallpaperLearningCard.self, from: data) else {
            return .placeholder
        }

        return card
    }

    func saveCard(_ card: WallpaperLearningCard) throws {
        let data = try jsonEncoder.encode(card)
        try write(data, to: cardURL)
    }

    func loadCachedCard(forImageCacheKey cacheKey: String) -> WallpaperLearningCard? {
        let url = cachedCardURL(forImageCacheKey: cacheKey)
        guard let data = try? Data(contentsOf: url),
              let card = try? jsonDecoder.decode(WallpaperLearningCard.self, from: data) else {
            return nil
        }

        return card
    }

    func saveCachedCard(_ card: WallpaperLearningCard, forImageCacheKey cacheKey: String) throws {
        createDirectoryIfNeeded(cardCacheURL)
        let data = try jsonEncoder.encode(card)
        try data.write(to: cachedCardURL(forImageCacheKey: cacheKey), options: .atomic)
        pruneCachedCards(limit: 200)
    }

    func localDateKey(for date: Date = Date()) -> String {
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.dateFormat = "yyyy-MM-dd"
        return formatter.string(from: date)
    }

    private var settingsURL: URL {
        containerURL.appendingPathComponent("Settings.json", isDirectory: false)
    }

    private var cardURL: URL {
        containerURL.appendingPathComponent("DailyLearningCard.json", isDirectory: false)
    }

    private var cardCacheURL: URL {
        containerURL.appendingPathComponent("CardCache", isDirectory: true)
    }

    private func cachedCardURL(forImageCacheKey cacheKey: String) -> URL {
        cardCacheURL.appendingPathComponent(stableCacheFilename(for: cacheKey), isDirectory: false)
    }

    private func stableCacheFilename(for cacheKey: String) -> String {
        var hash: UInt64 = 14_695_981_039_346_656_037
        for byte in cacheKey.utf8 {
            hash ^= UInt64(byte)
            hash = hash &* 1_099_511_628_211
        }

        return String(format: "%016llx.json", hash)
    }

    private func pruneCachedCards(limit: Int) {
        guard let urls = try? fileManager.contentsOfDirectory(
            at: cardCacheURL,
            includingPropertiesForKeys: [.contentModificationDateKey],
            options: [.skipsHiddenFiles]
        ), urls.count > limit else {
            return
        }

        let sortedURLs = urls.sorted { firstURL, secondURL in
            let firstDate = (try? firstURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            let secondDate = (try? secondURL.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
            return firstDate < secondDate
        }

        for url in sortedURLs.prefix(max(0, sortedURLs.count - limit)) {
            try? fileManager.removeItem(at: url)
        }
    }

    private func writableContainerURL() -> URL {
        if let appGroupURL = fileManager.containerURL(
            forSecurityApplicationGroupIdentifier: WallpaperGeniusConstants.appGroupIdentifier
        ), canWrite(to: appGroupURL) {
            return appGroupURL
        }

        let supportURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let fallbackURL = supportURL.appendingPathComponent("WallpaperGenius", isDirectory: true)
        createDirectoryIfNeeded(fallbackURL)
        return fallbackURL
    }

    private func canWrite(to directoryURL: URL) -> Bool {
        createDirectoryIfNeeded(directoryURL)
        let probeURL = directoryURL.appendingPathComponent(".write-test", isDirectory: false)

        do {
            try Data().write(to: probeURL, options: .atomic)
            try? fileManager.removeItem(at: probeURL)
            return true
        } catch {
            return false
        }
    }

    private func write(_ data: Data, to url: URL) throws {
        do {
            createDirectoryIfNeeded(url.deletingLastPathComponent())
            try data.write(to: url, options: .atomic)
        } catch {
            let fallbackURL = fallbackContainerURL().appendingPathComponent(url.lastPathComponent, isDirectory: false)
            createDirectoryIfNeeded(fallbackURL.deletingLastPathComponent())
            try data.write(to: fallbackURL, options: .atomic)
        }
    }

    private func fallbackContainerURL() -> URL {
        let supportURL = fileManager.urls(for: .applicationSupportDirectory, in: .userDomainMask).first
            ?? URL(fileURLWithPath: NSTemporaryDirectory(), isDirectory: true)
        let fallbackURL = supportURL.appendingPathComponent("WallpaperGenius", isDirectory: true)
        createDirectoryIfNeeded(fallbackURL)
        return fallbackURL
    }

    private func createDirectoryIfNeeded(_ url: URL) {
        try? fileManager.createDirectory(at: url, withIntermediateDirectories: true)
    }
}
