import SwiftUI

/// One accent, used only for marks. Text always uses the label colour.
enum Accent {
    static func color(_ scheme: ColorScheme) -> Color {
        scheme == .dark ? Color(red: 1.0, green: 0.698, blue: 0.141)    // #FFB224
                        : Color(red: 0.698, green: 0.329, blue: 0.0)    // #B25400
    }
}

/// Secondary text. Set as a share of the label colour so its contrast is known on both surfaces.
enum Ink {
    static func quiet(_ scheme: ColorScheme) -> Color {
        Color.primary.opacity(scheme == .dark ? 0.62 : 0.68)
    }
}

/// One turn of the dial. It is four hours until a session needs more, then twelve, then a day.
enum DialFace {
    static let ticks = 96
    static let faces: [Double] = [240, 720, 1440]

    static func fitting(_ minutes: Double) -> Double { faces.first { minutes <= $0 } ?? 1440 }
    /// Five minutes on the four-hour face, fifteen on twelve, thirty on a day.
    static func step(_ face: Double) -> Double { face / 48 }
    /// The hours written at each quarter turn.
    static func mark(_ quarter: Int, face: Double) -> Int { Int(face / 240) * quarter }
}

/// The ring of ticks. `fraction` animates, so a new duration or a new face sweeps into place.
struct DialTicks: View, @preconcurrency Animatable {
    /// Lit share of the face, 0 to 1.
    var fraction: Double
    /// Share of the face the pointer would set, shown faintly.
    var ghost: Double?
    /// 0 to 1 while a session has no limit: where the bright mark is on its way round.
    var orbit: Double?
    var scheme: ColorScheme

    static let radius: CGFloat = 81

    var animatableData: Double {
        get { fraction }
        set { fraction = newValue }
    }

    var body: some View {
        Canvas { context, size in
            let center = CGPoint(x: size.width / 2, y: size.height / 2)
            let radius = Self.radius
            let count = Double(DialFace.ticks)
            let accent = Accent.color(scheme)
            let lit = Color.primary
            let dark = scheme == .dark
            let minorRest = Color.primary.opacity(dark ? 0.17 : 0.20)
            let hourRest = Color.primary.opacity(dark ? 0.38 : 0.46)
            // Where the session stands, in ticks. The warm end of the arc rides this point and
            // slides between ticks, so nothing jumps as time drains.
            let point = max(0, min(1, fraction)) * count

            for index in 0..<DialFace.ticks {
                // The tick at twelve o'clock is the last one: it lights when the face is full.
                let position = Double(index == 0 ? DialFace.ticks : index)
                let hour = index % 24 == 0
                let angle = Double(index) / count * 2 * .pi - .pi / 2
                let direction = CGPoint(x: cos(angle), y: sin(angle))
                let length: CGFloat = hour ? 12 : 6.5
                let style = StrokeStyle(lineWidth: hour ? 1.75 : 1.25, lineCap: .round)
                func tick(reach: CGFloat) -> Path {
                    var path = Path()
                    path.move(to: CGPoint(x: center.x + direction.x * (radius + reach),
                                          y: center.y + direction.y * (radius + reach)))
                    path.addLine(to: CGPoint(x: center.x + direction.x * (radius - length),
                                             y: center.y + direction.y * (radius - length)))
                    return path
                }

                context.stroke(tick(reach: 0), with: .color(hour ? hourRest : minorRest), style: style)

                if let orbit {
                    let behind = (orbit * count - position).truncatingRemainder(dividingBy: count)
                    let distance = behind < 0 ? behind + count : behind
                    let strength = distance < 22 ? pow(1 - distance / 22, 2) : 0
                    let path = tick(reach: 2.5 * strength)
                    context.stroke(path, with: .color(lit.opacity(0.78 * (1 - strength))), style: style)
                    if strength > 0 {
                        var glow = context
                        if distance < 2 { glow.addFilter(.shadow(color: accent.opacity(0.9), radius: 5)) }
                        glow.stroke(path, with: .color(accent.opacity(strength)), style: style)
                    }
                    continue
                }

                let amount = max(0, min(1, point - (position - 1)))
                if let ghost, amount < 1, position <= ghost * count {
                    context.stroke(tick(reach: 0), with: .color(lit.opacity(0.42)), style: style)
                }
                guard amount > 0 else { continue }
                // Lit ticks are rays: they warm and reach further out towards the leading end.
                let behind = max(0, point - position)
                let warmth = exp(-behind / 2.6)
                let path = tick(reach: 2.5 * amount * warmth)
                context.stroke(path, with: .color(lit.opacity(amount * (1 - warmth))), style: style)
                var glow = context
                if behind < 2 { glow.addFilter(.shadow(color: accent.opacity(0.8 * amount), radius: 5)) }
                glow.stroke(path, with: .color(accent.opacity(amount * warmth)), style: style)
            }

        }
        .accessibilityHidden(true)
    }
}

/// The band you can grab: the ticks and a little either side, not the centre.
struct DialBand: Shape {
    var width: CGFloat

    func path(in rect: CGRect) -> Path {
        var path = Path()
        path.addEllipse(in: rect)
        path.addEllipse(in: rect.insetBy(dx: width, dy: width))
        return path
    }
}

enum DialMath {
    /// Minutes for a point, measured clockwise from twelve o'clock and snapped to the face's step.
    static func minutes(at point: CGPoint, in size: CGSize, face: Double) -> Double {
        let angle = atan2(point.x - size.width / 2, size.height / 2 - point.y)
        let turn = (angle < 0 ? angle + 2 * .pi : angle) / (2 * .pi)
        let step = DialFace.step(face)
        return (turn * face / step).rounded() * step
    }

    /// Stops the value jumping between zero and a full face when a drag crosses twelve o'clock.
    static func clamped(_ value: Double, after previous: Double?, face: Double) -> Double {
        guard let previous else { return value == 0 ? face : value }
        if previous >= face * 0.75 && value <= face * 0.25 { return face }
        if previous <= face * 0.25 && value >= face * 0.75 { return 0 }
        return value
    }

    static func spoken(_ minutes: Double) -> String {
        let total = Int(minutes.rounded())
        let hours = total / 60, rest = total % 60
        if hours == 0 { return "\(rest)m" }
        return rest == 0 ? "\(hours)h" : "\(hours)h \(rest)m"
    }
}
