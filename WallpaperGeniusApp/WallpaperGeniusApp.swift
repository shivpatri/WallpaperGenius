import AppKit
import SwiftUI

@main
struct WallpaperGeniusApp: App {
    @NSApplicationDelegateAdaptor(WallpaperGeniusAppDelegate.self) private var appDelegate
    @StateObject private var controller = WallpaperGeniusController()
    @State private var didHandleLaunchPresentation = false

    var body: some Scene {
        WindowGroup {
            ContentView(controller: controller)
                .frame(minWidth: 760, minHeight: 520)
                .onAppear {
                    controller.start()
                    handleLaunchPresentationIfNeeded()
                }
        }
        .windowResizability(.contentMinSize)
    }

    private func handleLaunchPresentationIfNeeded() {
        guard !didHandleLaunchPresentation else {
            return
        }

        didHandleLaunchPresentation = true
        guard Self.wasLaunchedAsLoginItem else {
            return
        }

        DispatchQueue.main.async {
            NSApp.setActivationPolicy(.accessory)
            NSApp.hide(nil)
        }
    }

    private static var wasLaunchedAsLoginItem: Bool {
        let event = NSAppleEventManager.shared().currentAppleEvent
        return event?.paramDescriptor(forKeyword: keyAEPropData)?.enumCodeValue == keyAELaunchedAsLogInItem
    }
}

final class WallpaperGeniusAppDelegate: NSObject, NSApplicationDelegate {
    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        sender.setActivationPolicy(.regular)
        sender.unhide(nil)
        sender.activate(ignoringOtherApps: true)
        return true
    }
}
