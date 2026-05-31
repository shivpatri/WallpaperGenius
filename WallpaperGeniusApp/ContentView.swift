import SwiftUI

struct ContentView: View {
    @ObservedObject var controller: WallpaperGeniusController

    var body: some View {
        HSplitView {
            settingsPane
                .frame(minWidth: 340, idealWidth: 380, maxWidth: 460)

            previewPane
                .frame(minWidth: 360)
        }
        .padding(20)
    }

    private var settingsPane: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 18) {
                Text("Wallpaper Genius")
                    .font(.title2.weight(.semibold))

                VStack(alignment: .leading, spacing: 8) {
                    Text("Image Folder")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    HStack(spacing: 8) {
                        Text(controller.settings.imageDirectoryPath)
                            .lineLimit(1)
                            .truncationMode(.middle)
                            .frame(maxWidth: .infinity, alignment: .leading)
                            .padding(.vertical, 5)
                            .padding(.horizontal, 7)
                            .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 5))
                            .overlay {
                                RoundedRectangle(cornerRadius: 5)
                                    .stroke(Color.secondary.opacity(0.24))
                            }

                        Button("Choose...") {
                            controller.chooseImageDirectory()
                        }
                    }
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Gemini API Key")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    SecureField("Stored in Keychain", text: $controller.geminiAPIKey)
                        .textFieldStyle(.roundedBorder)
                }

                VStack(alignment: .leading, spacing: 8) {
                    Text("Model")
                        .font(.caption.weight(.semibold))
                        .foregroundStyle(.secondary)

                    Picker("Gemini model", selection: $controller.settings.geminiModel) {
                        ForEach(WallpaperGeniusConstants.compatibleGeminiModels, id: \.self) { model in
                            Text(model).tag(model)
                        }
                    }
                    .labelsHidden()
                    .pickerStyle(.menu)
                }

                Toggle("Update desktop picture", isOn: $controller.settings.updateDesktop)

                Toggle("Defer automatic updates in Low Power Mode", isOn: $controller.settings.deferAutomaticUpdatesInLowPowerMode)

                Toggle(
                    "Run in background at login and update daily",
                    isOn: Binding(
                        get: { controller.launchAtLoginEnabled },
                        set: { controller.setLaunchAtLogin($0) }
                    )
                )

                Button("Test Gemini Key") {
                    controller.testGeminiConnection()
                }
                .disabled(controller.isUpdating)

                HStack(spacing: 10) {
                    Button("Save Settings") {
                        controller.saveSettings()
                    }

                    Button {
                        controller.runManualUpdate()
                    } label: {
                        if controller.isUpdating {
                            ProgressView()
                                .controlSize(.small)
                        } else {
                            Text("Update with Gemini")
                        }
                    }
                    .buttonStyle(.borderedProminent)
                    .keyboardShortcut(.defaultAction)
                    .disabled(controller.isUpdating)

                    Button("Reset") {
                        controller.resetUpdateState()
                    }
                }

                Divider()

                Text(controller.statusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(4)

                Spacer(minLength: 0)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private var previewPane: some View {
        VStack(alignment: .leading, spacing: 14) {
            ZStack(alignment: .bottomLeading) {
                Rectangle()
                    .fill(Color.black)

                if let image = controller.previewImage {
                    Image(nsImage: image)
                        .resizable()
                        .scaledToFit()
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }

                learningCard
                    .padding(18)
            }
            .clipShape(RoundedRectangle(cornerRadius: 8))
            .overlay {
                RoundedRectangle(cornerRadius: 8)
                    .stroke(Color.secondary.opacity(0.18))
            }

            HStack {
                Spacer()

                Text("Widget reads this same daily card")
                    .font(.caption)
                    .foregroundStyle(.secondary)
            }
        }
    }

    private var learningCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(controller.card.title)
                .font(.medieval(size: 20))
                .foregroundStyle(.white)

            Text(controller.card.largeOriginalText)
                .font(.medieval(size: 14))
                .foregroundStyle(.white.opacity(0.88))
                .lineLimit(4)

            Text(controller.card.largeCommentary)
                .font(.medieval(size: 12))
                .foregroundStyle(.white.opacity(0.78))
                .lineLimit(3)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(16)
        .frame(maxWidth: 420, alignment: .leading)
        .background(.black.opacity(0.68), in: RoundedRectangle(cornerRadius: 8))
    }
}

#Preview {
    ContentView(controller: WallpaperGeniusController())
}

private extension Font {
    static func medieval(size: CGFloat) -> Font {
        .custom("Luminari-Regular", size: size)
    }
}
