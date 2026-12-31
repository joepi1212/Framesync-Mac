// FrameSync Output: capture one canvas display and present a crop on each output.
// Each output presents on its own refresh. This keeps content on the same source
// frame. It does not genlock physical scanout across ports.
import Cocoa
import ScreenCaptureKit
import QuartzCore
import CoreVideo
import IOSurface

struct Output: Codable {
    let display: UInt32
    let x, y, w, h: Double
}

struct Config: Codable {
    let source: UInt32
    let fps: Double
    let outputs: [Output]
}

func die(_ message: String) -> Never { fputs(message + "\n", stderr); exit(1) }

func screenID(_ s: NSScreen) -> UInt32 {
    (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
}

func pixels(_ id: UInt32) -> (w: Int, h: Int, hz: Double) {
    guard let m = CGDisplayCopyDisplayMode(id) else { return (0, 0, 0) }
    return (m.pixelWidth, m.pixelHeight, m.refreshRate)
}

func knownRate(_ hz: Double) -> Bool { hz.isFinite && hz >= 1 && hz <= 1000 }

func ratesMatch(_ a: Double, _ b: Double) -> Bool { knownRate(a) && knownRate(b) && abs(a - b) <= 0.02 }

func derivedFPS(outputs: [Output], requested: Double) -> Double {
    if requested > 0 { return requested }
    let rates = outputs.map { pixels($0.display).hz }.filter(knownRate)
    guard let first = rates.first else { return 60 }
    if rates.dropFirst().allSatisfy({ ratesMatch($0, first) }) { return first }
    fputs("Warning: outputs report mixed refresh rates (\(rates.map { String(format: "%.3f", $0) }.joined(separator: ", ")) Hz). Using \(String(format: "%.3f", first)) Hz for the canvas. Match rates with FrameSync first.\n", stderr)
    return first
}

func frameInterval(_ fps: Double) -> CMTime {
    CMTime(seconds: 1.0 / max(fps, 1), preferredTimescale: 60_000)
}

final class OutputSurface {
    let crop: Output
    let window: NSWindow
    let layer: CALayer
    var displayLink: AnyObject?
    var cvLink: CVDisplayLink?
    var presentedFrames: UInt64 = 0
    var lastPresentedHostTime: CFTimeInterval = 0
    var lastSourceFrame: UInt64 = 0

    init(crop: Output, window: NSWindow, layer: CALayer) {
        self.crop = crop
        self.window = window
        self.layer = layer
    }
}

@available(macOS 12.3, *)
final class App: NSObject, NSApplicationDelegate, SCStreamOutput, SCStreamDelegate, NSMenuDelegate {
    var config: Config
    var capture: SCStream?
    var surfaces: [OutputSurface] = []
    var held: CVPixelBuffer?
    var latestSurface: IOSurfaceRef?
    var canvas: VirtualCanvas?
    var item: NSStatusItem!
    var statusMenuItem: NSMenuItem!
    var canvasSize = (w: 0, h: 0)
    var sourceID: UInt32 = 0
    var framesDelivered: UInt64 = 0
    var captureStopped = false
    var screenObserver: NSObjectProtocol?
    var keyMonitor: Any?
    var globalKeyMonitor: Any?
    var rebuilding = false
    var ignoreScreenChangesUntil = Date.distantPast
    var started = false

    init(_ c: Config) { config = c }

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "SYNC"
        let menu = NSMenu()
        menu.delegate = self
        statusMenuItem = NSMenuItem(title: "Starting…", action: nil, keyEquivalent: "")
        statusMenuItem.isEnabled = false
        menu.addItem(statusMenuItem)
        menu.addItem(NSMenuItem.separator())
        menu.addItem(withTitle: "Quit FrameSync Output", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        installQuitShortcuts()
        Task { @MainActor in
            do { try await self.start() }
            catch {
                self.shutdown()
                die("Could not start capture: \(error.localizedDescription)\nAllow Screen Recording for FrameSync Output, then retry.")
            }
        }
    }

    func applicationWillTerminate(_ n: Notification) {
        shutdown()
    }

    func menuNeedsUpdate(_ menu: NSMenu) {
        let state = captureStopped ? "Capture stopped" : (capture == nil ? "Starting…" : "Running")
        var lines = ["\(state) • \(canvasSize.w)x\(canvasSize.h) @ \(String(format: "%.3f", config.fps)) fps • \(framesDelivered) captured"]
        for surface in surfaces {
            lines.append("ID \(surface.crop.display): presented \(surface.presentedFrames)  src \(surface.lastSourceFrame)")
        }
        statusMenuItem.title = lines.joined(separator: "  |  ")
    }

    func installQuitShortcuts() {
        let handler: (NSEvent) -> NSEvent? = { event in
            let escape = event.keyCode == 53
            let cmdQ = event.modifierFlags.contains(.command) && event.charactersIgnoringModifiers == "q"
            let panic = event.modifierFlags.contains(.command)
                && event.modifierFlags.contains(.option)
                && event.modifierFlags.contains(.control)
                && event.charactersIgnoringModifiers == "q"
            if escape || cmdQ || panic {
                NSApp.terminate(nil)
                return nil
            }
            return event
        }
        keyMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown, handler: handler)
        globalKeyMonitor = NSEvent.addGlobalMonitorForEvents(matching: .keyDown) { event in
            _ = handler(event)
        }
    }

    @MainActor func shutdown() {
        if let obs = screenObserver {
            NotificationCenter.default.removeObserver(obs)
            screenObserver = nil
        }
        if let keyMonitor { NSEvent.removeMonitor(keyMonitor) }
        if let globalKeyMonitor { NSEvent.removeMonitor(globalKeyMonitor) }
        keyMonitor = nil
        globalKeyMonitor = nil
        stopPresentation()
        let stream = capture
        capture = nil
        if let stream { Task { try? await stream.stopCapture() } }
        for surface in surfaces {
            surface.window.orderOut(nil)
            surface.window.close()
        }
        surfaces.removeAll()
        held = nil
        latestSurface = nil
        canvas = nil
    }

    @MainActor func start() async throws {
        var canvasID = config.source
        var size = (w: 0, h: 0)
        if canvasID == 0 {
            size = (
                Int(ceil(config.outputs.map { $0.x + $0.w }.max() ?? 0)),
                Int(ceil(config.outputs.map { $0.y + $0.h }.max() ?? 0))
            )
            guard size.w > 0, size.h > 0 else { die("Invalid canvas dimensions.") }
            canvasID = try await makeCanvas(size.w, size.h)
        } else {
            let p = pixels(canvasID)
            guard p.w > 0, p.h > 0 else { die("Source display \(canvasID) not active.") }
            size = (p.w, p.h)
        }
        sourceID = canvasID
        canvasSize = size
        try await buildOutputs(size: size)
        try await startCapture(size: size)
        started = true
        ignoreScreenChangesUntil = Date().addingTimeInterval(2)
        screenObserver = NotificationCenter.default.addObserver(
            forName: NSApplication.didChangeScreenParametersNotification,
            object: nil,
            queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.handleScreenChange() }
        }
    }

    @MainActor func handleScreenChange() {
        guard started, !rebuilding, Date() >= ignoreScreenChangesUntil else { return }
        rebuilding = true
        Task { @MainActor in
            defer { self.rebuilding = false }
            do {
                try await self.rebuildAfterDisplayChange()
            } catch {
                fputs("Display change rebuild failed: \(error.localizedDescription)\n", stderr)
                self.item.button?.title = "SYNC !"
            }
        }
    }

    @MainActor func rebuildAfterDisplayChange() async throws {
        ignoreScreenChangesUntil = Date().addingTimeInterval(2)
        if config.source == 0 {
            let stillThere = NSScreen.screens.contains { screenID($0) == sourceID }
            if !stillThere {
                canvas = nil
                sourceID = try await makeCanvas(canvasSize.w, canvasSize.h)
            }
        } else {
            let p = pixels(config.source)
            guard p.w > 0, p.h > 0 else {
                fputs("Source display \(config.source) disappeared. Waiting for it to return.\n", stderr)
                item.button?.title = "SYNC !"
                return
            }
            canvasSize = (p.w, p.h)
            sourceID = config.source
        }
        stopPresentation()
        if let stream = capture {
            capture = nil
            try? await stream.stopCapture()
        }
        for surface in surfaces {
            surface.window.orderOut(nil)
            surface.window.close()
        }
        surfaces.removeAll()
        try await buildOutputs(size: canvasSize)
        try await startCapture(size: canvasSize)
        item.button?.title = "SYNC"
        print("Rebuilt output windows after a display change.")
    }

    @MainActor func buildOutputs(size: (w: Int, h: Int)) async throws {
        var rates: [Double] = []
        for crop in config.outputs {
            guard crop.x >= 0, crop.y >= 0, crop.w > 0, crop.h > 0,
                  crop.x + crop.w <= Double(size.w), crop.y + crop.h <= Double(size.h)
            else { die("Crop for display \(crop.display) is outside the \(size.w)x\(size.h) source.") }
            guard let screen = NSScreen.screens.first(where: { screenID($0) == crop.display }) else {
                fputs("Output \(crop.display) not found after the display change; skipping it.\n", stderr)
                continue
            }
            let mode = pixels(crop.display)
            if mode.hz > 0 { rates.append(mode.hz) }
            if Int(crop.w) != mode.w || Int(crop.h) != mode.h {
                fputs("Warning: crop for display \(crop.display) is \(Int(crop.w))x\(Int(crop.h)) but the mode is \(mode.w)x\(mode.h) pixels.\n", stderr)
            }

            let scale = max(screen.backingScaleFactor, 1)
            let frame: NSRect
            if Int(crop.w) == mode.w && Int(crop.h) == mode.h {
                frame = screen.frame
            } else {
                let pointW = CGFloat(crop.w) / scale
                let pointH = CGFloat(crop.h) / scale
                frame = NSRect(x: screen.frame.minX, y: screen.frame.maxY - pointH, width: pointW, height: pointH)
            }

            let window = NSWindow(contentRect: frame, styleMask: .borderless, backing: .buffered, defer: false)
            // Overlay sits above normal windows and below the menu bar, so SYNC stays reachable.
            window.level = NSWindow.Level(rawValue: Int(CGWindowLevelForKey(.overlayWindow)))
            window.collectionBehavior = [.canJoinAllSpaces, .stationary, .fullScreenAuxiliary]
            window.ignoresMouseEvents = true
            window.isOpaque = true
            window.backgroundColor = .black
            window.hasShadow = false
            window.isReleasedWhenClosed = false
            window.setFrame(frame, display: true)

            let view = NSView(frame: NSRect(origin: .zero, size: frame.size))
            view.wantsLayer = true
            let layer = CALayer()
            layer.frame = view.bounds
            layer.autoresizingMask = [.layerWidthSizable, .layerHeightSizable]
            layer.backgroundColor = NSColor.black.cgColor
            layer.contentsGravity = .resize
            layer.contentsScale = scale
            layer.magnificationFilter = .nearest
            layer.minificationFilter = .nearest
            // Config y counts down from the top; contentsRect on macOS counts up from the bottom.
            layer.contentsRect = CGRect(
                x: crop.x / Double(size.w),
                y: 1 - (crop.y + crop.h) / Double(size.h),
                width: crop.w / Double(size.w),
                height: crop.h / Double(size.h)
            )
            view.layer = layer
            window.contentView = view
            window.orderFrontRegardless()
            let surface = OutputSurface(crop: crop, window: window, layer: layer)
            startPresentation(surface, screen: screen)
            surfaces.append(surface)
        }
        guard !surfaces.isEmpty else { die("No output windows could be created.") }
        if let firstHz = rates.first, rates.contains(where: { !ratesMatch($0, firstHz) }) {
            fputs("Warning: outputs have different refresh rates (\(rates.map { String(format: "%.3f", $0) }.joined(separator: ", ")) Hz). Match rates with FrameSync first.\n", stderr)
        }
    }

    @MainActor func startPresentation(_ surface: OutputSurface, screen: NSScreen) {
        if #available(macOS 14.0, *) {
            let link = screen.displayLink(target: self, selector: #selector(presentTick(_:)))
            link.add(to: .main, forMode: .common)
            surface.displayLink = link
            return
        }
        var link: CVDisplayLink?
        guard CVDisplayLinkCreateWithCGDisplay(surface.crop.display, &link) == kCVReturnSuccess, let link else {
            fputs("Could not create a display link for output \(surface.crop.display); presenting on capture delivery.\n", stderr)
            return
        }
        let displayID = surface.crop.display
        CVDisplayLinkSetOutputHandler(link) { [weak self] _, _, out, _, _ in
            let stamp = CVTimeStampFlags(rawValue: out.pointee.flags).contains(.hostTimeValid)
                ? Double(out.pointee.hostTime) / CVGetHostClockFrequency()
                : CACurrentMediaTime()
            DispatchQueue.main.async { self?.present(displayID: displayID, timestamp: stamp) }
            return kCVReturnSuccess
        }
        if CVDisplayLinkStart(link) == kCVReturnSuccess {
            surface.cvLink = link
        }
    }

    @MainActor @objc func presentTick(_ link: AnyObject) {
        guard #available(macOS 14.0, *), let cadence = link as? CADisplayLink else { return }
        let stamp = cadence.targetTimestamp > 0 ? cadence.targetTimestamp : cadence.timestamp
        guard let surface = surfaces.first(where: { ($0.displayLink as AnyObject?) === cadence }) else { return }
        present(displayID: surface.crop.display, timestamp: stamp)
    }

    @MainActor func present(displayID: UInt32, timestamp: CFTimeInterval) {
        guard let surface = surfaces.first(where: { $0.crop.display == displayID }),
              let ioSurface = latestSurface else { return }
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        surface.layer.contents = ioSurface
        CATransaction.commit()
        surface.presentedFrames &+= 1
        surface.lastPresentedHostTime = timestamp
        surface.lastSourceFrame = framesDelivered
    }

    @MainActor func stopPresentation() {
        for surface in surfaces {
            if #available(macOS 14.0, *) {
                (surface.displayLink as? CADisplayLink)?.invalidate()
            }
            surface.displayLink = nil
            if let link = surface.cvLink {
                CVDisplayLinkStop(link)
                surface.cvLink = nil
            }
        }
    }

    @MainActor func startCapture(size: (w: Int, h: Int)) async throws {
        var found: SCDisplay?
        var ownSCWindows: [SCWindow] = []
        let ownIDs = Set(surfaces.map { CGWindowID($0.window.windowNumber) })
        for _ in 0..<30 where found == nil {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: false)
            found = content.displays.first { $0.displayID == sourceID }
            if found != nil {
                ownSCWindows = content.windows.filter { ownIDs.contains($0.windowID) }
            } else {
                try await Task.sleep(nanoseconds: 100_000_000)
            }
        }
        guard let source = found else { die("Source display \(sourceID) not found in ScreenCaptureKit.") }

        let sc = SCStreamConfiguration()
        sc.width = size.w
        sc.height = size.h
        sc.pixelFormat = kCVPixelFormatType_32BGRA
        sc.minimumFrameInterval = frameInterval(config.fps)
        sc.queueDepth = 5
        sc.showsCursor = false

        let filter = SCContentFilter(display: source, excludingWindows: ownSCWindows)
        let stream = SCStream(filter: filter, configuration: sc, delegate: self)
        try stream.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        try await stream.startCapture()
        capture = stream
        captureStopped = false
    }

    @MainActor func makeCanvas(_ w: Int, _ h: Int) async throws -> UInt32 {
        let created = try VirtualCanvas.create(width: w, height: h, fps: config.fps)
        canvas = created
        var actual = pixels(created.displayID)
        for _ in 0..<30 where actual.w != w || actual.h != h {
            try await Task.sleep(nanoseconds: 100_000_000)
            actual = pixels(created.displayID)
        }
        guard actual.w == w, actual.h == h else {
            die("Canvas came up as \(actual.w)x\(actual.h), wanted \(w)x\(h).")
        }
        print("Canvas ready: \(w)x\(h) @ \(String(format: "%.3f", config.fps)) Hz (ID \(created.displayID)). Play your program full screen on FrameSync Canvas.")
        return created.displayID
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = sb.imageBuffer,
              let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }
        held = pb
        latestSurface = surface
        framesDelivered &+= 1
        // Fallback for outputs that could not start a display link: present immediately.
        if surfaces.contains(where: { $0.displayLink == nil && $0.cvLink == nil }) {
            CATransaction.begin()
            CATransaction.setDisableActions(true)
            for output in surfaces where output.displayLink == nil && output.cvLink == nil {
                output.layer.contents = surface
                output.presentedFrames &+= 1
                output.lastSourceFrame = framesDelivered
            }
            CATransaction.commit()
        }
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async {
            self.captureStopped = true
            self.item.button?.title = "SYNC !"
        }
        fputs("Capture stopped: \(error.localizedDescription)\n", stderr)
    }
}

func usage() -> Never {
    die("""
    Usage: FrameSyncOut [--list | --selftest | --use id,id,... | --layout id:x,y,w,h[;...] | --row | config.json]
      --list                 show display IDs, pixel size and refresh
      --use 3,4              automatic grid for these displays
      --layout 2:0,0,1920,1080;3:1920,0,1920,1080
                             explicit pixel crops
      --row                  automatic left-to-right strip instead of a grid
      --fps 59.94            override the canvas rate (otherwise taken from the outputs)
      config.json            explicit source, fps and crops
    """)
}

func parseLayout(_ text: String) -> [Output] {
    var outputs: [Output] = []
    for part in text.split(separator: ";", omittingEmptySubsequences: false) {
        let halves = part.split(separator: ":", maxSplits: 1).map(String.init)
        guard halves.count == 2, let id = UInt32(halves[0]), id > 0 else { die("Invalid --layout entry '\(part)'.") }
        let nums = halves[1].split(separator: ",").compactMap { Double($0) }
        guard nums.count == 4 else { die("Layout for display \(id) needs x,y,w,h.") }
        outputs.append(Output(display: id, x: nums[0], y: nums[1], w: nums[2], h: nums[3]))
    }
    guard !outputs.isEmpty else { die(" --layout needs at least one crop.") }
    return outputs
}

func automatic(_ wanted: [UInt32], row: Bool, fpsOverride: Double) -> Config {
    let screens = NSScreen.screens.filter {
        let id = screenID($0)
        return wanted.isEmpty ? id != CGMainDisplayID() && CGDisplayIsBuiltin(id) == 0 : wanted.contains(id)
    }.sorted { ($0.frame.minX, -$0.frame.maxY) < ($1.frame.minX, -$1.frame.maxY) }
    guard !screens.isEmpty, wanted.isEmpty || screens.count == Set(wanted).count
    else { die("Outputs not found. Connect them as extended displays and check --list.") }
    let sizes = screens.map { pixels(screenID($0)) }
    guard let tw = sizes.map({ $0.w }).max(), let th = sizes.map({ $0.h }).max(), tw > 0, th > 0
    else { die("Could not read output display dimensions.") }
    let columns = row ? screens.count : Int(Double(screens.count).squareRoot().rounded(.up))
    let outputs = screens.enumerated().map { i, screen -> Output in
        let x = (i % columns) * tw, y = (i / columns) * th
        print("\(screen.localizedName): \(sizes[i].w)x\(sizes[i].h) @ \(String(format: "%.3f", sizes[i].hz)) Hz at canvas \(x),\(y)")
        return Output(display: screenID(screen), x: Double(x), y: Double(y), w: Double(sizes[i].w), h: Double(sizes[i].h))
    }
    return Config(source: 0, fps: derivedFPS(outputs: outputs, requested: fpsOverride), outputs: outputs)
}

func parseArgs(_ args: [String]) -> Config {
    var fpsOverride = 0.0
    var row = false
    var rest: [String] = []
    var i = 1
    while i < args.count {
        let arg = args[i]
        if arg == "--fps" {
            guard i + 1 < args.count, let value = Double(args[i + 1]), value > 0 else { die("--fps needs a positive number such as 59.94.") }
            fpsOverride = value
            i += 2
            continue
        }
        if arg == "--row" { row = true; i += 1; continue }
        rest.append(arg)
        i += 1
    }
    if rest.isEmpty { return automatic([], row: row, fpsOverride: fpsOverride) }
    if rest.count == 2 && rest[0] == "--use" {
        let tokens = rest[1].split(separator: ",", omittingEmptySubsequences: false)
        var wanted: [UInt32] = []
        for tok in tokens {
            guard let v = UInt32(tok), v > 0 else { die("Invalid display ID '\(tok)' in --use.") }
            wanted.append(v)
        }
        guard Set(wanted).count == wanted.count else { die("Duplicate display IDs in --use.") }
        return automatic(wanted, row: row, fpsOverride: fpsOverride)
    }
    if rest.count == 2 && rest[0] == "--layout" {
        let outputs = parseLayout(rest[1])
        return Config(source: 0, fps: derivedFPS(outputs: outputs, requested: fpsOverride), outputs: outputs)
    }
    if rest.count == 1 {
        guard let data = FileManager.default.contents(atPath: rest[0]),
              let loaded = try? JSONDecoder().decode(Config.self, from: data)
        else { usage() }
        let fps = fpsOverride > 0 ? fpsOverride : (loaded.fps > 0 ? loaded.fps : derivedFPS(outputs: loaded.outputs, requested: 0))
        return Config(source: loaded.source, fps: fps, outputs: loaded.outputs)
    }
    usage()
}

guard #available(macOS 12.3, *) else {
    die("FrameSyncOut requires macOS 12.3 or later.")
}

let app = NSApplication.shared
let args = CommandLine.arguments
if args.contains("--help") || args.contains("-h") { usage() }
if args.count == 2 && args[1] == "--list" {
    for s in NSScreen.screens {
        let id = screenID(s), p = pixels(id)
        print("ID \(id)  \(p.w)x\(p.h) @ \(String(format: "%.3f", p.hz)) Hz  scale \(s.backingScaleFactor)  \(s.localizedName)")
    }
    exit(0)
}

if args.count == 2 && args[1] == "--selftest" {
    app.setActivationPolicy(.prohibited)
    Task { @MainActor in
        do {
            let canvas = try VirtualCanvas.create(width: 7680, height: 2160, fps: 60)
            var actual = pixels(canvas.displayID)
            for _ in 0..<30 where actual.w != 7680 || actual.h != 2160 {
                try await Task.sleep(nanoseconds: 100_000_000)
                actual = pixels(canvas.displayID)
            }
            guard actual.w == 7680, actual.h == 2160 else { die("SELFTEST FAIL: canvas came up as \(actual.w)x\(actual.h).") }
            print("SELFTEST PASS")
            exit(0)
        } catch { die("SELFTEST FAIL: \(error)") }
    }
    RunLoop.main.run()
}

let config = parseArgs(args)
let ids = config.outputs.map { $0.display }
guard !ids.isEmpty, Set(ids).count == ids.count, !ids.contains(config.source), config.fps > 0
else { die("Outputs must be different, none of them the source, and fps above 0.") }

let delegate = App(config)
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
