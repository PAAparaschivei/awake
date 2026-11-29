import AppKit
import AwakeCore
import AwakePower
import SwiftUI

// Invoked only by --render-previews <directory>. Draws the popover's states to PNG files without
// a window, for design review where the screen cannot be captured. It is a drawing of the view,
// not evidence of the installed app.
@MainActor
enum PreviewRenderer {
    static func run(directory: String) {
        let session = SessionController(closedLid: PreviewLid())
        let model = PopoverModel()
        model.battery = PowerState.battery
        var seed = PopoverSeed()
        let states: [(String, () -> Void)] = [
            ("off", { session.stop() }),
            ("hover", { seed = PopoverSeed(hover: 75) }),
            ("drag", { seed = PopoverSeed(drag: 155) }),
            ("typing", { seed = PopoverSeed(entry: "1h30") }),
            ("typing-long", { seed = PopoverSeed(entry: "6h") }),
            ("typing-empty", { seed = PopoverSeed(entry: "") }),
            ("timed", { seed = PopoverSeed(); session.start(duration: 6312) }),
            ("short", { session.start(duration: 1500) }),
            ("preset", { session.start(duration: 7200, hours: 2) }),
            ("long", { session.start(duration: 9 * 3600 + 720) }),
            ("on", { session.start() }),
            ("lid", { session.setAllowsClosedLid(true); session.start(duration: 10_800, hours: 3) })
        ]
        for (name, prepare) in states {
            prepare()
            for scheme in [ColorScheme.dark, .light] {
                let surface = scheme == .dark ? Color(white: 0.118) : Color(white: 0.925)
                let view = AwakePopover(session: session, model: model, testDuration: nil, quit: {}, seed: seed)
                    .background(surface)
                    .environment(\.colorScheme, scheme)
                let renderer = ImageRenderer(content: view)
                renderer.scale = 2
                guard let image = renderer.nsImage, let tiff = image.tiffRepresentation,
                      let png = NSBitmapImageRep(data: tiff)?.representation(using: .png, properties: [:]) else { continue }
                let file = URL(fileURLWithPath: directory).appendingPathComponent("\(scheme == .dark ? "dark" : "light")-\(name).png")
                try? png.write(to: file)
                print("RENDERED \(file.path)")
            }
        }
        session.shutdown()
    }
}

@MainActor
private final class PreviewLid: ClosedLidManaging {
    var onChange: ((Bool, String?, Bool) -> Void)?
    var helperProcessIdentifier: Int32? { nil }
    func start(duration: TimeInterval?) { onChange?(true, nil, false) }
    func stop() { onChange?(false, nil, false) }
    func shutdown() {}
}
