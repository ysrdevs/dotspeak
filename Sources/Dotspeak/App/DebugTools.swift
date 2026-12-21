import AppKit

/// Ways to look at the app and check it without touching it by hand: pictures of a made-up Mac written to
/// files, and checks that run inside the app and print what they found.
///
///     DOTSPEAK_HOME=<scratch> DOTSPEAK_SCALE=2 DOTSPEAK_STILL=1 DOTSPEAK_DEMO=history DOTSPEAK_CAPTURE=out.png Dotspeak
///     DOTSPEAK_HOME=<scratch> Dotspeak --self-test core
///     DOTSPEAK_HOME=<scratch> DOTSPEAK_MOVES=1 DOTSPEAK_DEMO=hud-in DOTSPEAK_FILM=out.png Dotspeak
///
/// Pictures and checks refuse to run without DOTSPEAK_HOME, so they can never change the real settings, and in
/// a scratch home the app never opens the microphone, watches no key and asks macOS nothing.
@MainActor
enum DebugTools {
    /// True when this run is a picture or a check, not the app proper.
    static func runIfAsked() -> Bool {
        let arguments = CommandLine.arguments
        if UpdateDebug.runIfAsked() { return true }
        let wantsTest = arguments.firstIndex(of: "--self-test").flatMap { arguments.indices.contains($0 + 1) ? arguments[$0 + 1] : nil }
        let capture = App.environment["DOTSPEAK_CAPTURE"]
        let icon = App.environment["DOTSPEAK_CAPTURE_ICON"]
        let film = App.environment["DOTSPEAK_FILM"]
        let look = App.environment["DOTSPEAK_LOOK"].flatMap(Double.init)
        let bench = arguments.contains("--bench")
        guard wantsTest != nil || capture != nil || icon != nil || film != nil || look != nil || bench else { return false }
        guard App.scratchHome != nil else {
            print("Set DOTSPEAK_HOME to a scratch folder first.")
            exit(2)
        }
        if bench {
            Task { @MainActor in exit(Int32(await BenchTool.run())) }
        } else if let wantsTest {
            Task { @MainActor in
                let failed = await SelfTest.run(wantsTest)
                exit(failed == 0 ? 0 : 1)
            }
        } else if let icon {
            let ok = Capture.writeMenuBarIcon(to: icon)
            print(ok ? "CAPTURE \(icon)" : "CAPTURE FAILED")
            exit(ok ? 0 : 1)
        } else if let film {
            DispatchQueue.main.async { Film.shoot(to: film) }
        } else if let capture {
            DispatchQueue.main.async { captureDemo(to: capture) }
        } else if let look {
            DispatchQueue.main.async { lookAtPill(for: look) }
        }
        return true
    }

    /// DOTSPEAK_LOOK=<seconds> puts the pill on the real screen for that long, with a made-up voice: it
    /// listens, writes for a moment and goes. With DOTSPEAK_MOVES=1 it moves as it does for real.
    private static func lookAtPill(for seconds: Double) {
        Hud.onScreen = true
        let hud = Hud.shared
        hud.show(Hud.Moment(state: .listening), live: false)
        var ticks = 0
        let voice = Timer(timeInterval: 1.0 / 18, repeats: true) { _ in
            MainActor.assumeIsolated {
                ticks += 1
                hud.view.small.push(Demo.voice[ticks % Demo.voice.count])
            }
        }
        RunLoop.main.add(voice, forMode: .common)
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds) {
            voice.invalidate()
            hud.show(Hud.Moment(state: .writing), live: false)
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 0.9) { hud.show(Hud.Moment(), live: false) }
        DispatchQueue.main.asyncAfter(deadline: .now() + seconds + 1.4) { exit(0) }
    }

    private static func captureDemo(to path: String) {
        // A picture of the local server switched on needs it running: in the scratch home, on this Mac alone.
        LocalServer.shared.apply()
        let view = Demo.stage()
        let wait = Double(App.environment["DOTSPEAK_CAPTURE_DELAY"] ?? "") ?? 0.6
        DispatchQueue.main.asyncAfter(deadline: .now() + wait) {
            view.layoutSubtreeIfNeeded()
            let plain = App.environment["DOTSPEAK_BACKDROP"] == "none"
            // The window gets its three buttons; the small panel is only a rounded card.
            let ok = Capture.write(view, to: path, backdrop: !plain, window: view is RootView, radius: view is RootView ? 12 : 18, margin: view is RootView ? 56 : 44)
            print(ok ? "CAPTURE \(path)" : "CAPTURE FAILED")
            exit(ok ? 0 : 1)
        }
    }
}

/// Pictures of views, taken from the views themselves. Nothing here looks at the screen.
@MainActor
enum Capture {
    /// The view as a bitmap at the capture scale.
    static func image(of view: NSView) -> CGImage? {
        let scale = Look.fixedScale ?? 2
        let size = view.bounds.size
        guard size.width >= 1, size.height >= 1,
              let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: Int(size.width * scale), pixelsHigh: Int(size.height * scale), bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false, colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        rep.size = size
        view.cacheDisplay(in: view.bounds, to: rep)
        return rep.cgImage
    }

    /// Writes the view as a PNG: on its own, or as a window with its three buttons and its shadow on a backdrop.
    static func write(_ view: NSView, to path: String, backdrop: Bool, window: Bool = true, radius: CGFloat = 12, margin: CGFloat = 56) -> Bool {
        guard let image = image(of: view) else { return false }
        let scale = Look.fixedScale ?? 2
        var result = image
        if backdrop {
            let size = CGSize(width: view.bounds.width + margin * 2, height: view.bounds.height + margin * 2)
            guard let composed = Dots.bitmap(size: size, scale: scale, { context in
                let colors: [UInt32] = [0x17110A, 0x35240B, 0x6A4610]
                let gradient = CGGradient(colorsSpace: CGColorSpace(name: CGColorSpace.sRGB), colors: colors.map { RGB($0).cg() } as CFArray, locations: nil)!
                context.drawLinearGradient(gradient, start: .zero, end: CGPoint(x: size.width, y: size.height), options: [.drawsBeforeStartLocation, .drawsAfterEndLocation])
                let rect = CGRect(x: margin, y: margin - 6, width: view.bounds.width, height: view.bounds.height)
                let shape = CGPath(roundedRect: rect, cornerWidth: radius, cornerHeight: radius, transform: nil)
                context.saveGState()
                context.setShadow(offset: CGSize(width: 0, height: -16 * scale), blur: 34 * scale, color: NSColor.black.withAlphaComponent(0.55).cgColor)
                context.setFillColor(Look.card.cg())
                context.addPath(shape)
                context.fillPath()
                context.restoreGState()
                context.saveGState()
                context.addPath(shape)
                context.clip()
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(image, in: CGRect(origin: .zero, size: rect.size))
                context.restoreGState()
                // The window's three buttons, which belong to the window and not to the view.
                for (index, color) in (window ? [0xFF5F57, 0xFEBC2E, 0x28C840] : []).enumerated() {
                    context.setFillColor(RGB(UInt32(color)).cg())
                    context.fillEllipse(in: CGRect(x: rect.minX + 20 + CGFloat(index) * 20, y: rect.minY + 20, width: 12, height: 12))
                }
                context.setStrokeColor(RGB.white.cg(0.14))
                context.setLineWidth(1)
                context.addPath(CGPath(roundedRect: rect.insetBy(dx: 0.5, dy: 0.5), cornerWidth: radius, cornerHeight: radius, transform: nil))
                context.strokePath()
            }) else { return false }
            result = composed
        }
        return png(result, scale: scale, to: path)
    }

    /// The menu bar item's picture in one colour.
    static func menuBarIcon(scale: CGFloat, ink: CGColor) -> CGImage? {
        let icon = StatusItemController.icon()
        guard let mask = icon.bitmap(scale: scale) else { return nil }
        return Dots.bitmap(size: icon.size, scale: scale) { context in
            let rect = CGRect(origin: .zero, size: icon.size)
            context.clip(to: rect, mask: mask)
            context.setFillColor(ink)
            context.fill(rect)
        }
    }

    /// The menu bar item much enlarged, dark on light and light on dark, to judge its shape.
    static func writeMenuBarIcon(to path: String) -> Bool {
        let size = CGSize(width: 260, height: 130)
        guard let image = Dots.bitmap(size: size, scale: 2, { context in
            for (index, pair) in [(RGB(0xE8E8EA), RGB.black), (RGB(0x26262A), RGB.white)].enumerated() {
                let x = CGFloat(index) * 130
                context.setFillColor(pair.0.cg())
                context.fill(CGRect(x: x, y: 0, width: 130, height: 130))
                if let large = menuBarIcon(scale: 10, ink: pair.1.cg(0.9)) {
                    context.saveGState()
                    context.translateBy(x: x + 20, y: 20 + 90)
                    context.scaleBy(x: 1, y: -1)
                    context.interpolationQuality = .none
                    context.draw(large, in: CGRect(x: 0, y: 0, width: 90, height: 90))
                    context.restoreGState()
                }
                if let small = menuBarIcon(scale: 2, ink: pair.1.cg(0.9)) {
                    context.saveGState()
                    context.translateBy(x: x + 108, y: 4 + 18)
                    context.scaleBy(x: 1, y: -1)
                    context.draw(small, in: CGRect(x: 0, y: 0, width: 18, height: 18))
                    context.restoreGState()
                }
            }
        }) else { return false }
        return png(image, scale: 2, to: path)
    }

    static func png(_ image: CGImage, scale: CGFloat, to path: String) -> Bool {
        let rep = NSBitmapImageRep(cgImage: image)
        rep.size = CGSize(width: CGFloat(image.width) / scale, height: CGFloat(image.height) / scale)
        guard let data = rep.representation(using: .png, properties: [:]) else { return false }
        return (try? data.write(to: URL(fileURLWithPath: path))) != nil
    }
}

/// A motion as a strip of pictures a moment apart, taken from the layers as they are seen mid-move. What a
/// layer is masked by is not in the pictures: words that are being written on show whole.
///
/// DOTSPEAK_DEMO names the motion: hud-in, hud-out, hud-grow, hud-typed, pane, switch, intro, intro-models,
/// history-delete, history-new, entry-add, entry-refuse.
@MainActor
enum Film {
    struct Scene {
        var view: NSView
        /// Pixels a point, and the part of the view to show.
        var scale: CGFloat = 2
        var part: CGRect?
        /// When the pictures are taken, in thousandths of a second after the motion begins.
        var times: [Int] = [0, 33, 66, 100, 150, 200, 300, 450]
        var act: () -> Void
    }

    static func scene(_ name: String) -> Scene? {
        let hud = Hud.shared
        let listening = Hud.Moment(state: .listening, elapsed: 5)
        func stageHud(_ moment: Hud.Moment?, live: Bool) {
            hud.panel.setFrameOrigin(CGPoint(x: -30000, y: -20000))
            if let moment { hud.show(moment, live: live) }
            hud.view.meter.set(Demo.voice)
            hud.view.small.set(Demo.pillVoice)
        }
        switch name {
        case "hud-in":
            stageHud(nil, live: false)
            return Scene(view: hud.stage) { hud.show(listening, live: false) }
        case "hud-out":
            stageHud(listening, live: false)
            return Scene(view: hud.stage, times: [0, 33, 66, 100, 133, 166, 200, 260]) { hud.show(Hud.Moment(), live: false) }
        case "hud-grow":
            stageHud(listening, live: false)
            return Scene(view: hud.stage) {
                hud.show(Hud.Moment(state: .listening, note: "Fetching English from Apple", elapsed: 5), live: false)
            }
        case "hud-typed":
            stageHud(Hud.Moment(state: .writing, elapsed: 5), live: false)
            return Scene(view: hud.stage, times: [0, 60, 120, 180, 240, 300, 380, 520]) {
                hud.show(Hud.Moment(message: Dictation.Message(title: "TYPED", detail: Demo.said[0].text, good: true, routine: true)), live: false)
            }
        case "pane":
            Demo.fill()
            MainWindow.shared.show(.history)
            let root = MainWindow.shared.root
            return Scene(view: root, scale: 1, times: [0, 33, 66, 100, 150, 250]) { root.show(.settings) }
        case "intro":
            MainWindow.shared.show(.welcome)
            let root = MainWindow.shared.root
            return Scene(view: root, scale: 1, times: [0, 60, 120, 200, 300, 450]) { root.welcome.go(to: .access) }
        case "intro-models":
            MainWindow.shared.show(.welcome)
            let root = MainWindow.shared.root
            root.welcome.go(to: .models, moving: false)
            root.layoutSubtreeIfNeeded()
            let row = root.welcome.modelRows[0]
            let part = row.convert(row.bounds, to: root).insetBy(dx: 0, dy: -4)
            return Scene(view: root, scale: 2, part: part, times: [0, 60, 120, 200, 320, 480]) { row.show(.fetching(0.3)) }
        case "switch":
            Demo.fill()
            MainWindow.shared.show(.settings)
            let root = MainWindow.shared.root
            root.layoutSubtreeIfNeeded()
            let control = root.settings.words
            let part = control.convert(control.bounds, to: root).insetBy(dx: -20, dy: -10)
            return Scene(view: root, scale: 4, part: part, times: [0, 33, 66, 100, 133, 166, 233, 400]) { control.press() }
        case "history-delete":
            Demo.fill()
            MainWindow.shared.show(.history)
            let root = MainWindow.shared.root
            root.layoutSubtreeIfNeeded()
            let part = CGRect(x: root.history.frame.minX, y: 60, width: root.history.frame.width, height: 280)
            return Scene(view: root, scale: 1, part: part, times: [0, 40, 80, 120, 170, 240, 400]) {
                History.shared.remove(History.shared.entries[1].id)
            }
        case "history-new":
            Demo.fill()
            MainWindow.shared.show(.history)
            let root = MainWindow.shared.root
            root.layoutSubtreeIfNeeded()
            let part = CGRect(x: root.history.frame.minX, y: 60, width: root.history.frame.width, height: 280)
            return Scene(view: root, scale: 1, part: part, times: [0, 40, 80, 120, 170, 240, 400]) {
                var entry = History.shared.entries[2]
                entry.id = "new"
                entry.text = "Move the review to Thursday at ten."
                entry.date = HistoryPane.now()
                History.shared.add(entry)
            }
        case "entry-add":
            Demo.fill()
            MainWindow.shared.show(.dictionary)
            let root = MainWindow.shared.root
            root.layoutSubtreeIfNeeded()
            let part = CGRect(x: root.dictionary.frame.minX, y: 60, width: root.dictionary.frame.width, height: 240)
            return Scene(view: root, scale: 1, part: part, times: [0, 40, 80, 120, 170, 240, 400]) {
                root.dictionary.first.text = "Okonkwo"
                root.dictionary.save()
            }
        case "entry-refuse":
            Demo.fill()
            MainWindow.shared.show(.dictionary)
            let root = MainWindow.shared.root
            root.layoutSubtreeIfNeeded()
            let part = CGRect(x: root.dictionary.frame.minX, y: 60, width: root.dictionary.frame.width, height: 90)
            return Scene(view: root, scale: 1, part: part, times: [0, 50, 100, 150, 200, 260, 340]) {
                root.dictionary.save()
            }
        default:
            return nil
        }
    }

    static func shoot(to path: String) {
        guard Motion.on, let scene = scene(Demo.scene) else {
            print("FILM FAILED: set DOTSPEAK_MOVES=1 and name a motion in DOTSPEAK_DEMO")
            exit(1)
        }
        // Everything settles first, so that only the one motion is in the pictures.
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.2) {
            scene.view.layoutSubtreeIfNeeded()
            var frames: [CGImage?] = Array(repeating: nil, count: scene.times.count)
            scene.act()
            CATransaction.flush()
            for (index, time) in scene.times.enumerated() {
                DispatchQueue.main.asyncAfter(deadline: .now() + Double(time) / 1000) {
                    frames[index] = frame(of: scene)
                    guard index == scene.times.count - 1 else { return }
                    let ok = write(frames.compactMap { $0 }, scale: scene.scale, to: path)
                    print(ok ? "FILM \(path)" : "FILM FAILED")
                    exit(ok ? 0 : 1)
                }
            }
        }
    }

    /// The view as it is seen at this very moment.
    static func frame(of scene: Scene) -> CGImage? {
        guard let layer = scene.view.layer else { return nil }
        let part = scene.part ?? scene.view.bounds
        return Dots.bitmap(size: part.size, scale: scene.scale) { context in
            context.setFillColor(RGB(0x5A5148).cg())
            context.fill(CGRect(origin: .zero, size: part.size))
            context.translateBy(x: -part.minX, y: -part.minY)
            (layer.presentation() ?? layer).render(in: context)
        }
    }

    /// The pictures one under the other, the first at the top.
    static func write(_ frames: [CGImage], scale: CGFloat, to path: String) -> Bool {
        guard let first = frames.first else { return false }
        let each = CGSize(width: CGFloat(first.width) / scale, height: CGFloat(first.height) / scale)
        let gap: CGFloat = 2
        let size = CGSize(width: each.width, height: (each.height + gap) * CGFloat(frames.count) - gap)
        guard let strip = Dots.bitmap(size: size, scale: scale, { context in
            for (index, frame) in frames.enumerated() {
                let rect = CGRect(x: 0, y: CGFloat(index) * (each.height + gap), width: each.width, height: each.height)
                context.saveGState()
                context.translateBy(x: rect.minX, y: rect.maxY)
                context.scaleBy(x: 1, y: -1)
                context.draw(frame, in: CGRect(origin: .zero, size: rect.size))
                context.restoreGState()
            }
        }) else { return false }
        return Capture.png(strip, scale: scale, to: path)
    }
}
