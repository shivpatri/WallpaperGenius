import Foundation
import SwiftUI
import WidgetKit

struct WallpaperGeniusEntry: TimelineEntry {
    let date: Date
    let card: WallpaperLearningCard
}

struct WallpaperGeniusProvider: TimelineProvider {
    func placeholder(in context: Context) -> WallpaperGeniusEntry {
        WallpaperGeniusEntry(date: Date(), card: .placeholder)
    }

    func getSnapshot(in context: Context, completion: @escaping (WallpaperGeniusEntry) -> Void) {
        let card = WallpaperGeniusStore.shared.loadCard()
        completion(WallpaperGeniusEntry(date: Date(), card: card))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<WallpaperGeniusEntry>) -> Void) {
        let card = WallpaperGeniusStore.shared.loadCard()
        let entry = WallpaperGeniusEntry(date: Date(), card: card)
        completion(Timeline(entries: [entry], policy: .never))
    }
}

struct WallpaperGeniusWidgetExtentionEntryView: View {
    @Environment(\.widgetFamily) private var family
    let entry: WallpaperGeniusEntry

    var body: some View {
        content
            .padding(contentPadding)
            .wallpaperTextContrast()
            .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
            .containerBackground(for: .widget) {
            Color.clear
        }
    }

    @ViewBuilder
    private var content: some View {
        switch family {
        case .systemSmall:
            smallContent
        case .systemMedium:
            mediumContent
        default:
            largeContent
        }
    }

    private var smallContent: some View {
        VStack(alignment: .leading, spacing: 7) {
            Spacer(minLength: 0)

            Text(entry.card.title)
                .font(.medieval(size: 21))
                .lineLimit(3)
                .minimumScaleFactor(0.68)
                .allowsTightening(true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            Text(sourceLocationText)
                .font(.medieval(size: 10.5))
                .lineLimit(3)
                .lineSpacing(1)
                .minimumScaleFactor(0.7)
                .allowsTightening(true)
                .foregroundStyle(.white.opacity(0.86))
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)

            Spacer(minLength: 0)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
    }

    private var mediumContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            widgetHeading("Original Text")

            Text(completeText(mediumWidgetText, maxCharacters: 360))
                .font(.medieval(size: 12))
                .lineSpacing(2)
                .minimumScaleFactor(0.84)
                .allowsTightening(true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var largeContent: some View {
        VStack(alignment: .leading, spacing: 6) {
            widgetHeading("Interpretation/Commentary")

            Text(completeText(entry.card.largeCommentary, maxCharacters: 760))
                .font(.medieval(size: 11.5))
                .lineSpacing(2)
                .minimumScaleFactor(0.84)
                .allowsTightening(true)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private var contentPadding: CGFloat {
        family == .systemSmall ? 12 : 14
    }

    private func widgetHeading(_ title: String) -> some View {
        Text(title)
            .font(.medieval(size: 9.5))
            .lineLimit(1)
            .minimumScaleFactor(0.8)
            .allowsTightening(true)
            .foregroundStyle(.white.opacity(0.78))
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var sourceLocationText: String {
        let normalized = normalizedWidgetText(entry.card.sourceLocation)
        return normalized.isEmpty ? "Source location pending" : normalized
    }

    private var mediumWidgetText: String {
        let mediumText = normalizedWidgetText(entry.card.mediumOriginalText)
        let longerSourceText = normalizedWidgetText(entry.card.largeOriginalText)
        return longerSourceText.count > mediumText.count ? longerSourceText : mediumText
    }

    private func completeText(_ text: String, maxCharacters: Int) -> String {
        let normalized = normalizedWidgetText(text)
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

    private func normalizedWidgetText(_ text: String) -> String {
        text
            .replacingOccurrences(of: "…", with: "")
            .replacingOccurrences(of: "...", with: "")
            .components(separatedBy: .whitespacesAndNewlines)
            .filter { !$0.isEmpty }
            .joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
    }

    private func completeSentences(in text: String) -> [String] {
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

    private func fallbackCompleteSentence(from text: String, maxCharacters: Int) -> String {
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

    private func hasTerminalPunctuation(_ text: String) -> Bool {
        guard let lastCharacter = text.last else {
            return false
        }

        return ".!?".contains(lastCharacter)
    }
}

struct WallpaperGeniusWidgetExtention: Widget {
    let kind = "WallpaperGeniusWidgetExtention"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: WallpaperGeniusProvider()) { entry in
            WallpaperGeniusWidgetExtentionEntryView(entry: entry)
        }
        .configurationDisplayName("Wallpaper Genius")
        .description("Title, source text, and commentary for today's wallpaper.")
        .supportedFamilies([.systemSmall, .systemMedium, .systemLarge])
        .containerBackgroundRemovable(true)
    }
}

private extension View {
    func wallpaperTextContrast() -> some View {
        self
            .foregroundStyle(.white)
            .shadow(color: .black.opacity(0.98), radius: 1, x: 0, y: 0)
            .shadow(color: .black.opacity(0.88), radius: 2, x: 0, y: 1)
            .shadow(color: .black.opacity(0.72), radius: 6, x: 0, y: 2)
    }
}

private extension Font {
    static func medieval(size: CGFloat) -> Font {
        .custom("Luminari-Regular", size: size)
    }
}
