import AwakePower
import Foundation

/// What the `awake` command can ask for. Parsing and wording live here so they can be tested
/// without a running app.
public enum AwakeCommand: Equatable, Sendable {
    case status, on, off, start(TimeInterval), extend(TimeInterval), sleep, help

    public struct Invalid: Error, LocalizedError, Equatable {
        public let message: String
        public var errorDescription: String? { message }
    }

    public static let longest: TimeInterval = 24 * 3600

    public static func parse(arguments: [String]) throws -> AwakeCommand {
        let words = arguments.map { $0.lowercased() }
        guard let first = words.first else { return .status }
        let rest = words.dropFirst().joined()
        switch first {
        case "status" where rest.isEmpty: return .status
        case "on" where rest.isEmpty: return .on
        case "off" where rest.isEmpty, "stop" where rest.isEmpty: return .off
        case "sleep" where rest.isEmpty: return .sleep
        case "help", "-h", "--help": return .help
        case "for": return .start(try length(rest))
        case "add", "extend": return .extend(try length(rest))
        default:
            let text = words.joined()
            if text.hasPrefix("+") { return .extend(try length(String(text.dropFirst()))) }
            return .start(try length(text))
        }
    }

    private static func length(_ text: String) throws -> TimeInterval {
        guard let seconds = duration(text) else {
            throw Invalid(message: "\"\(text)\" is not a duration. Try 1h, 90m, 1h30m or 2:15, up to 24h. Run awake help for all commands.")
        }
        return seconds
    }

    /// `1h`, `90m`, `1h30m`, `1h30`, `1.5h`, `45s`, `2:15`. A bare number means minutes.
    public static func duration(_ text: String) -> TimeInterval? {
        if text.contains(":") {
            // Hours and minutes as a clock would write them.
            let parts = text.split(separator: ":", omittingEmptySubsequences: false)
            guard parts.count == 2, (1...2).contains(parts[0].count), (1...2).contains(parts[1].count),
                  parts.allSatisfy({ $0.allSatisfy { $0.isASCII && $0.isNumber } }),
                  let hours = Double(parts[0]), let minutes = Double(parts[1]), minutes < 60 else { return nil }
            let total = hours * 3600 + minutes * 60
            return total >= 1 && total <= longest ? total : nil
        }
        let units: [Character: Double] = ["h": 3600, "m": 60, "s": 1]
        var total = 0.0
        var number = ""
        var used: [Character] = []
        for character in text.lowercased() {
            if character.isASCII, character.isNumber || character == "." { number.append(character); continue }
            guard let unit = units[character], !used.contains(character), let value = Double(number) else { return nil }
            total += value * unit
            used.append(character)
            number = ""
        }
        if !number.isEmpty {
            // A trailing number is minutes: "45", or the "30" in "1h30".
            guard let value = Double(number), used.isEmpty || used == ["h"] else { return nil }
            total += value * 60
        }
        guard total.isFinite, total >= 1, total <= longest else { return nil }
        return total
    }

    /// The line sent to the app. `sleep` and `help` are handled by the command itself.
    public var wire: String? {
        switch self {
        case .status: "status"
        case .on: "on"
        case .off: "off"
        case .start(let seconds): "start \(Int(seconds.rounded()))"
        case .extend(let seconds): "extend \(Int(seconds.rounded()))"
        case .sleep, .help: nil
        }
    }

    public init?(wire: String) {
        let parts = wire.split(separator: " ")
        switch (parts.first, parts.count) {
        case ("status", 1): self = .status
        case ("on", 1): self = .on
        case ("off", 1): self = .off
        case ("start", 2), ("extend", 2):
            guard let seconds = TimeInterval(parts[1]), seconds >= 1, seconds <= Self.longest else { return nil }
            self = parts[0] == "start" ? .start(seconds) : .extend(seconds)
        default: return nil
        }
    }

    public static let usage = """
        awake            Show whether Awake is on, the time left and the battery
        awake on         Keep the Mac awake until you turn it off
        awake 1h         Keep it awake for a duration: 90m, 1h30m, 2:15, 45 (minutes)
        awake +1h        Add time to the running session
        awake off        End the session
        awake sleep      End the session and put the Mac to sleep now
        """
}

extension SessionController {
    /// One line a person can read on a phone.
    public var summary: String {
        var parts: [String] = []
        if !isActive {
            parts.append("Off.")
        } else if let remaining = remainingTime, let end = endsAt {
            parts.append("On for \(remaining), until \(end.formatted(date: .omitted, time: .shortened)).")
        } else {
            parts.append("On with no limit.")
        }
        if closedLidActive {
            parts.append("Closed-lid mode active.")
        } else if isActive, allowsClosedLid {
            parts.append(closedLidMessage ?? "Closed-lid mode is not active.")
        }
        if let errorMessage { parts.append(errorMessage) }
        if let battery = PowerState.battery {
            parts.append("Battery \(battery.percent)%, \(battery.onBattery ? "on battery" : "plugged in").")
        }
        return parts.joined(separator: " ")
    }

    public func perform(_ command: AwakeCommand) -> String {
        switch command {
        case .status: break
        case .on: start()
        case .off: stop()
        case .start(let seconds):
            let hours = seconds.truncatingRemainder(dividingBy: 3600) == 0 ? Int(seconds / 3600) : nil
            start(duration: seconds, hours: hours.flatMap { (1...4).contains($0) ? $0 : nil })
        case .extend(let seconds): extend(by: seconds)
        case .sleep, .help: return "error: The awake command handles this itself."
        }
        return summary
    }
}
