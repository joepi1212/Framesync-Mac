// FrameSync Output: capture one canvas display, show a crop of it on each output.
// Keeps content on the same source frame. Does NOT genlock the ports.
import Cocoa
import ScreenCaptureKit

struct Output: Codable { let display: UInt32; let x, y, w, h: Double }
struct Config: Codable { let source: UInt32; let fps: Int32; let outputs: [Output] }

func die(_ message: String) -> Never { fputs(message + "\n", stderr); exit(1) }
func screenID(_ s: NSScreen) -> UInt32 {
    (s.deviceDescription[NSDeviceDescriptionKey("NSScreenNumber")] as? NSNumber)?.uint32Value ?? 0
}
func pixels(_ id: UInt32) -> (w: Int, h: Int, hz: Double) {
    guard let m = CGDisplayCopyDisplayMode(id) else { return (0, 0, 0) }
    return (m.pixelWidth, m.pixelHeight, m.refreshRate)
}

final class App: NSObject, NSApplicationDelegate, SCStreamOutput, SCStreamDelegate {
    let config: Config
    var capture: SCStream?
    var windows: [NSWindow] = []
    var layers: [CALayer] = []
    var held: CVPixelBuffer?
    var virtual: CGVirtualDisplay?
    var item: NSStatusItem!
    init(_ c: Config) { config = c }

    func applicationDidFinishLaunching(_ n: Notification) {
        item = NSStatusBar.system.statusItem(withLength: NSStatusItem.variableLength)
        item.button?.title = "SYNC"
        let menu = NSMenu()
        menu.addItem(withTitle: "Quit FrameSync Output", action: #selector(NSApplication.terminate(_:)), keyEquivalent: "q")
        item.menu = menu
        Task { @MainActor in
            do { try await self.start() }
            catch { die("Could not start capture: \(error.localizedDescription)\nAllow Screen Recording for Terminal, then retry.") }
        }
    }

    @MainActor func start() async throws {
        var sourceID = config.source
        var size = (w: 0, h: 0)
        if sourceID == 0 {
            // Canvas just large enough to hold every crop.
            size = (Int(config.outputs.map { $0.x + $0.w }.max()!), Int(config.outputs.map { $0.y + $0.h }.max()!))
            sourceID = try await makeCanvas(size.w, size.h)
        } else {
            let p = pixels(sourceID)
            size = (p.w, p.h)
        }
        var found: SCDisplay?
        for _ in 0..<20 where found == nil {
            let content = try await SCShareableContent.excludingDesktopWindows(false, onScreenWindowsOnly: true)
            found = content.displays.first { $0.displayID == sourceID }
            if found == nil { try await Task.sleep(nanoseconds: 250_000_000) }
        }
        guard let source = found else { die("Source display not found.") }
        for o in config.outputs {
            guard o.x >= 0, o.y >= 0, o.w > 0, o.h > 0, o.x + o.w <= Double(size.w), o.y + o.h <= Double(size.h)
            else { die("Crop for display \(o.display) is outside the \(size.w)x\(size.h) source.") }
            guard let screen = NSScreen.screens.first(where: { screenID($0) == o.display }) else { die("Output \(o.display) not found.") }
            let window = NSWindow(contentRect: screen.frame, styleMask: .borderless, backing: .buffered, defer: false)
            window.level = NSWindow.Level(rawValue: Int(CGShieldingWindowLevel()))
            window.collectionBehavior = [.canJoinAllSpaces, .stationary]
            window.ignoresMouseEvents = true
            let view = NSView(frame: NSRect(origin: .zero, size: screen.frame.size))
            let layer = CALayer()
            layer.backgroundColor = NSColor.black.cgColor
            layer.contentsGravity = .resize
            // Config y counts down from the top; contentsRect on macOS counts up from the bottom.
            layer.contentsRect = CGRect(x: o.x / Double(size.w), y: 1 - (o.y + o.h) / Double(size.h),
                                        width: o.w / Double(size.w), height: o.h / Double(size.h))
            view.layer = layer
            view.wantsLayer = true
            window.contentView = view
            window.orderFrontRegardless()
            windows.append(window)
            layers.append(layer)
        }
        let sc = SCStreamConfiguration()
        sc.width = size.w
        sc.height = size.h
        sc.pixelFormat = kCVPixelFormatType_32BGRA
        sc.minimumFrameInterval = CMTime(value: 1, timescale: config.fps)
        sc.queueDepth = 5
        sc.showsCursor = false
        let s = SCStream(filter: SCContentFilter(display: source, excludingWindows: []), configuration: sc, delegate: self)
        try s.addStreamOutput(self, type: .screen, sampleHandlerQueue: .main)
        try await s.startCapture()
        capture = s
        // Watch for display changes only after our own canvas has settled.
        try await Task.sleep(nanoseconds: 2_000_000_000)
        NotificationCenter.default.addObserver(forName: NSApplication.didChangeScreenParametersNotification,
            object: nil, queue: .main) { _ in die("Displays changed. Restart FrameSync Output.") }
    }

    @MainActor func makeCanvas(_ w: Int, _ h: Int) async throws -> UInt32 {
        let d = CGVirtualDisplayDescriptor()
        d.queue = .main
        d.name = "FrameSync Canvas"
        d.maxPixelsWide = UInt32(w)
        d.maxPixelsHigh = UInt32(h)
        d.sizeInMillimeters = CGSize(width: Double(w) / 4, height: Double(h) / 4)
        d.vendorID = 0x4653
        d.productID = 1
        d.serialNum = 1
        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 0
        settings.modes = [CGVirtualDisplayMode(width: UInt(w), height: UInt(h), refreshRate: CGFloat(config.fps))]
        let display = CGVirtualDisplay(descriptor: d)
        guard display.applySettings(settings) else { die("macOS refused a \(w)x\(h) canvas.") }
        virtual = display
        try await Task.sleep(nanoseconds: 1_000_000_000)
        let actual = pixels(display.displayID)
        guard actual.w == w, actual.h == h else { die("Canvas came up as \(actual.w)x\(actual.h), wanted \(w)x\(h).") }
        print("Canvas ready: \(w)x\(h). Play your program full screen on FrameSync Canvas.")
        return display.displayID
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sb: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .screen,
              let info = (CMSampleBufferGetSampleAttachmentsArray(sb, createIfNecessary: false) as? [[SCStreamFrameInfo: Any]])?.first,
              let raw = info[.status] as? Int, SCFrameStatus(rawValue: raw) == .complete,
              let pb = sb.imageBuffer,
              let surface = CVPixelBufferGetIOSurface(pb)?.takeUnretainedValue() else { return }
        // One transaction: every layer gets the same source frame.
        CATransaction.begin()
        CATransaction.setDisableActions(true)
        for layer in layers { layer.contents = surface }
        CATransaction.commit()
        held = pb
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        DispatchQueue.main.async { self.item.button?.title = "SYNC !" }
        fputs("Capture stopped: \(error.localizedDescription)\n", stderr)
    }
}

let app = NSApplication.shared
let args = CommandLine.arguments
if args.count == 2 && args[1] == "--list" {
    for s in NSScreen.screens {
        let id = screenID(s), p = pixels(id)
        print("ID \(id)  \(p.w)x\(p.h) @ \(p.hz) Hz  \(s.localizedName)")
    }
    exit(0)
}
// Automatic setup: every external display except the main one, or the IDs given with --use.
func automatic(_ wanted: [UInt32]) -> Config {
    let screens = NSScreen.screens.filter {
        let id = screenID($0)
        return wanted.isEmpty ? id != CGMainDisplayID() && CGDisplayIsBuiltin(id) == 0 : wanted.contains(id)
    }.sorted { ($0.frame.minX, -$0.frame.maxY) < ($1.frame.minX, -$1.frame.maxY) }
    guard !screens.isEmpty, wanted.isEmpty || screens.count == Set(wanted).count
    else { die("Outputs not found. Connect them as extended displays and check --list.") }
    let sizes = screens.map { pixels(screenID($0)) }
    let tw = sizes.map { $0.w }.max()!, th = sizes.map { $0.h }.max()!
    let columns = Int(Double(screens.count).squareRoot().rounded(.up))
    let outputs = screens.enumerated().map { i, screen -> Output in
        let x = (i % columns) * tw, y = (i / columns) * th
        print("\(screen.localizedName): \(sizes[i].w)x\(sizes[i].h) at canvas \(x),\(y)")
        return Output(display: screenID(screen), x: Double(x), y: Double(y), w: Double(sizes[i].w), h: Double(sizes[i].h))
    }
    return Config(source: 0, fps: 60, outputs: outputs)
}
// Creates the canvas and exits. Needs no outputs; used by the automated build.
if args.count == 2 && args[1] == "--selftest" {
    Task { @MainActor in
        let test = App(Config(source: 0, fps: 60, outputs: []))
        do { _ = try await test.makeCanvas(7680, 2160); print("SELFTEST PASS"); exit(0) }
        catch { die("SELFTEST FAIL: \(error)") }
    }
    RunLoop.main.run()
}

let config: Config
if args.count == 1 {
    config = automatic([])
} else if args.count == 3 && args[1] == "--use" {
    config = automatic(args[2].split(separator: ",").compactMap { UInt32($0) })
} else {
    guard args.count == 2, let data = FileManager.default.contents(atPath: args[1]),
          let loaded = try? JSONDecoder().decode(Config.self, from: data) else { die("Usage: FrameSyncOut [--list | --use id,id,... | config.json]") }
    config = loaded
}
let ids = config.outputs.map { $0.display }
guard !ids.isEmpty, Set(ids).count == ids.count, !ids.contains(config.source), config.fps > 0
else { die("Outputs must be different, none of them the source, and fps above 0.") }
let delegate = App(config)
app.delegate = delegate
app.setActivationPolicy(.accessory)
app.run()
