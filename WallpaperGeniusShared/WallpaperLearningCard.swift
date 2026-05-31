import Foundation

struct WallpaperLearningCard: Codable, Equatable, Hashable, Sendable {
    var title: String
    var sourceLocation: String
    var mediumOriginalText: String
    var largeOriginalText: String
    var largeCommentary: String
    var sourceImagePath: String
    var sharedImageFilename: String
    var generatedAt: Date
    var status: String?

    private enum CodingKeys: String, CodingKey {
        case title
        case sourceLocation
        case sourceLocationSnake = "source_location"
        case sourceReference
        case citation
        case mediumOriginalText
        case largeOriginalText
        case largeCommentary
        case context
        case commentary
        case prompts
        case sourceImagePath
        case sharedImageFilename
        case generatedAt
        case status
    }

    static let placeholder = WallpaperLearningCard(
        title: "Wallpaper Genius",
        sourceLocation: "Daily wallpaper study",
        mediumOriginalText: "Choose your wallpaper folder, add a Gemini API key, and run today's update.",
        largeOriginalText: "Choose your wallpaper folder, add a Gemini API key, and run today's update. The widget will show the source passage associated with the selected illustration.",
        largeCommentary: "Commentary will appear here after the first generated wallpaper analysis.",
        sourceImagePath: "",
        sharedImageFilename: "",
        generatedAt: Date(),
        status: nil
    )

    init(
        title: String,
        sourceLocation: String,
        mediumOriginalText: String,
        largeOriginalText: String,
        largeCommentary: String,
        sourceImagePath: String,
        sharedImageFilename: String,
        generatedAt: Date,
        status: String? = nil
    ) {
        self.title = title
        self.sourceLocation = sourceLocation
        self.mediumOriginalText = mediumOriginalText
        self.largeOriginalText = largeOriginalText
        self.largeCommentary = largeCommentary
        self.sourceImagePath = sourceImagePath
        self.sharedImageFilename = sharedImageFilename
        self.generatedAt = generatedAt
        self.status = status
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.title = try container.decode(String.self, forKey: .title)
        self.sourceLocation = try container.decodeIfPresent(String.self, forKey: .sourceLocation)
            ?? container.decodeIfPresent(String.self, forKey: .sourceLocationSnake)
            ?? container.decodeIfPresent(String.self, forKey: .sourceReference)
            ?? container.decodeIfPresent(String.self, forKey: .citation)
            ?? ""
        let legacyContext = try container.decodeIfPresent(String.self, forKey: .context)
        let legacyCommentary = try container.decodeIfPresent(String.self, forKey: .commentary)
            ?? container.decodeIfPresent([String].self, forKey: .prompts)?.first
            ?? "Commentary will appear after the next wallpaper analysis."
        let decodedMediumOriginalText = try container.decodeIfPresent(String.self, forKey: .mediumOriginalText)
            ?? legacyContext
            ?? "Original text will appear after the next wallpaper analysis."
        self.mediumOriginalText = decodedMediumOriginalText
        self.largeOriginalText = try container.decodeIfPresent(String.self, forKey: .largeOriginalText)
            ?? legacyContext
            ?? decodedMediumOriginalText
        self.largeCommentary = try container.decodeIfPresent(String.self, forKey: .largeCommentary)
            ?? legacyCommentary
        self.sourceImagePath = try container.decodeIfPresent(String.self, forKey: .sourceImagePath) ?? ""
        self.sharedImageFilename = try container.decodeIfPresent(String.self, forKey: .sharedImageFilename) ?? ""
        self.generatedAt = try container.decodeIfPresent(Date.self, forKey: .generatedAt) ?? Date()
        self.status = try container.decodeIfPresent(String.self, forKey: .status)
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.container(keyedBy: CodingKeys.self)
        try container.encode(title, forKey: .title)
        try container.encode(sourceLocation, forKey: .sourceLocation)
        try container.encode(mediumOriginalText, forKey: .mediumOriginalText)
        try container.encode(largeOriginalText, forKey: .largeOriginalText)
        try container.encode(largeCommentary, forKey: .largeCommentary)
        try container.encode(sourceImagePath, forKey: .sourceImagePath)
        try container.encode(sharedImageFilename, forKey: .sharedImageFilename)
        try container.encode(generatedAt, forKey: .generatedAt)
        try container.encodeIfPresent(status, forKey: .status)
    }
}

enum AIProvider: String, Codable, CaseIterable, Identifiable, Sendable {
    case gemini

    var id: String { rawValue }

    var displayName: String {
        switch self {
        case .gemini:
            return "Gemini"
        }
    }
}

struct WallpaperGeniusSettings: Codable, Equatable, Sendable {
    var imageDirectoryPath: String
    var imageDirectoryBookmark: Data?
    var provider: AIProvider
    var geminiModel: String
    var updateDesktop: Bool
    var deferAutomaticUpdatesInLowPowerMode: Bool
    var lastUpdateDate: String?
    var lastImagePath: String?

    init(
        imageDirectoryPath: String = WallpaperGeniusConstants.defaultImageDirectory,
        imageDirectoryBookmark: Data? = nil,
        provider: AIProvider = .gemini,
        geminiModel: String = WallpaperGeniusConstants.defaultGeminiModel,
        updateDesktop: Bool = true,
        deferAutomaticUpdatesInLowPowerMode: Bool = true,
        lastUpdateDate: String? = nil,
        lastImagePath: String? = nil
    ) {
        self.imageDirectoryPath = imageDirectoryPath
        self.imageDirectoryBookmark = imageDirectoryBookmark
        self.provider = provider
        self.geminiModel = geminiModel
        self.updateDesktop = updateDesktop
        self.deferAutomaticUpdatesInLowPowerMode = deferAutomaticUpdatesInLowPowerMode
        self.lastUpdateDate = lastUpdateDate
        self.lastImagePath = lastImagePath
    }

    init(from decoder: Decoder) throws {
        let container = try decoder.container(keyedBy: CodingKeys.self)
        self.imageDirectoryPath = try container.decodeIfPresent(String.self, forKey: .imageDirectoryPath) ?? WallpaperGeniusConstants.defaultImageDirectory
        self.imageDirectoryBookmark = try container.decodeIfPresent(Data.self, forKey: .imageDirectoryBookmark)
        self.provider = try container.decodeIfPresent(AIProvider.self, forKey: .provider) ?? .gemini
        self.geminiModel = try container.decodeIfPresent(String.self, forKey: .geminiModel) ?? WallpaperGeniusConstants.defaultGeminiModel
        self.updateDesktop = try container.decodeIfPresent(Bool.self, forKey: .updateDesktop) ?? true
        self.deferAutomaticUpdatesInLowPowerMode = try container.decodeIfPresent(Bool.self, forKey: .deferAutomaticUpdatesInLowPowerMode) ?? true
        self.lastUpdateDate = try container.decodeIfPresent(String.self, forKey: .lastUpdateDate)
        self.lastImagePath = try container.decodeIfPresent(String.self, forKey: .lastImagePath)
    }

    static let `default` = WallpaperGeniusSettings()
}
