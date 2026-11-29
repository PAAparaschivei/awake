import AppKit
import AwakeCore
import AwakePower
import Combine
import SwiftUI

@main
struct AwakeApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene { Settings { EmptyView() } }
}

@MainActor
final class AppDelegate: NSObject, NSApplicationDelegate, NSPopoverDelegate {
    private let session = SessionController(closedLid: ClosedLidController(
        helperURL: Bundle.main.bundleURL.appendingPathComponent("Contents/Helpers/AwakeLidGuard"),
        dryRun: CommandLine.arguments.contains("--test-lid-helper")
    ))
    private let popover = NSPopover()
    private let model = PopoverModel()
    private var item: NSStatusItem?
    private var observation: AnyCancellable?
    private var control: ControlServer?
    private var icons: [StatusIcon.State: NSImage] = [:]
    private var shownIcon: StatusIcon.State?

    func applicationDidFinishLaunching(_ notification: Notification) {
        NSApp.setActivationPolicy(.accessory)
        if let index = CommandLine.arguments.firstIndex(of: "--render-previews"),
           CommandLine.arguments.indices.contains(index + 1) {
            PreviewRenderer.run(directory: CommandLine.arguments[index + 1])
            exit(0)
        }
        if let identity = Bundle.main.bundleIdentifier,
           NSRunningApplication.runningApplications(withBundleIdentifier: identity)
            .contains(where: { $0.processIdentifier != ProcessInfo.processInfo.processIdentifier }) {
            NSApp.terminate(nil)
            return
        }
        if let index = CommandLine.arguments.firstIndex(of: "--test-appearance"),
           CommandLine.arguments.indices.contains(index + 1) {
            let name: NSAppearance.Name = CommandLine.arguments[index + 1] == "light" ? .aqua : .darkAqua
            NSApp.appearance = NSAppearance(named: name)
        }
        session.setAllowsClosedLid(CommandLine.arguments.contains("--verify-installed")
                                  ? false : (UserDefaults.standard.object(forKey: "allowsClosedLid") as? Bool ?? false))

        popover.behavior = CommandLine.arguments.contains("--show-popover") ? .applicationDefined : .transient
        popover.appearance = NSApp.appearance
        popover.animates = true
        popover.delegate = self
        popover.contentViewController = NSHostingController(rootView: AwakePopover(
            session: session,
            model: model,
            testDuration: Self.testDuration,
            quit: { NSApp.terminate(nil) },
            close: { [weak self] in self?.popover.performClose(nil) }
        ).background(Color(nsColor: .windowBackgroundColor)))
        popover.contentSize = NSSize(width: Self.width, height: 380)

        let statusItem = NSStatusBar.system.statusItem(withLength: NSStatusItem.squareLength)
        statusItem.autosaveName = "Awake"
        item = statusItem
        statusItem.button?.target = self
        statusItem.button?.action = #selector(togglePopover)
        statusItem.button?.sendAction(on: [.leftMouseUp])
        statusItem.button?.imagePosition = .imageOnly
        statusItem.button?.setAccessibilityLabel("Awake")
        observation = session.objectWillChange.sink { [weak self] _ in
            Task { @MainActor [weak self] in self?.updateIcon() }
        }
        updateIcon()
        NSWorkspace.shared.notificationCenter.addObserver(
            self, selector: #selector(didWake), name: NSWorkspace.didWakeNotification, object: nil
        )
        startControl()
        if CommandLine.arguments.contains("--show-popover") {
            DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) { [weak self] in
                guard let self, !self.popover.isShown else { return }
                self.togglePopover()
                self.applyPreview()
            }
        }
        if CommandLine.arguments.contains("--verify-installed") {
            Task { @MainActor [self] in
                try? await Task.sleep(for: .seconds(1))
                if !popover.isShown { togglePopover() }
                await InstalledVerification.run(
                    session: session,
                    statusButton: item!.button!,
                    root: popover.contentViewController!.view,
                    shortDuration: Self.testDuration
                )
            }
        }
    }

    func applicationWillTerminate(_ notification: Notification) {
        control?.stop()
        session.shutdown()
        NSWorkspace.shared.notificationCenter.removeObserver(self)
    }

    func applicationShouldHandleReopen(_ sender: NSApplication, hasVisibleWindows flag: Bool) -> Bool {
        if !popover.isShown { togglePopover() }
        return false
    }

    private func updateIcon() {
        let state = StatusIcon.state(active: session.isActive, remainingSeconds: session.remainingSeconds)
        if state != shownIcon {
            shownIcon = state
            // One image per state, so the same state always shows the identical image.
            let image = icons[state] ?? StatusIcon.image(state)
            icons[state] = image
            item?.button?.image = image
        }
        let value = session.isActive ? (session.remainingTime.map { "\($0) remaining" } ?? "On") : "Off"
        if item?.button?.toolTip != "Awake: \(value)" {
            item?.button?.toolTip = "Awake: \(value)"
            item?.button?.setAccessibilityValue(value)
        }
        if popover.isShown { fitPopover() }
    }

    private static let width: CGFloat = 280

    private func fitPopover() {
        guard let view = popover.contentViewController?.view else { return }
        view.layoutSubtreeIfNeeded()
        let size = NSSize(width: Self.width, height: max(300, view.fittingSize.height))
        if popover.contentSize != size { popover.contentSize = size }
    }

    /// The `awake` command reaches the session here. Development builds without a bundle keep
    /// away from the installed app's socket unless a path is given.
    private func startControl() {
        guard !CommandLine.arguments.contains("--verify-installed"),
              Bundle.main.bundleIdentifier != nil
                || ProcessInfo.processInfo.environment["AWAKE_CONTROL_SOCKET"] != nil else { return }
        control = try? ControlServer { [session] line in
            guard let command = AwakeCommand(wire: line) else { return "error: Unknown command." }
            return session.perform(command)
        }
    }

    // Explicit design-review hook: --show-popover --preview off|timed|long|on, then optionally
    // --keys <text> typed into the real window and --snapshot <png> of the popover's own view.
    private func applyPreview() {
        let arguments = CommandLine.arguments
        func value(_ flag: String) -> String? {
            guard let index = arguments.firstIndex(of: flag), arguments.indices.contains(index + 1) else { return nil }
            return arguments[index + 1]
        }
        guard let state = value("--preview") else { return }
        switch state {
        case "timed": session.start(duration: 6312)
        case "long": session.start(duration: 9 * 3600 + 720)
        case "on": session.start()
        default: break
        }
        guard let view = popover.contentViewController?.view, let window = view.window else { return }
        print("WINDOW \(window.windowNumber)")
        fflush(stdout)
        Task { @MainActor [self] in
            try? await Task.sleep(for: .seconds(1.4))
            // In --keys, "~" is Return, "!" is Escape and "^" is Command-Q.
            for character in value("--keys") ?? "" {
                let special: [Character: (String, UInt16)] = ["~": ("\r", 36), "!": ("\u{1B}", 53), "^": ("q", 12)]
                let (text, code) = special[character] ?? (String(character), 0)
                for kind in [NSEvent.EventType.keyDown, .keyUp] {
                    guard let event = NSEvent.keyEvent(
                        with: kind, location: .zero, modifierFlags: character == "^" ? .command : [],
                        timestamp: ProcessInfo.processInfo.systemUptime, windowNumber: window.windowNumber, context: nil,
                        characters: text, charactersIgnoringModifiers: text, isARepeat: false, keyCode: code) else { continue }
                    // Key equivalents are routed by the application, plain keys by the window.
                    if character == "^" { NSApp.sendEvent(event) } else { window.sendEvent(event) }
                }
                try? await Task.sleep(for: .milliseconds(120))
            }
            guard let path = value("--snapshot") else { return }
            try? await Task.sleep(for: .seconds(1.2))
            fitPopover()
            view.layoutSubtreeIfNeeded()
            if let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds) {
                view.cacheDisplay(in: view.bounds, to: bitmap)
                try? bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: path))
            }
            let first = window.firstResponder.map { String(describing: type(of: $0)) } ?? "none"
            print("SNAPSHOT \(path) key=\(window.isKeyWindow) responder=\(first) size=\(Int(view.bounds.width))x\(Int(view.bounds.height)) session=\(session.remainingTime ?? (session.isActive ? "on" : "off"))")
            fflush(stdout)
            NSApp.terminate(nil)
        }
    }

    func popoverDidClose(_ notification: Notification) { model.isOpen = false }

    @objc private func didWake() { session.refreshRemainingTime() }

    @objc private func togglePopover() {
        guard let button = item?.button else { return }
        if popover.isShown {
            popover.performClose(nil)
        } else {
            session.refreshRemainingTime()
            model.battery = PowerState.battery
            model.isOpen = true
            fitPopover()
            NSApp.activate(ignoringOtherApps: true)
            popover.show(relativeTo: button.bounds, of: button, preferredEdge: .minY)
            if let window = popover.contentViewController?.view.window {
                window.title = "Awake"
                window.makeKey()
            }
        }
    }

    // Explicit local verification hook. Normal launches always use full hours.
    private static var testDuration: TimeInterval? {
        let arguments = CommandLine.arguments
        guard let index = arguments.firstIndex(of: "--test-duration-seconds"),
              arguments.indices.contains(index + 1),
              let seconds = TimeInterval(arguments[index + 1]),
              seconds.isFinite, (1...30).contains(seconds) else { return nil }
        return seconds
    }
}
