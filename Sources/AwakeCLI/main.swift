import AwakeCore
import AwakePower
import Darwin
import Foundation

// `awake`: drives the running menu bar app, so the app stays the one place that holds a session.
// Installed inside the bundle as Contents/Helpers/awake and linked onto the PATH.

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("awake: \(message)\n".utf8))
    exit(1)
}

func finish(_ reply: String) -> Never {
    if reply.hasPrefix("error: ") { fail(String(reply.dropFirst(7))) }
    print(reply)
    exit(0)
}

/// The app this command ships in, else the usual install location.
func appBundle() -> URL {
    var size = UInt32(PATH_MAX)
    var buffer = [CChar](repeating: 0, count: Int(size))
    if _NSGetExecutablePath(&buffer, &size) == 0, let real = realpath(buffer, nil) {
        defer { free(real) }
        let bundle = URL(fileURLWithPath: String(cString: real))
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        if bundle.pathExtension == "app" { return bundle }
    }
    return FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications/Awake.app")
}

func battery() -> String {
    guard let battery = PowerState.battery else { return "" }
    return " Battery \(battery.percent)%, \(battery.onBattery ? "on battery" : "plugged in")."
}

func run(_ tool: String, _ arguments: [String]) -> Int32 {
    let task = Process()
    task.executableURL = URL(fileURLWithPath: tool)
    task.arguments = arguments
    do { try task.run() } catch { return -1 }
    task.waitUntilExit()
    return task.terminationStatus
}

/// Sends a command, opening Awake first when it is not running.
func sendStartingApp(_ line: String) throws -> String {
    do { return try Control.send(line) } catch is Control.Unreachable {}
    let bundle = appBundle()
    guard run("/usr/bin/open", ["-g", "-a", bundle.path]) == 0 else {
        throw Control.Failure(message: "Could not open \(bundle.path).")
    }
    let deadline = Date().addingTimeInterval(10)
    while Date() < deadline {
        usleep(200_000)
        do { return try Control.send(line) } catch is Control.Unreachable { continue }
    }
    throw Control.Failure(message: "Awake opened but did not answer.")
}

do {
    let command = try AwakeCommand.parse(arguments: Array(CommandLine.arguments.dropFirst()))
    switch command {
    case .help:
        print(AwakeCommand.usage)
    case .status, .off:
        // Never open the app just to report or stop: not running already means off.
        do { finish(try Control.send(command.wire!)) } catch is Control.Unreachable {
            finish("Off. Awake is not running.\(battery())")
        }
    case .on, .start, .extend:
        finish(try sendStartingApp(command.wire!))
    case .sleep:
        _ = try? Control.send("off")
        // Closed-lid mode blocks sleep until its helper has restored the setting.
        let deadline = Date().addingTimeInterval(6)
        while PowerState.sleepDisabled == true && Date() < deadline { usleep(200_000) }
        if PowerState.sleepDisabled == true {
            fail("Sleep is disabled system-wide by another tool (pmset disablesleep), so the Mac cannot sleep.")
        }
        print("Session ended. Sleeping now.")
        fflush(stdout)
        if run("/usr/bin/pmset", ["sleepnow"]) != 0 { fail("macOS refused to sleep.") }
    }
} catch {
    fail(error.localizedDescription)
}
