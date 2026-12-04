import AppKit
import SwiftUI
import UsageCore

@main
enum EntryPoint {
    static func main() {
        let args = CommandLine.arguments
        // The same command-line modes as RatokCLI, so commands such as `Ratok --diagnose` keep working.
        if let mode = RatokCommandLine.mode(for: args) { RatokCommandLine.runAndExit(mode) }
        if args.contains("--preview") { RatokPreviewApp.main() }
        else { RatokApp.main() }
    }
}

struct RatokApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate
    var body: some Scene {
        MenuBarExtra {
            Dashboard(store: delegate.store, updates: delegate.updates)
        } label: {
            MenuBarLabel(store: delegate.store)
        }
        .menuBarExtraStyle(.window)
        .commands { AppCommands(store: delegate.store, updates: delegate.updates) }
    }
}

struct RatokPreviewApp: App {
    @State private var store = UsageStore()
    @StateObject private var updates = AppUpdater(enabled: false)
    var body: some Scene {
        WindowGroup("Ratok Preview") { Dashboard(store: store, updates: updates, dismissesOnSettings: false) }
            .windowResizability(.contentSize)
            .commands { AppCommands(store: store, updates: updates) }
    }
}

/// The app has no menu bar of its own, but its main menu still answers key equivalents while one of
/// its windows is in front: ⌘, opens Settings, ⌘W closes the window, and ⌘Q quits.
struct AppCommands: Commands {
    let store: UsageStore
    let updates: AppUpdater
    var body: some Commands {
        CommandGroup(replacing: .appSettings) {
            Button(localized("設定…", "Settings…", language: store.language)) {
                SettingsWindowController.shared.show(store: store, updates: updates)
            }
            .keyboardShortcut(",")
        }
        CommandGroup(replacing: .saveItem) {
            Button(localized("ウインドウを閉じる", "Close Window", language: store.language)) {
                NSApp.keyWindow?.performClose(nil)
            }
            .keyboardShortcut("w")
        }
        CommandGroup(replacing: .appTermination) {
            Button(localized("Ratokを終了", "Quit Ratok", language: store.language)) { NSApp.terminate(nil) }
                .keyboardShortcut("q")
        }
    }
}

/// Owns the store and updater, so the menu bar item, its window and the main menu share them.
final class AppDelegate: NSObject, NSApplicationDelegate {
    let store = UsageStore()
    let updates = AppUpdater()

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApplication.shared.setActivationPolicy(.accessory)
    }
}
