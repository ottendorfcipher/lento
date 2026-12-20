import AppKit
import LentoKit
import SwiftUI
import UniformTypeIdentifiers

@main
struct LentoApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        Window("Lento", id: "main") {
            ContentView(session: delegate.session, actions: delegate.actions)
                .preferredColorScheme(.dark)
        }
        .windowStyle(.hiddenTitleBar)
        .defaultSize(width: 1080, height: 860)
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Open…") { delegate.actions.open() }.keyboardShortcut("o")
            }
            CommandGroup(after: .saveItem) {
                Button("Export Track…") { delegate.actions.export(loopOnly: false) }.keyboardShortcut("e")
                Button("Export Loop…") { delegate.actions.export(loopOnly: true) }.keyboardShortcut("e", modifiers: [.command, .shift])
            }
            CommandMenu("Playback") {
                Button("Play / Pause  (Space)") { delegate.session.togglePlay() }
                Button("Back to Start or A  (Return)") { delegate.session.returnToStart() }
                Divider()
                Button("Set A  ([)") { delegate.session.setLoopA() }
                Button("Set B  (])") { delegate.session.setLoopB() }
                Button("Loop On / Off  (L)") { delegate.session.toggleLoop() }
                Button("Add Marker  (M)") { delegate.session.addMarker() }
                Divider()
                Button("Faster 5%  (↑)") { delegate.session.nudgeSpeed(byPercent: 5) }
                Button("Slower 5%  (↓)") { delegate.session.nudgeSpeed(byPercent: -5) }
                Button("Original Speed") { delegate.session.setSpeed(1) }
                Divider()
                Button("Metronome On / Off  (K)") { delegate.session.toggleMetronome() }
                Button("Tap Beat  (T)") { delegate.session.tapBeat() }
                Button("Count-in On / Off") { delegate.session.setCountIn(!delegate.session.metronome.countIn) }
                Button("Click Only On / Off") { delegate.session.setClickOnly(!delegate.session.metronome.clickOnly) }
            }
        }
    }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate {
    let session = PracticeSession()
    lazy var actions = AppActions(session: session)
    private var keyMonitor: Any?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.regular)  // needed when run straight from `swift run`
        NSApp.activate()
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self else { return event }
            return KeyboardShortcuts.handle(event, session: self.session) ? nil : event
        }
    }

    func application(_ application: NSApplication, open urls: [URL]) {
        guard let url = urls.first else { return }
        Task { await session.open(url) }
    }

    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { true }

    func applicationWillTerminate(_ notification: Notification) { session.saveNow() }
}

/// Open and save panels.
@MainActor
struct AppActions {
    let session: PracticeSession

    func open() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.audio]
        panel.allowsMultipleSelection = false
        panel.message = "Choose a track to practise with"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await session.open(url) }
    }

    func export(loopOnly: Bool) {
        guard session.isLoaded, session.exportProgress == nil else { return }
        if loopOnly, !session.settings.hasLoop {
            session.message = "Set A and B before exporting a loop."
            return
        }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.mpeg4Audio, .wav]
        panel.allowsOtherFileTypes = false
        let percent = Int((session.settings.speed * 100).rounded())
        panel.nameFieldStringValue = "\(session.title) - \(loopOnly ? "loop " : "")\(percent)%.m4a"
        panel.message = "Name ending .m4a saves AAC; .wav saves 24-bit WAV."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        Task { await session.export(to: url, loopOnly: loopOnly) }
    }
}

/// Single-key shortcuts. Skipped while a text field is being edited, and when ⌘/⌃/⌥ is held.
@MainActor
enum KeyboardShortcuts {
    static func handle(_ event: NSEvent, session: PracticeSession) -> Bool {
        let mods = event.modifierFlags.intersection([.command, .control, .option])
        guard mods.isEmpty, session.isLoaded else { return false }
        if event.window?.firstResponder is NSText { return false }
        let fine = event.modifierFlags.contains(.shift)
        switch event.keyCode {
        case 49: session.togglePlay()                                   // space
        case 36, 76, 115: session.returnToStart()                       // return, enter, home
        case 126: session.nudgeSpeed(byPercent: fine ? 1 : 5)           // up
        case 125: session.nudgeSpeed(byPercent: fine ? -1 : -5)         // down
        case 123: session.seek(bySeconds: fine ? -1 : -5)               // left
        case 124: session.seek(bySeconds: fine ? 1 : 5)                 // right
        default:
            switch event.charactersIgnoringModifiers?.lowercased() {
            case "[": session.setLoopA()
            case "]": session.setLoopB()
            case "l": session.toggleLoop()
            case "m": session.addMarker()
            case "k": session.toggleMetronome()
            case "t": session.tapBeat()
            default: return false
            }
        }
        return true
    }
}
