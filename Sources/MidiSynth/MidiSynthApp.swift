import AppKit
import SwiftUI

@main
struct MidiSynthApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var appDelegate
    @StateObject private var model = SynthModel()

    var body: some Scene {
        Window("MidiSynth", id: "main") {
            ContentView().environmentObject(model)
        }
        .windowResizability(.contentSize)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("New / Clear Song") { model.newProject() }.keyboardShortcut("n")
            }
            CommandGroup(replacing: .saveItem) {
                Button("Save Project…") { model.saveProject() }.keyboardShortcut("s")
                Button("Open Project…") { model.openProject() }.keyboardShortcut("o")
                Button("Export as MIDI File…") { model.exportMIDI() }.keyboardShortcut("e")
            }
        }
    }
}

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Needed so `swift run` (no .app bundle) still gets a Dock icon, menu bar and key focus.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }
}
