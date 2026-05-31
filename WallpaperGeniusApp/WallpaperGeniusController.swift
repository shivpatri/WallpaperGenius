import AppKit
import Combine
import Foundation
import ImageIO
import Security
import ServiceManagement
import UniformTypeIdentifiers
import WidgetKit

@MainActor
final class WallpaperGeniusController: ObservableObject {
    @Published var settings: WallpaperGeniusSettings
    @Published var geminiAPIKey: String = ""
    @Published var card: WallpaperLearningCard
    @Published var previewImage: NSImage?
    @Published var statusMessage: String = "Ready"
    @Published var isUpdating = false
    @Published var launchAtLoginEnabled = false

    private let store: WallpaperGeniusStore
    private var timer: Timer?
    private var hasStarted = false
    private var notificationObservers: [NSObjectProtocol] = []
    private static let automaticRetryInterval: TimeInterval = 3600
    private static let dailyUpdateHour = 6
    private static let fallbackDesktopPosterFillColor = NSColor(calibratedWhite: 0.82, alpha: 1)
    private static let titleCharacterLimit = 38
    private static let sourceLocationCharacterLimit = 84
    private static let mediumOriginalTextCharacterLimit = 360
    private static let largeOriginalTextCharacterLimit = 360
    private static let largeCommentaryCharacterLimit = 760

    init(store: WallpaperGeniusStore? = nil) {
        let resolvedStore = store ?? WallpaperGeniusStore.shared
        self.store = resolvedStore
        self.settings = resolvedStore.loadSettings()
        self.card = resolvedStore.loadCard()
        self.geminiAPIKey = Keychain.geminiAPIKey() ?? ""
        self.previewImage = NSImage(contentsOf: resolvedStore.sharedImageURL)
        self.settings.geminiModel = normalizedGeminiModelSelection(self.settings.geminiModel)
        self.refreshLaunchAtLoginStatus()
    }

    func start() {
        guard !hasStarted else {
            scheduleNextAutomaticUpdate()
            return
        }

        hasStarted = true
        installSystemObservers()

        Task { @MainActor in
            await runAutomaticUpdateCycle()
        }
    }

    private func runAutomaticUpdateCycle() async {
        await updateIfNeeded()
        scheduleNextAutomaticUpdate()
    }

    private func scheduleNextAutomaticUpdate() {
        timer?.invalidate()

        let fireDate = nextAutomaticUpdateDate()
        let timer = Timer(fire: fireDate, interval: 0, repeats: false) { [weak self] _ in
            Task { @MainActor in
                await self?.runAutomaticUpdateCycle()
            }
        }
        RunLoop.main.add(timer, forMode: .common)
        self.timer = timer
    }

    private func nextAutomaticUpdateDate(now: Date = Date()) -> Date {
        guard settings.lastUpdateDate == store.localDateKey(for: now) else {
            return now.addingTimeInterval(Self.automaticRetryInterval)
        }

        var components = Calendar.current.dateComponents([.year, .month, .day], from: now)
        components.hour = Self.dailyUpdateHour
        components.minute = 0
        components.second = 0

        let todayUpdate = Calendar.current.date(from: components) ?? now
        if todayUpdate > now {
            return todayUpdate
        }

        return Calendar.current.date(byAdding: .day, value: 1, to: todayUpdate) ?? now.addingTimeInterval(86_400)
    }

    private func installSystemObservers() {
        guard notificationObservers.isEmpty else {
            return
        }

        _ = ProcessInfo.processInfo.thermalState
        let notificationCenter = NotificationCenter.default
        let workspaceNotificationCenter = NSWorkspace.shared.notificationCenter

        let powerObserver = notificationCenter.addObserver(
            forName: .NSProcessInfoPowerStateDidChange,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.runAutomaticUpdateCycle()
            }
        }

        let thermalObserver = notificationCenter.addObserver(
            forName: ProcessInfo.thermalStateDidChangeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.runAutomaticUpdateCycle()
            }
        }

        let wakeObserver = workspaceNotificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in
                await self?.runAutomaticUpdateCycle()
            }
        }

        notificationObservers = [powerObserver, thermalObserver, wakeObserver]
    }

    func refreshLaunchAtLoginStatus() {
        let status = SMAppService.mainApp.status
        launchAtLoginEnabled = status == .enabled || status == .requiresApproval
    }

    func setLaunchAtLogin(_ isEnabled: Bool) {
        let service = SMAppService.mainApp

        do {
            if isEnabled {
                if service.status == .notRegistered || service.status == .notFound {
                    try service.register()
                }
            } else if service.status != .notRegistered {
                try service.unregister()
            }

            refreshLaunchAtLoginStatus()
            switch service.status {
            case .enabled:
                statusMessage = isEnabled ? "Daily automation enabled" : "Daily automation disabled"
            case .requiresApproval:
                statusMessage = "Enable Wallpaper Genius in System Settings > General > Login Items"
            default:
                statusMessage = isEnabled ? "Daily automation requested" : "Daily automation disabled"
            }
        } catch {
            refreshLaunchAtLoginStatus()
            statusMessage = "Could not update login item: \(error.localizedDescription)"
        }
    }

    func chooseImageDirectory() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = false
        panel.directoryURL = URL(fileURLWithPath: settings.imageDirectoryPath, isDirectory: true)

        if panel.runModal() == .OK, let url = panel.url {
            do {
                settings.imageDirectoryPath = url.path
                settings.imageDirectoryBookmark = try securityScopedBookmarkData(for: url)
                saveSettings()
                statusMessage = "Image folder permission saved"
            } catch {
                statusMessage = "Could not save image folder permission: \(error.localizedDescription)"
            }
        }
    }

    func saveSettings() {
        do {
            settings.geminiModel = normalizedGeminiModelSelection(settings.geminiModel)
            let expandedImageDirectoryPath = NSString(string: settings.imageDirectoryPath).expandingTildeInPath
            settings.imageDirectoryPath = expandedImageDirectoryPath

            if let bookmarkURL = resolvedImageDirectoryBookmarkURL(),
               bookmarkURL.path != expandedImageDirectoryPath {
                settings.imageDirectoryBookmark = nil
            }

            try store.saveSettings(settings)

            let trimmedGeminiKey = geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
            if !trimmedGeminiKey.isEmpty {
                try Keychain.saveGeminiAPIKey(trimmedGeminiKey)
            }

            statusMessage = "Settings saved"
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    func updateIfNeeded() async {
        let today = store.localDateKey()
        guard settings.lastUpdateDate != today else {
            statusMessage = "Today's wallpaper is already current"
            return
        }

        guard !shouldDeferAutomaticUpdate() else {
            statusMessage = automaticDeferralMessage
            return
        }

        await updateToday(forceAnalysis: false)
    }

    private func shouldDeferAutomaticUpdate() -> Bool {
        if settings.deferAutomaticUpdatesInLowPowerMode, ProcessInfo.processInfo.isLowPowerModeEnabled {
            return true
        }

        switch ProcessInfo.processInfo.thermalState {
        case .serious, .critical:
            return true
        default:
            return false
        }
    }

    private var automaticDeferralMessage: String {
        if settings.deferAutomaticUpdatesInLowPowerMode, ProcessInfo.processInfo.isLowPowerModeEnabled {
            return "Automatic update deferred while Low Power Mode is enabled"
        }

        return "Automatic update deferred until the Mac cools down"
    }

    func runManualUpdate() {
        guard !isUpdating else {
            statusMessage = "Update already in progress"
            return
        }

        statusMessage = "Update button clicked. Starting \(settings.provider.displayName)..."
        Task { @MainActor in
            await updateToday()
            scheduleNextAutomaticUpdate()
        }
    }

    func resetUpdateState() {
        isUpdating = false
        statusMessage = "Update state reset"
    }

    func testGeminiConnection() {
        statusMessage = "Testing Gemini API key..."
        Task { @MainActor in
            do {
                let response = try await requestGeminiText(prompt: "Reply with exactly: Gemini connection works")
                statusMessage = response.isEmpty ? "Gemini replied with an empty response." : response
            } catch {
                statusMessage = error.localizedDescription
            }
        }
    }

    func updateToday(forceAnalysis: Bool = true) async {
        guard !isUpdating else {
            statusMessage = "Update already in progress"
            return
        }

        isUpdating = true
        defer { isUpdating = false }

        statusMessage = "Starting \(settings.provider.displayName) update..."
        await Task.yield()

        saveSettings()
        statusMessage = "Scanning image folder..."
        await Task.yield()

        do {
            let directoryAccess = try imageDirectoryAccess()
            defer { directoryAccess.stopAccessing() }

            let imageURL = try selectedImageURL(in: directoryAccess.url)
            let imageCacheKey = try cacheKey(for: imageURL)

            statusMessage = "Preparing today's image..."
            await Task.yield()

            let widgetImageData = try resizedJPEGData(from: imageURL, maxPixelSize: 900, compression: 0.86)
            try widgetImageData.write(to: store.sharedImageURL, options: .atomic)

            if settings.updateDesktop {
                statusMessage = "Setting desktop picture..."
                await Task.yield()
                try setDesktopImage(imageURL)
            }

            let generatedCard: WallpaperLearningCard
            let shouldReuseCurrentCard = !forceAnalysis
                && settings.lastImagePath == imageURL.path
                && card.title != WallpaperLearningCard.placeholder.title
            if shouldReuseCurrentCard {
                generatedCard = card
            } else if !forceAnalysis, let cachedCard = store.loadCachedCard(forImageCacheKey: imageCacheKey) {
                statusMessage = "Using cached insight for today's image..."
                await Task.yield()
                generatedCard = cachedCard
            } else {
                let selectedModel = normalizedGeminiModel(settings.geminiModel)
                statusMessage = "Sending image to \(settings.provider.displayName) (\(selectedModel))..."
                await Task.yield()

                let analysisImageData = try resizedJPEGData(from: imageURL, maxPixelSize: 1600, compression: 0.84)
                generatedCard = try await requestInsight(for: imageURL, jpegData: analysisImageData)
            }

            statusMessage = "Saving widget card..."
            await Task.yield()

            var updatedCard = generatedCard
            updatedCard.sourceImagePath = imageURL.path
            updatedCard.sharedImageFilename = store.sharedImageURL.lastPathComponent
            updatedCard.generatedAt = Date()

            try store.saveCard(updatedCard)
            try store.saveCachedCard(updatedCard, forImageCacheKey: imageCacheKey)
            settings.lastUpdateDate = store.localDateKey()
            settings.lastImagePath = imageURL.path
            try store.saveSettings(settings)

            card = updatedCard
            previewImage = NSImage(contentsOf: store.sharedImageURL)
            statusMessage = "Updated \(updatedCard.title)"
            WidgetCenter.shared.reloadAllTimelines()
        } catch {
            statusMessage = error.localizedDescription
        }
    }

    private func imageDirectoryAccess() throws -> ImageDirectoryAccess {
        if let bookmarkData = settings.imageDirectoryBookmark {
            var isStale = false
            let url = try URL(
                resolvingBookmarkData: bookmarkData,
                options: .withSecurityScope,
                relativeTo: nil,
                bookmarkDataIsStale: &isStale
            )

            if isStale {
                settings.imageDirectoryPath = url.path
                settings.imageDirectoryBookmark = try? url.bookmarkData(
                    options: .withSecurityScope,
                    includingResourceValuesForKeys: nil,
                    relativeTo: nil
                )
                try? store.saveSettings(settings)
            }

            let didStartAccessing = url.startAccessingSecurityScopedResource()
            guard didStartAccessing else {
                throw WallpaperGeniusError.imageDirectoryPermissionRequired(url.path)
            }

            return ImageDirectoryAccess(url: url, isSecurityScoped: true)
        }

        let url = URL(
            fileURLWithPath: NSString(string: settings.imageDirectoryPath).expandingTildeInPath,
            isDirectory: true
        )
        throw WallpaperGeniusError.imageDirectoryPermissionRequired(url.path)
    }

    private func securityScopedBookmarkData(for url: URL) throws -> Data {
        try url.bookmarkData(
            options: [.withSecurityScope, .securityScopeAllowOnlyReadAccess],
            includingResourceValuesForKeys: nil,
            relativeTo: nil
        )
    }

    private func resolvedImageDirectoryBookmarkURL() -> URL? {
        guard let bookmarkData = settings.imageDirectoryBookmark else {
            return nil
        }

        var isStale = false
        return try? URL(
            resolvingBookmarkData: bookmarkData,
            options: .withSecurityScope,
            relativeTo: nil,
            bookmarkDataIsStale: &isStale
        )
    }

    private func selectedImageURL(in directoryURL: URL) throws -> URL {
        let supportedExtensions: Set<String> = ["jpg", "jpeg", "png", "webp", "gif", "tif", "tiff", "heic", "heif", "bmp"]

        guard let enumerator = FileManager.default.enumerator(
            at: directoryURL,
            includingPropertiesForKeys: [.isRegularFileKey],
            options: [.skipsHiddenFiles]
        ) else {
            throw WallpaperGeniusError.noImages(directoryURL.path)
        }

        var selectedURL: URL?
        var fallbackURL: URL?
        var candidateCount = 0
        var supportedImageCount = 0

        for case let url as URL in enumerator {
            let values = try? url.resourceValues(forKeys: [.isRegularFileKey])
            guard values?.isRegularFile == true,
                  supportedExtensions.contains(url.pathExtension.lowercased()) else {
                continue
            }

            supportedImageCount += 1
            guard url.path != settings.lastImagePath else {
                fallbackURL = url
                continue
            }

            candidateCount += 1
            if Int.random(in: 0..<candidateCount) == 0 {
                selectedURL = url
            }
        }

        guard let imageURL = selectedURL ?? fallbackURL, supportedImageCount > 0 else {
            throw WallpaperGeniusError.noImages(directoryURL.path)
        }

        return imageURL
    }

    private func cacheKey(for imageURL: URL) throws -> String {
        let values = try imageURL.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
        let modifiedAt = values.contentModificationDate?.timeIntervalSince1970 ?? 0
        let fileSize = values.fileSize ?? 0
        return "\(imageURL.path)|\(fileSize)|\(modifiedAt)"
    }

    private func setDesktopImage(_ imageURL: URL) throws {
        let updateIdentifier = UUID().uuidString
        var currentPosterURLs: Set<URL> = []

        for (index, screen) in NSScreen.screens.enumerated() {
            let fillColor = desktopFillColor(for: screen)
            let options: [NSWorkspace.DesktopImageOptionKey: Any] = [
                .imageScaling: NSNumber(value: NSImageScaling.scaleAxesIndependently.rawValue),
                .allowClipping: NSNumber(value: false),
                .fillColor: fillColor
            ]
            let posterURL = try desktopPosterURL(
                for: imageURL,
                screen: screen,
                index: index,
                updateIdentifier: updateIdentifier,
                fillColor: fillColor
            )
            try NSWorkspace.shared.setDesktopImageURL(posterURL, for: screen, options: options)
            currentPosterURLs.insert(posterURL)
        }

        removeStaleDesktopPosters(keeping: currentPosterURLs)
    }

    private func desktopPosterURL(
        for imageURL: URL,
        screen: NSScreen,
        index: Int,
        updateIdentifier: String,
        fillColor: NSColor
    ) throws -> URL {
        guard let image = NSImage(contentsOf: imageURL) else {
            throw WallpaperGeniusError.imagePreparationFailed
        }

        let scale = screen.backingScaleFactor
        let pixelSize = CGSize(
            width: max(1, round(screen.frame.width * scale)),
            height: max(1, round(screen.frame.height * scale))
        )
        let data = try posterJPEGData(
            from: image,
            canvasPixelSize: pixelSize,
            fillColor: fillColor,
            compression: 0.92
        )
        let outputURL = store.containerURL.appendingPathComponent(
            "DesktopWallpaper-\(updateIdentifier)-\(index).jpg",
            isDirectory: false
        )
        try data.write(to: outputURL, options: .atomic)
        return outputURL
    }

    private func removeStaleDesktopPosters(keeping currentPosterURLs: Set<URL>) {
        guard let posterURLs = try? FileManager.default.contentsOfDirectory(
            at: store.containerURL,
            includingPropertiesForKeys: nil
        ) else {
            return
        }

        for posterURL in posterURLs {
            guard posterURL.lastPathComponent.hasPrefix("DesktopWallpaper-"),
                  posterURL.pathExtension.lowercased() == "jpg",
                  !currentPosterURLs.contains(posterURL) else {
                continue
            }

            try? FileManager.default.removeItem(at: posterURL)
        }
    }

    private func desktopFillColor(for screen: NSScreen) -> NSColor {
        guard let color = NSWorkspace.shared.desktopImageOptions(for: screen)?[.fillColor] as? NSColor else {
            return Self.fallbackDesktopPosterFillColor
        }

        return calibratedRGBColor(from: color) ?? Self.fallbackDesktopPosterFillColor
    }

    private func calibratedRGBColor(from color: NSColor) -> NSColor? {
        guard let rgbColor = color.usingColorSpace(.genericRGB) ?? color.usingColorSpace(.deviceRGB) else {
            return nil
        }

        return NSColor(
            calibratedRed: rgbColor.redComponent,
            green: rgbColor.greenComponent,
            blue: rgbColor.blueComponent,
            alpha: 1
        )
    }

    private func posterJPEGData(
        from image: NSImage,
        canvasPixelSize: CGSize,
        fillColor: NSColor,
        compression: CGFloat
    ) throws -> Data {
        let pixelWidth = Int(canvasPixelSize.width.rounded())
        let pixelHeight = Int(canvasPixelSize.height.rounded())
        guard pixelWidth > 0,
              pixelHeight > 0,
              let bitmap = NSBitmapImageRep(
                bitmapDataPlanes: nil,
                pixelsWide: pixelWidth,
                pixelsHigh: pixelHeight,
                bitsPerSample: 8,
                samplesPerPixel: 4,
                hasAlpha: true,
                isPlanar: false,
                colorSpaceName: .deviceRGB,
                bytesPerRow: 0,
                bitsPerPixel: 0
              ),
              let context = NSGraphicsContext(bitmapImageRep: bitmap) else {
            throw WallpaperGeniusError.imagePreparationFailed
        }
        bitmap.size = canvasPixelSize

        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = context

        let canvasRect = NSRect(origin: .zero, size: canvasPixelSize)
        fillColor.setFill()
        canvasRect.fill()

        let imageSize = image.size
        guard imageSize.width > 0, imageSize.height > 0 else {
            NSGraphicsContext.restoreGraphicsState()
            throw WallpaperGeniusError.imagePreparationFailed
        }

        let fitScale = min(canvasPixelSize.width / imageSize.width, canvasPixelSize.height / imageSize.height)
        let drawSize = CGSize(width: imageSize.width * fitScale, height: imageSize.height * fitScale)
        let drawRect = NSRect(
            x: (canvasPixelSize.width - drawSize.width) / 2,
            y: (canvasPixelSize.height - drawSize.height) / 2,
            width: drawSize.width,
            height: drawSize.height
        )
        image.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)

        NSGraphicsContext.restoreGraphicsState()

        guard let data = bitmap.representation(using: .jpeg, properties: [.compressionFactor: compression]) else {
            throw WallpaperGeniusError.imagePreparationFailed
        }

        return data
    }

    private func resizedJPEGData(from imageURL: URL, maxPixelSize: Int, compression: CGFloat) throws -> Data {
        guard let source = CGImageSourceCreateWithURL(imageURL as CFURL, nil) else {
            throw WallpaperGeniusError.imagePreparationFailed
        }

        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize
        ]

        guard let image = CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary) else {
            throw WallpaperGeniusError.imagePreparationFailed
        }

        let data = NSMutableData()
        guard let destination = CGImageDestinationCreateWithData(
            data,
            UTType.jpeg.identifier as CFString,
            1,
            nil
        ) else {
            throw WallpaperGeniusError.imagePreparationFailed
        }

        CGImageDestinationAddImage(
            destination,
            image,
            [kCGImageDestinationLossyCompressionQuality: compression] as CFDictionary
        )

        guard CGImageDestinationFinalize(destination) else {
            throw WallpaperGeniusError.imagePreparationFailed
        }

        return data as Data
    }

    private func requestInsight(for imageURL: URL, jpegData: Data) async throws -> WallpaperLearningCard {
        try await requestGeminiInsight(for: imageURL, jpegData: jpegData)
    }

    private func requestGeminiInsight(for imageURL: URL, jpegData: Data) async throws -> WallpaperLearningCard {
        let body = GeminiGenerateContentRequest(
            contents: [
                .user(parts: [
                    .jpegImage(jpegData),
                    .text(Self.learningCardPrompt(for: imageURL))
                ])
            ],
            generationConfig: GeminiGenerationConfig(
                maxOutputTokens: 2200,
                temperature: 0.35,
                responseMimeType: "application/json",
                responseJsonSchema: .learningCard
            )
        )

        let response = try await performGeminiRequest(body: body)
        let outputText = response.text
        guard let card = Self.learningCard(from: outputText, sourceImagePath: imageURL.path) else {
            throw WallpaperGeniusError.invalidProviderResponse(.gemini)
        }

        return card
    }

    private func requestGeminiText(prompt: String) async throws -> String {
        let body = GeminiGenerateContentRequest(
            contents: [.user(parts: [.text(prompt)])],
            generationConfig: GeminiGenerationConfig(maxOutputTokens: 80)
        )

        return try await performGeminiRequest(body: body).text
    }

    private func performGeminiRequest(body: GeminiGenerateContentRequest) async throws -> GeminiGenerateContentResponse {
        let trimmedKey = geminiAPIKey.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedKey.isEmpty else {
            throw WallpaperGeniusError.missingAPIKey(.gemini)
        }

        let model = normalizedGeminiModel(settings.geminiModel)
        guard let encodedModel = model.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed),
              let url = URL(string: "https://generativelanguage.googleapis.com/v1beta/models/\(encodedModel):generateContent") else {
            throw WallpaperGeniusError.provider(.gemini, "The Gemini model name is not valid.")
        }

        var request = URLRequest(url: url)
        request.httpMethod = "POST"
        request.timeoutInterval = 60
        request.httpBody = try JSONEncoder().encode(body)
        request.setValue("application/json", forHTTPHeaderField: "Content-Type")
        request.setValue(trimmedKey, forHTTPHeaderField: "x-goog-api-key")

        return try await performJSONRequest(request, provider: .gemini)
    }

    private func performJSONRequest<T: Decodable>(_ request: URLRequest, provider: AIProvider) async throws -> T {
        let (data, response) = try await URLSession.shared.data(for: request)
        let statusCode = (response as? HTTPURLResponse)?.statusCode ?? 0
        let responseText = String(data: data, encoding: .utf8) ?? ""

        guard statusCode < 400 else {
            let errorEnvelope = try? JSONDecoder().decode(GeminiErrorEnvelope.self, from: data)
            let message = errorEnvelope?.error?.message
                ?? (responseText.isEmpty ? "\(provider.displayName) request failed with HTTP \(statusCode)." : responseText)
            throw WallpaperGeniusError.provider(provider, message)
        }

        do {
            return try JSONDecoder().decode(T.self, from: data)
        } catch {
            throw WallpaperGeniusError.provider(provider, "Could not decode \(provider.displayName) response: \(error.localizedDescription)")
        }
    }

    private func normalizedModel(_ model: String, fallback: String) -> String {
        let trimmed = model.trimmingCharacters(in: .whitespacesAndNewlines)
        return trimmed.isEmpty ? fallback : trimmed
    }

    private func normalizedGeminiModel(_ model: String) -> String {
        normalizedModel(model, fallback: WallpaperGeniusConstants.defaultGeminiModel)
            .replacingOccurrences(of: "models/", with: "")
    }

    private func normalizedGeminiModelSelection(_ model: String) -> String {
        let normalized = normalizedGeminiModel(model)
        return WallpaperGeniusConstants.compatibleGeminiModels.contains(normalized)
            ? normalized
            : WallpaperGeniusConstants.defaultGeminiModel
    }

    private static func learningCardPrompt(for imageURL: URL) -> String {
        """
        Create text for three transparent desktop widget sizes about the attached wallpaper image. The image filename is "\(imageURL.lastPathComponent)" and may help identify the source. The user's collection may include literary, biblical, mythological, historical, or art-book illustrations, so infer cautiously.

        Return only one raw JSON object, with no markdown, no prose before it, and no code fence. Use exactly this shape:
        {"title":"A concise image title for the small widget, 2 to 7 words.","sourceLocation":"The original work plus location in that work, e.g. Canto IV, Inferno, Divine Comedy; Book 3, Paradise Lost; Genesis 22:1-14.","mediumOriginalText":"A contextual excerpt or close paraphrase that includes what happens just before the depicted moment, the moment itself, and what follows or is at stake. Do not return only a canto, chapter, verse, or paragraph number.","largeOriginalText":"A longer complete excerpt or close paraphrase of the same source passage, retained for app preview and fallback display.","largeCommentary":"Interpretive commentary on the original text, not a description of the picture. Include a metaphor or symbolic reading, a parallel from another body of work or tradition, and a fun reception fact when reliable."}

        Hard character limits:
        - title: \(Self.titleCharacterLimit) characters maximum.
        - sourceLocation: \(Self.sourceLocationCharacterLimit) characters maximum.
        - mediumOriginalText: \(Self.mediumOriginalTextCharacterLimit) characters maximum. Aim for 280 to 340 characters when the source is identifiable.
        - largeOriginalText: \(Self.largeOriginalTextCharacterLimit) characters maximum.
        - largeCommentary: \(Self.largeCommentaryCharacterLimit) characters maximum. Aim for 620 to 740 characters when there is enough reliable material.

        Use the available widget space with complete prose, not bullets. If you can confidently identify public-domain source text, quote or closely paraphrase the relevant passage with a little before-and-after context. If exact wording is uncertain, provide a close paraphrase and state uncertainty plainly. The sourceLocation must include the work title and the nearest reliable internal location; if uncertain, say "Source uncertain" instead of inventing a precise citation. The largeCommentary must go beyond explaining what happens in the scene: give interpretation, metaphor, cross-text comparison, reception history, or a surprising fact. Prominent readers or schools of interpretation are welcome when relevant and reliable, such as Jung, Nietzsche, Freud, Marie-Louise von Franz, Joseph Campbell, Osho, or Catholic commentators. Do not fabricate quotes, citations, or claims that a named person interpreted the exact passage. Never use ellipses, trailing dots, or incomplete sentences.
        """
    }

    private static func learningCard(from outputText: String, sourceImagePath: String) -> WallpaperLearningCard? {
        guard let jsonData = jsonObjectData(from: outputText),
              let object = try? JSONSerialization.jsonObject(with: jsonData) as? [String: Any] else {
            return nil
        }

        let cardObject = nestedLearningCardObject(in: object)
        let title = limitedTitle(cleanedString(cardObject["title"] ?? cardObject["name"]) ?? "Wallpaper Study Card")
        let sourceLocation = limitedSourceLocation(
            cleanedString(
                cardObject["sourceLocation"]
                    ?? cardObject["source_location"]
                    ?? cardObject["sourceReference"]
                    ?? cardObject["source_reference"]
                    ?? cardObject["citation"]
                    ?? cardObject["location"]
            ) ?? "Source uncertain"
        )
        guard let rawMediumOriginalText = cleanedString(
            cardObject["mediumOriginalText"]
                ?? cardObject["medium_original_text"]
                ?? cardObject["originalText"]
                ?? cardObject["original_text"]
                ?? cardObject["context"]
                ?? cardObject["summary"]
                ?? cardObject["description"]
        ) else {
            return nil
        }
        let mediumOriginalText = completeText(
            rawMediumOriginalText,
            maxCharacters: Self.mediumOriginalTextCharacterLimit
        )

        let rawLargeOriginalText = cleanedString(
            cardObject["largeOriginalText"]
                ?? cardObject["large_original_text"]
                ?? cardObject["originalText"]
                ?? cardObject["original_text"]
                ?? cardObject["context"]
                ?? cardObject["summary"]
                ?? cardObject["description"]
        ) ?? mediumOriginalText
        let largeOriginalText = completeText(
            rawLargeOriginalText,
            maxCharacters: Self.largeOriginalTextCharacterLimit
        )

        let rawLargeCommentary = cleanedString(
            cardObject["largeCommentary"]
                ?? cardObject["large_commentary"]
                ?? cardObject["commentary"]
                ?? cardObject["interestingFact"]
                ?? cardObject["interesting_fact"]
                ?? cardObject["fact"]
                ?? cardObject["note"]
        ) ?? "No commentary was generated for this wallpaper yet."
        let largeCommentary = completeText(
            rawLargeCommentary,
            maxCharacters: Self.largeCommentaryCharacterLimit
        )

        return WallpaperLearningCard(
            title: title,
            sourceLocation: sourceLocation,
            mediumOriginalText: mediumOriginalText,
            largeOriginalText: largeOriginalText,
            largeCommentary: largeCommentary,
            sourceImagePath: sourceImagePath,
            sharedImageFilename: "DailyWallpaper.jpg",
            generatedAt: Date(),
            status: nil
        )
    }

    private static func jsonObjectData(from outputText: String) -> Data? {
        let trimmed = outputText.trimmingCharacters(in: .whitespacesAndNewlines)
        let stripped = stripMarkdownFence(from: trimmed)

        for candidate in [stripped, trimmed] {
            if let data = validJSONObjectData(from: candidate) {
                return data
            }
        }

        guard let objectText = firstBalancedJSONObject(in: stripped) ?? firstBalancedJSONObject(in: trimmed) else {
            return nil
        }

        return validJSONObjectData(from: objectText)
    }

    private static func validJSONObjectData(from text: String) -> Data? {
        guard let data = text.data(using: .utf8),
              (try? JSONSerialization.jsonObject(with: data)) is [String: Any] else {
            return nil
        }

        return data
    }

    private static func stripMarkdownFence(from text: String) -> String {
        guard text.hasPrefix("```") else {
            return text
        }

        var lines = text.components(separatedBy: .newlines)
        if lines.first?.hasPrefix("```") == true {
            lines.removeFirst()
        }
        if lines.last?.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("```") == true {
            lines.removeLast()
        }

        return lines.joined(separator: "\n").trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func firstBalancedJSONObject(in text: String) -> String? {
        var startIndex: String.Index?
        var depth = 0
        var isInString = false
        var isEscaped = false
        var index = text.startIndex

        while index < text.endIndex {
            let character = text[index]

            if isInString {
                if isEscaped {
                    isEscaped = false
                } else if character == "\\" {
                    isEscaped = true
                } else if character == "\"" {
                    isInString = false
                }
            } else if character == "\"" {
                isInString = true
            } else if character == "{" {
                if depth == 0 {
                    startIndex = index
                }
                depth += 1
            } else if character == "}" {
                guard depth > 0 else {
                    index = text.index(after: index)
                    continue
                }

                depth -= 1
                if depth == 0, let startIndex {
                    return String(text[startIndex...index])
                }
            }

            index = text.index(after: index)
        }

        return nil
    }

    private static func nestedLearningCardObject(in object: [String: Any]) -> [String: Any] {
        for key in ["card", "learningCard", "learning_card", "learning_card_json"] {
            if let nestedObject = object[key] as? [String: Any] {
                return nestedObject
            }
        }

        return object
    }

    private static func cleanedString(_ value: Any?) -> String? {
        if let string = value as? String {
            let cleaned = normalizedGeneratedText(string)
            return cleaned.isEmpty ? nil : cleaned
        }

        if let object = value as? [String: Any] {
            return cleanedString(object["text"] ?? object["value"] ?? object["prompt"] ?? object["question"])
        }

        return nil
    }

    private static func limitedTitle(_ title: String) -> String {
        let normalized = normalizedGeneratedText(title)
        guard normalized.count > Self.titleCharacterLimit else {
            return normalized
        }

        return limitedWords(in: normalized, maxCharacters: Self.titleCharacterLimit)
    }

    private static func limitedSourceLocation(_ sourceLocation: String) -> String {
        let normalized = normalizedGeneratedText(sourceLocation)
        guard normalized.count > Self.sourceLocationCharacterLimit else {
            return normalized
        }

        return limitedWords(in: normalized, maxCharacters: Self.sourceLocationCharacterLimit)
    }

    private static func limitedWords(in text: String, maxCharacters: Int) -> String {
        var words: [String] = []
        var currentLength = 0
        for word in text.split(separator: " ") {
            let wordLength = word.count
            let nextLength = words.isEmpty ? wordLength : currentLength + 1 + wordLength
            guard nextLength <= maxCharacters else {
                break
            }

            words.append(String(word).trimmingCharacters(in: .punctuationCharacters))
            currentLength = nextLength
        }

        if !words.isEmpty {
            return words.joined(separator: " ")
        }

        return String(text.prefix(maxCharacters))
    }

    private static func completeText(_ text: String, maxCharacters: Int) -> String {
        let normalized = normalizedGeneratedText(text)
        guard normalized.count > maxCharacters || !hasTerminalPunctuation(normalized) else {
            return normalized
        }

        let sentences = completeSentences(in: normalized)
        var output = ""

        for sentence in sentences {
            let candidate = output.isEmpty ? sentence : "\(output) \(sentence)"
            guard candidate.count <= maxCharacters else {
                break
            }

            output = candidate
        }

        if !output.isEmpty {
            return output
        }

        return fallbackCompleteSentence(from: normalized, maxCharacters: maxCharacters)
    }

    private static func normalizedGeneratedText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private static func completeSentences(in text: String) -> [String] {
        let pattern = #"[^.!?]+[.!?][""'’”)\]]*"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else {
            return []
        }

        let range = NSRange(text.startIndex..<text.endIndex, in: text)
        return regex.matches(in: text, range: range).compactMap { match in
            guard let matchRange = Range(match.range, in: text) else {
                return nil
            }

            return String(text[matchRange]).trimmingCharacters(in: .whitespacesAndNewlines)
        }
    }

    private static func fallbackCompleteSentence(from text: String, maxCharacters: Int) -> String {
        var words: [String] = []
        var currentLength = 0

        for word in text.split(separator: " ") {
            let wordLength = word.count
            let nextLength = words.isEmpty ? wordLength : currentLength + 1 + wordLength
            guard nextLength <= maxCharacters - 1 else {
                break
            }

            words.append(String(word).trimmingCharacters(in: .punctuationCharacters))
            currentLength = nextLength
        }

        let fallback = words.joined(separator: " ").trimmingCharacters(in: .whitespacesAndNewlines)
        return fallback.isEmpty ? "" : "\(fallback)."
    }

    private static func hasTerminalPunctuation(_ text: String) -> Bool {
        guard let lastCharacter = text.last else {
            return false
        }

        return ".!?".contains(lastCharacter)
    }

}

private struct ImageDirectoryAccess {
    let url: URL
    let isSecurityScoped: Bool

    func stopAccessing() {
        if isSecurityScoped {
            url.stopAccessingSecurityScopedResource()
        }
    }
}

private struct GeminiGenerateContentRequest: Encodable {
    var contents: [GeminiContent]
    var generationConfig: GeminiGenerationConfig?
}

private struct GeminiContent: Codable {
    var role: String?
    var parts: [GeminiPart]

    static func user(parts: [GeminiPart]) -> GeminiContent {
        GeminiContent(role: "user", parts: parts)
    }
}

private struct GeminiPart: Codable {
    var text: String?
    var inlineData: GeminiInlineData?

    enum CodingKeys: String, CodingKey {
        case text
        case inlineData = "inline_data"
    }

    static func text(_ text: String) -> GeminiPart {
        GeminiPart(text: text, inlineData: nil)
    }

    static func jpegImage(_ data: Data) -> GeminiPart {
        GeminiPart(
            text: nil,
            inlineData: GeminiInlineData(mimeType: "image/jpeg", data: data.base64EncodedString())
        )
    }
}

private struct GeminiInlineData: Codable {
    var mimeType: String
    var data: String

    enum CodingKeys: String, CodingKey {
        case mimeType = "mime_type"
        case data
    }
}

private struct GeminiGenerationConfig: Encodable {
    var maxOutputTokens: Int
    var temperature: Double?
    var responseMimeType: String?
    var responseJsonSchema: GeminiJSONSchema?

    init(
        maxOutputTokens: Int,
        temperature: Double? = nil,
        responseMimeType: String? = nil,
        responseJsonSchema: GeminiJSONSchema? = nil
    ) {
        self.maxOutputTokens = maxOutputTokens
        self.temperature = temperature
        self.responseMimeType = responseMimeType
        self.responseJsonSchema = responseJsonSchema
    }
}

private final class GeminiJSONSchema: Encodable {
    let type: String
    let description: String?
    let properties: [String: GeminiJSONSchema]?
    let required: [String]?
    let items: GeminiJSONSchema?

    init(
        type: String,
        description: String? = nil,
        properties: [String: GeminiJSONSchema]? = nil,
        required: [String]? = nil,
        items: GeminiJSONSchema? = nil
    ) {
        self.type = type
        self.description = description
        self.properties = properties
        self.required = required
        self.items = items
    }

    static let learningCard = GeminiJSONSchema(
        type: "object",
        properties: [
            "title": .string("A concise image title for the small widget. Maximum 38 characters."),
            "sourceLocation": .string("The original work plus nearest reliable location in that work, e.g. Canto IV, Inferno, Divine Comedy. Maximum 84 characters."),
            "mediumOriginalText": .string("A contextual excerpt or close paraphrase with before, depicted moment, and after/context. Aim for 280 to 340 characters. Maximum 360 characters."),
            "largeOriginalText": .string("A longer complete excerpt or close paraphrase of the same source passage for app preview and fallback display. Maximum 360 characters."),
            "largeCommentary": .string("Interpretive commentary that goes beyond scene description. Include metaphor, cross-text comparison, reception history, or a fun fact when reliable. Aim for 620 to 740 characters. Maximum 760 characters.")
        ],
        required: ["title", "sourceLocation", "mediumOriginalText", "largeOriginalText", "largeCommentary"]
    )

    static func string(_ description: String? = nil) -> GeminiJSONSchema {
        GeminiJSONSchema(type: "string", description: description)
    }

    static func array(of items: GeminiJSONSchema, description: String? = nil) -> GeminiJSONSchema {
        GeminiJSONSchema(type: "array", description: description, items: items)
    }
}

private struct GeminiGenerateContentResponse: Decodable {
    var candidates: [GeminiCandidate]?

    var text: String {
        candidates?
            .flatMap { $0.content?.parts ?? [] }
            .compactMap(\.text)
            .filter { !$0.isEmpty }
            .joined(separator: "\n") ?? ""
    }
}

private struct GeminiCandidate: Decodable {
    var content: GeminiContent?
}

private struct GeminiErrorEnvelope: Decodable {
    var error: GeminiAPIError?
}

private struct GeminiAPIError: Decodable {
    var message: String?
}

private enum WallpaperGeniusError: LocalizedError {
    case noImages(String)
    case imageDirectoryPermissionRequired(String)
    case missingAPIKey(AIProvider)
    case imagePreparationFailed
    case invalidProviderResponse(AIProvider)
    case provider(AIProvider, String)

    var errorDescription: String? {
        switch self {
        case .noImages(let path):
            return "No supported image files were found in \(path)."
        case .imageDirectoryPermissionRequired(let path):
            return "Wallpaper Genius needs permission to read \(path). Click Choose... and select that folder once."
        case .missingAPIKey(let provider):
            return "Add a \(provider.displayName) API key before generating a learning card."
        case .imagePreparationFailed:
            return "Could not prepare the selected image."
        case .invalidProviderResponse(let provider):
            return "\(provider.displayName) returned a response, but it was not valid learning-card JSON."
        case .provider(_, let message):
            return message
        }
    }
}

private enum Keychain {
    private static let geminiService = "WallpaperGeniusGemini"
    private static let account = "apiKey"

    static func geminiAPIKey() -> String? {
        password(service: geminiService)
    }

    static func saveGeminiAPIKey(_ apiKey: String) throws {
        try savePassword(apiKey, service: geminiService)
    }

    private static func password(service: String) -> String? {
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account,
            kSecReturnData as String: true,
            kSecMatchLimit as String: kSecMatchLimitOne
        ]

        var result: AnyObject?
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess,
              let data = result as? Data else {
            return nil
        }

        return String(data: data, encoding: .utf8)
    }

    private static func savePassword(_ password: String, service: String) throws {
        let data = Data(password.utf8)
        let query: [String: Any] = [
            kSecClass as String: kSecClassGenericPassword,
            kSecAttrService as String: service,
            kSecAttrAccount as String: account
        ]
        let attributes: [String: Any] = [
            kSecValueData as String: data
        ]

        let updateStatus = SecItemUpdate(query as CFDictionary, attributes as CFDictionary)
        if updateStatus == errSecSuccess {
            return
        }

        guard updateStatus == errSecItemNotFound else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(updateStatus))
        }

        var newItem = query
        newItem[kSecValueData as String] = data
        let addStatus = SecItemAdd(newItem as CFDictionary, nil)
        guard addStatus == errSecSuccess else {
            throw NSError(domain: NSOSStatusErrorDomain, code: Int(addStatus))
        }
    }
}
