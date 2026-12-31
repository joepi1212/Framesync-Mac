// Isolated wrapper around CGVirtualDisplay.
//
// WARNING: CGVirtualDisplay is an unpublished Apple interface. It is not part of
// the public CoreGraphics SDK and may break, change name, or disappear after a
// macOS update. FrameSync Output keeps every call to that interface in this
// file so a future replacement has a single place to land.
import Foundation
import CoreGraphics

final class VirtualCanvas {
    private let display: CGVirtualDisplay
    let displayID: UInt32
    let width: Int
    let height: Int
    let fps: Double

    private init(display: CGVirtualDisplay, displayID: UInt32, width: Int, height: Int, fps: Double) {
        self.display = display
        self.displayID = displayID
        self.width = width
        self.height = height
        self.fps = fps
    }

    static func create(width: Int, height: Int, fps: Double) throws -> VirtualCanvas {
        guard width > 0, height > 0, fps > 0 else {
            throw CanvasError.invalidSize
        }
        let descriptor = CGVirtualDisplayDescriptor()
        descriptor.queue = .main
        descriptor.name = "FrameSync Canvas"
        descriptor.maxPixelsWide = UInt32(width)
        descriptor.maxPixelsHigh = UInt32(height)
        descriptor.sizeInMillimeters = CGSize(width: Double(width) / 4, height: Double(height) / 4)
        descriptor.vendorID = 0x4653
        descriptor.productID = 1
        descriptor.serialNum = 1

        let settings = CGVirtualDisplaySettings()
        settings.hiDPI = 0
        settings.modes = [CGVirtualDisplayMode(width: UInt(width), height: UInt(height), refreshRate: CGFloat(fps))]

        guard let display = CGVirtualDisplay(descriptor: descriptor) else {
            throw CanvasError.refused("macOS refused to create a \(width)x\(height) virtual display (unsupported size or no active GUI session).")
        }
        // Swift maps the unpublished applySettings: selector to apply(_:).
        guard display.apply(settings), display.displayID != 0 else {
            throw CanvasError.refused("macOS refused mode \(width)x\(height) @ \(String(format: "%.3f", fps)) Hz on the virtual display.")
        }
        return VirtualCanvas(display: display, displayID: display.displayID, width: width, height: height, fps: fps)
    }

    enum CanvasError: LocalizedError {
        case invalidSize
        case refused(String)
        var errorDescription: String? {
            switch self {
            case .invalidSize: return "Canvas size and frame rate must be positive."
            case .refused(let message): return message
            }
        }
    }
}
