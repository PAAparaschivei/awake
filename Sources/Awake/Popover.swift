import AwakeCore
import AwakePower
import SwiftUI

/// What the popover needs that is not part of the session.
@MainActor
final class PopoverModel: ObservableObject {
    /// Motion runs only while the popover is on screen.
    @Published var isOpen = false
    @Published var battery: PowerState.Battery?
}

/// States a still drawing cannot reach by itself. Used only by the design renderer.
struct PopoverSeed {
    var drag: Double?
    var hover: Double?
    var entry: String?
}

struct AwakePopover: View {
    @ObservedObject var session: SessionController
    @ObservedObject var model: PopoverModel
    let testDuration: TimeInterval?
    let quit: () -> Void
    let close: () -> Void
    /// Drawn once without a window, where a live text field cannot be shown.
    private let still: Bool

    @Environment(\.colorScheme) private var scheme
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var shownMinutes: Double
    @State private var face: Double
    @State private var dragMinutes: Double?
    @State private var hoverMinutes: Double?
    @State private var entry: String
    @State private var editing: Bool
    @State private var centreHover = false
    @FocusState private var typing: Bool

    private static let band: CGFloat = 188

    init(session: SessionController, model: PopoverModel, testDuration: TimeInterval?,
         quit: @escaping () -> Void, close: @escaping () -> Void = {}, seed: PopoverSeed? = nil) {
        self.session = session
        self.model = model
        self.testDuration = testDuration
        self.quit = quit
        self.close = close
        still = seed != nil
        let minutes = Double(session.remainingSeconds ?? 0) / 60
        _shownMinutes = State(initialValue: minutes)
        _face = State(initialValue: DialFace.fitting(minutes))
        _dragMinutes = State(initialValue: seed?.drag)
        _hoverMinutes = State(initialValue: seed?.hover)
        _entry = State(initialValue: seed?.entry ?? "")
        _editing = State(initialValue: seed?.entry != nil)
    }

    private var accent: Color { Accent.color(scheme) }
    private var quiet: Color { Ink.quiet(scheme) }
    private var noLimit: Bool { session.isActive && session.remainingSeconds == nil }
    /// The typed duration in minutes, when it reads as one.
    private var typed: Double? { editing ? AwakeCommand.duration(entry).map { $0 / 60 } : nil }
    /// A duration being chosen and not yet started.
    private var pending: Double? { dragMinutes ?? typed }
    private var shownFace: Double { typed.map(DialFace.fitting) ?? face }

    var body: some View {
        VStack(spacing: 0) {
            dial
            controls.padding(.top, 10)
            Rectangle().fill(Color.primary.opacity(0.09)).frame(height: 1).padding(.top, 16)
            if session.supportsClosedLid { lid.padding(.top, 12) }
            if let error = session.errorMessage {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
                    Text(error).fixedSize(horizontal: false, vertical: true)
                    Spacer(minLength: 0)
                }
                .font(.system(size: 11)).foregroundStyle(.primary).padding(.top, 10)
            }
            footer.padding(.top, 12)
        }
        .padding(.horizontal, 22).padding(.top, 10).padding(.bottom, 14)
        .frame(width: 280)
        .fixedSize(horizontal: false, vertical: true)
        .onChange(of: session.remainingSeconds, initial: true) { old, seconds in
            let target = Double(seconds ?? 0) / 60
            let step = abs(target - shownMinutes) < 0.1
            // A second ticking away drains evenly; a new duration sweeps into place.
            withAnimation(model.isOpen ? (step ? .linear(duration: 1) : .spring(duration: 0.7, bounce: 0.12)) : nil) {
                shownMinutes = target
                // The face only grows while a session runs, so the marks stay put as it drains.
                if let seconds, old == nil || seconds > (old ?? 0) + 1 { face = DialFace.fitting(target) }
                if seconds == nil { face = 240 }
            }
        }
        .onChange(of: model.isOpen) { _, open in
            entry = ""
            editing = false
            hoverMinutes = nil
            guard open else { return }
            // Typing straight after opening goes to the custom duration.
            DispatchQueue.main.async { typing = true }
            let target = Double(session.remainingSeconds ?? 0) / 60
            face = DialFace.fitting(target)
            guard !reduceMotion, dragMinutes == nil else { return }
            shownMinutes = 0
            withAnimation(.spring(duration: 0.9, bounce: 0.1)) { shownMinutes = target }
        }
        .onChange(of: dragMinutes) { old, new in
            guard let old, let new, old != new else { return }
            let hour = new.truncatingRemainder(dividingBy: 60) == 0
            NSHapticFeedbackManager.defaultPerformer.perform(hour ? .levelChange : .alignment, performanceTime: .now)
        }
        .onChange(of: entry) { _, new in
            let clean = String(new.lowercased().filter { "0123456789hms:.".contains($0) }.prefix(7))
            if clean != new { entry = clean } else if !clean.isEmpty { editing = true }
        }
    }

    // MARK: Dial

    private var dial: some View {
        ZStack {
            Circle()
                .fill(RadialGradient(colors: [accent.opacity(session.isActive ? (scheme == .dark ? 0.16 : 0.12) : 0), .clear],
                                     center: .center, startRadius: 0, endRadius: 72))
                .frame(width: 160, height: 160)
                .animation(.easeInOut(duration: 0.6), value: session.isActive)
                .accessibilityHidden(true)
            ticks.frame(width: Self.band, height: Self.band)
            centre
            grab
            readout
            ForEach(1...4, id: \.self) { quarter in
                let angle = Double(quarter) / 4 * 2 * .pi - .pi / 2
                let hours = DialFace.mark(quarter, face: shownFace)
                HourMark(title: "\(hours)h", selected: shownFace == 240 && session.selectedHours == hours && pending == nil) {
                    start(minutes: Double(hours * 60))
                }
                .offset(x: cos(angle) * 106, y: sin(angle) * 106)
                .accessibilityLabel("\(hours) hour\(hours == 1 ? "" : "s")")
            }
        }
        .frame(width: 236, height: 236)
    }

    @ViewBuilder private var ticks: some View {
        if noLimit && pending == nil {
            TimelineView(.animation(minimumInterval: 1.0 / 30, paused: !model.isOpen || reduceMotion)) { timeline in
                let turn = timeline.date.timeIntervalSinceReferenceDate.truncatingRemainder(dividingBy: 10) / 10
                DialTicks(fraction: 1, ghost: hoverMinutes.map { $0 / shownFace },
                          orbit: reduceMotion ? 0 : turn, scheme: scheme)
            }
        } else {
            DialTicks(fraction: (pending ?? shownMinutes) / shownFace,
                      ghost: pending == nil ? hoverMinutes.map { $0 / shownFace } : nil,
                      orbit: nil, scheme: scheme)
                .animation(dragMinutes == nil && model.isOpen ? .spring(duration: 0.5, bounce: 0.1) : nil, value: typed)
                .animation(model.isOpen ? .spring(duration: 0.6, bounce: 0.1) : nil, value: shownFace)
        }
    }

    /// Turn the ring to set a duration. A click on it sets that point on the face.
    private var grab: some View {
        let size = CGSize(width: Self.band, height: Self.band)
        return Color.clear
            .frame(width: Self.band, height: Self.band)
            .contentShape(DialBand(width: 36), eoFill: true)
            .gesture(DragGesture(minimumDistance: 0)
                .onChanged { value in
                    hoverMinutes = nil
                    endEntry()
                    dragMinutes = DialMath.clamped(DialMath.minutes(at: value.location, in: size, face: face),
                                                   after: dragMinutes, face: face)
                }
                .onEnded { _ in
                    guard let minutes = dragMinutes else { return }
                    shownMinutes = minutes
                    dragMinutes = nil
                    if minutes <= 0 { session.stop() } else { start(minutes: minutes) }
                })
            .onContinuousHover { phase in
                switch phase {
                case .active(let point):
                    hoverMinutes = dragMinutes == nil && !editing
                        ? DialMath.clamped(DialMath.minutes(at: point, in: size, face: face), after: nil, face: face) : nil
                case .ended: hoverMinutes = nil
                }
            }
            .accessibilityElement()
            .accessibilityLabel("Duration")
            .accessibilityValue(noLimit ? "No limit" : (session.isActive ? DialMath.spoken(shownMinutes) : "Off"))
            .accessibilityAdjustableAction { direction in
                let current = session.remainingSeconds.map { Double($0) / 60 } ?? 0
                let next = direction == .increment ? current + 15 : current - 15
                if next <= 0 { session.stop() } else { start(minutes: min(next, 1440)) }
            }
    }

    /// Click the middle of the dial to type a duration.
    private var centre: some View {
        Circle().fill(Color.primary.opacity(centreHover && !editing ? 0.045 : 0))
            .frame(width: 112, height: 112)
            .contentShape(Circle())
            .onTapGesture { beginEntry() }
            .onHover { centreHover = $0 }
            .animation(.easeOut(duration: 0.15), value: centreHover)
            .accessibilityElement()
            .accessibilityLabel("Type a custom duration")
            .accessibilityAddTraits(.isButton)
    }

    private var readout: some View {
        let seconds = dragMinutes.map { Int($0 * 60) } ?? session.remainingSeconds ?? 0
        let idle = !session.isActive && dragMinutes == nil
        return VStack(spacing: 4) {
            ZStack {
                field.opacity(editing ? 1 : 0).allowsHitTesting(editing)
                Group {
                    if noLimit && dragMinutes == nil {
                        Image(systemName: "infinity").font(.system(size: 38, weight: .regular))
                    } else if idle {
                        Text("Off").font(.system(size: 40, weight: .regular)).tracking(-1)
                    } else {
                        HStack(alignment: .firstTextBaseline, spacing: 3) {
                            // The colon is lifted to sit level with the middle of the digits.
                            (Text("\(seconds / 3600)") + Text(":").baselineOffset(3)
                             + Text(String(format: "%02d", (seconds % 3600) / 60)))
                                .font(.system(size: seconds >= 36_000 ? 34 : 42, weight: .regular)).tracking(-1.2)
                                .contentTransition(.numericText(countsDown: true))
                            Text(String(format: "%02d", seconds % 60))
                                .font(.system(size: 14, weight: .medium))
                                .foregroundStyle(quiet)
                                .contentTransition(.numericText(countsDown: true))
                        }
                        .monospacedDigit()
                        .animation(model.isOpen && dragMinutes == nil ? .snappy(duration: 0.35) : nil, value: seconds)
                    }
                }
                .foregroundStyle(idle ? quiet : Color.primary)
                .opacity(editing ? 0 : 1)
                .allowsHitTesting(false)
            }
            .frame(height: 50)
            Text(caption).font(.system(size: 11)).foregroundStyle(quiet).lineLimit(1)
                .allowsHitTesting(false)
        }
        .frame(width: 128)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(session.isActive ? (session.remainingTime.map { "\($0) remaining" } ?? "On with no limit") : "Off")
    }

    /// Always present, so keys typed with the popover open land here; visible only while editing.
    @ViewBuilder private var field: some View {
        if still {
            Text(entry.isEmpty ? " " : entry)
                .font(.system(size: 34, weight: .regular)).tracking(-0.6).monospacedDigit()
        } else {
            TextField("", text: $entry)
                .textFieldStyle(.plain)
                .font(.system(size: 34, weight: .regular)).monospacedDigit()
                .multilineTextAlignment(.center)
                .tint(accent)
                .focused($typing)
                .frame(width: 124)
                .onSubmit { commitEntry() }
                .onExitCommand { if editing { endEntry() } else { close() } }
                .accessibilityLabel("Custom duration")
        }
    }

    private var caption: String {
        if let dragMinutes { return dragMinutes <= 0 ? "Release to turn off" : "Release to start" }
        if editing {
            if let typed { return "Start \(DialMath.spoken(typed)) \u{21A9}" }
            return entry.isEmpty ? "90m, 1h30 or 2:15" : "Try 90m or 2:15"
        }
        if let hoverMinutes { return "Set \(DialMath.spoken(hoverMinutes))" }
        if centreHover { return "Click to type a time" }
        if noLimit { return "Until you turn it off" }
        if let end = session.endsAt { return "Until \(end.formatted(date: .omitted, time: .shortened))" }
        return "Turn the dial or type"
    }

    private func start(minutes: Double) {
        endEntry()
        let hours = minutes.truncatingRemainder(dividingBy: 60) == 0 ? Int(minutes / 60) : nil
        session.start(duration: testDuration ?? minutes * 60, hours: hours.flatMap { (1...4).contains($0) ? $0 : nil })
    }

    private func beginEntry() {
        editing = true
        typing = true
    }

    private func endEntry() {
        guard editing || !entry.isEmpty else { return }
        entry = ""
        editing = false
    }

    private func commitEntry() {
        guard let typed else { return }
        shownMinutes = typed
        face = DialFace.fitting(typed)
        start(minutes: typed)
    }

    // MARK: Controls

    /// One row, always a labelled main action on the right: keep awake when off, turn off when on.
    private var controls: some View {
        let timed = session.isActive && !noLimit
        return HStack(spacing: 8) {
            HStack(spacing: 0) {
                if timed {
                    Segment(title: "+15m", active: false, width: 46) { endEntry(); session.extend(by: 900) }
                        .help("Add 15 minutes").accessibilityLabel("Add 15 minutes")
                    Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 14)
                    Segment(title: "+1h", active: false, width: 41) { endEntry(); session.extend(by: 3600) }
                        .help("Add 1 hour").accessibilityLabel("Add 1 hour")
                    Rectangle().fill(Color.primary.opacity(0.14)).frame(width: 1, height: 14)
                }
                Segment(title: "Custom", active: editing) { if editing { endEntry() } else { beginEntry() } }
                    .help("Type a duration, such as 90m or 2:15").accessibilityLabel("Custom duration")
            }
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Color.primary.opacity(0.05)))
            .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Color.primary.opacity(0.2), lineWidth: 1))
            .clipShape(RoundedRectangle(cornerRadius: 9, style: .continuous))
            .frame(width: timed ? 152 : 78)

            Button { endEntry(); if session.isActive { session.stop() } else { session.start() } } label: {
                if session.isActive {
                    Text("Turn off")
                } else {
                    HStack(spacing: 6) {
                        Image(systemName: "infinity").font(.system(size: 12, weight: .semibold))
                        Text("Keep awake")
                    }
                }
            }
            .buttonStyle(SolidButton())
            .help(session.isActive ? "End the session" : "Keep awake until you turn it off")
            .accessibilityLabel(session.isActive ? "Turn off" : "Keep awake with no limit")
        }
        .frame(height: 32)
        .animation(model.isOpen ? .snappy(duration: 0.28) : nil, value: timed)
        .animation(model.isOpen ? .snappy(duration: 0.28) : nil, value: session.isActive)
    }

    // MARK: Lid and footer

    private var lid: some View {
        VStack(alignment: .leading, spacing: 5) {
            Toggle("Stay awake with the lid closed", isOn: Binding(
                get: { session.allowsClosedLid },
                set: {
                    session.setAllowsClosedLid($0)
                    UserDefaults.standard.set($0, forKey: "allowsClosedLid")
                }
            ))
            .toggleStyle(MiniSwitch())
            if session.allowsClosedLid {
                Text(session.closedLidMessage ?? (session.closedLidActive
                     ? "Closed-lid mode active. Stops at 15% battery."
                     : "Admin approval each time it starts. Stops at 15% battery."))
                    .font(.system(size: 10.5)).foregroundStyle(quiet)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    private var footer: some View {
        HStack(spacing: 0) {
            if let battery = model.battery {
                HStack(spacing: 5) {
                    Image(systemName: batterySymbol(battery)).font(.system(size: 13))
                    Text("\(battery.percent)%").monospacedDigit()
                }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Battery \(battery.percent) percent, \(battery.onBattery ? "on battery" : "plugged in")")
            }
            Spacer(minLength: 0)
            Button(action: quit) {
                HStack(spacing: 6) {
                    Text("Quit")
                    Text("⌘Q").font(.system(size: 10, weight: .medium))
                        .padding(.horizontal, 4).padding(.vertical, 1.5)
                        .background(RoundedRectangle(cornerRadius: 4).fill(Color.primary.opacity(0.08)))
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain).keyboardShortcut("q")
            .accessibilityLabel("Quit Awake")
        }
        .font(.system(size: 11)).foregroundStyle(quiet)
    }

    private func batterySymbol(_ battery: PowerState.Battery) -> String {
        if !battery.onBattery { return "battery.100percent.bolt" }
        switch battery.percent {
        case 88...: return "battery.100percent"
        case 63...: return "battery.75percent"
        case 38...: return "battery.50percent"
        case 13...: return "battery.25percent"
        default: return "battery.0percent"
        }
    }
}

// MARK: Controls

/// An hour written on the face. Quiet until it is the running duration or under the pointer.
private struct HourMark: View {
    let title: String
    let selected: Bool
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.colorScheme) private var scheme

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 11, weight: selected ? .semibold : .medium)).monospacedDigit()
                .foregroundStyle(selected || hovering ? Color.primary : Ink.quiet(scheme))
                .contentTransition(.numericText())
                .frame(width: 30, height: 20)
                .background(Capsule().fill(Color.primary.opacity(hovering ? 0.09 : 0)))
                .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.15), value: hovering)
        .animation(.snappy(duration: 0.3), value: title)
        .accessibilityValue(selected ? "Selected" : "")
    }
}

/// One part of the joined bar under the dial.
private struct Segment: View {
    let title: String
    let active: Bool
    /// Fixed for the short labels, so the longest one gets the room that is left.
    var width: CGFloat?
    let action: () -> Void
    @State private var hovering = false
    @Environment(\.isEnabled) private var enabled

    var body: some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 12, weight: active ? .semibold : .medium)).monospacedDigit()
                .foregroundStyle(Color.primary.opacity(enabled ? 1 : 0.38))
                .frame(maxWidth: width ?? .infinity).frame(height: 32)
                .background(Color.primary.opacity(active ? 0.13 : (hovering && enabled ? 0.07 : 0)))
                .contentShape(Rectangle())
        }
        .buttonStyle(PressDim())
        .onHover { hovering = $0 }
        .animation(.easeOut(duration: 0.12), value: hovering)
    }
}

private struct PressDim: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        configuration.label.opacity(configuration.isPressed ? 0.6 : 1)
    }
}

/// The one filled control: the main action for the current state.
private struct SolidButton: ButtonStyle {
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: 12.5, weight: .semibold))
            .foregroundStyle(scheme == .dark ? Color.black : Color.white)
            .frame(maxWidth: .infinity).frame(height: 32)
            .background(RoundedRectangle(cornerRadius: 9, style: .continuous)
                .fill(Color.primary.opacity(configuration.isPressed ? 0.78 : 0.94)))
            .scaleEffect(configuration.isPressed ? 0.985 : 1)
            .animation(.easeOut(duration: 0.12), value: configuration.isPressed)
            .contentShape(Rectangle())
    }
}

private struct MiniSwitch: ToggleStyle {
    @Environment(\.colorScheme) private var scheme

    func makeBody(configuration: Configuration) -> some View {
        Button { configuration.isOn.toggle() } label: {
            HStack(spacing: 8) {
                configuration.label.font(.system(size: 12)).foregroundStyle(.primary)
                Spacer(minLength: 0)
                Capsule()
                    .fill(Color.primary.opacity(configuration.isOn ? 0.94 : (scheme == .dark ? 0.4 : 0.46)))
                    .frame(width: 28, height: 17)
                    .overlay(alignment: configuration.isOn ? .trailing : .leading) {
                        Circle()
                            .fill(configuration.isOn ? (scheme == .dark ? Color.black : Color.white) : Color.white)
                            .shadow(color: .black.opacity(0.25), radius: 1, y: 0.5)
                            .frame(width: 13, height: 13).padding(2)
                    }
                    .animation(.snappy(duration: 0.2), value: configuration.isOn)
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityAddTraits(.isToggle)
        .accessibilityValue(configuration.isOn ? "On" : "Off")
    }
}
