import AppKit
import Foundation

// MARK: - Bounded Retina Icon Bitmap Cache (@MainActor, Swift 6 Strict Concurrency)

@MainActor
enum IconCache {
    private static let cache: NSCache<NSString, NSImage> = {
        let storage = NSCache<NSString, NSImage>()
        storage.countLimit = 256
        storage.totalCostLimit = 16 * 1024 * 1024
        return storage
    }()

    /// Returns a cached, single-representation downscaled bitmap icon for `path` at `size × size` points.
    /// Avoids retaining multi-rep 1024×1024 `NSWorkspace` icons during fast scrolling.
    static func icon(forPath path: String, size: CGFloat = 48) -> NSImage {
        let clampedSize = max(16, size)
        let key = "\(path)#\(Int(clampedSize.rounded()))" as NSString
        if let cached = cache.object(forKey: key) {
            return cached
        }

        let rawIcon = NSWorkspace.shared.icon(forFile: path)
        let (rendered, byteCost) = rasterizeDownscaled(rawIcon, pointSize: clampedSize)
        cache.setObject(rendered, forKey: key, cost: byteCost)
        return rendered
    }

    static func clear() {
        cache.removeAllObjects()
    }

    private static func rasterizeDownscaled(_ source: NSImage, pointSize: CGFloat) -> (NSImage, Int) {
        let scale = max(1.0, min(3.0, NSScreen.main?.backingScaleFactor ?? 2.0))
        let pixelDim = max(16, Int((pointSize * scale).rounded()))
        let targetSize = NSSize(width: pointSize, height: pointSize)
        let targetRect = NSRect(origin: .zero, size: targetSize)
        let byteCost = pixelDim * pixelDim * 4

        guard let rep = NSBitmapImageRep(
            bitmapDataPlanes: nil,
            pixelsWide: pixelDim,
            pixelsHigh: pixelDim,
            bitsPerSample: 8,
            samplesPerPixel: 4,
            hasAlpha: true,
            isPlanar: false,
            colorSpaceName: .deviceRGB,
            bytesPerRow: 0,
            bitsPerPixel: 0
        ) else {
            let fallback = NSImage(size: targetSize)
            fallback.lockFocus()
            NSGraphicsContext.current?.imageInterpolation = .high
            source.draw(in: targetRect, from: .zero, operation: .sourceOver, fraction: 1.0)
            fallback.unlockFocus()
            return (fallback, byteCost)
        }

        rep.size = targetSize
        NSGraphicsContext.saveGraphicsState()
        if let ctx = NSGraphicsContext(bitmapImageRep: rep) {
            NSGraphicsContext.current = ctx
            ctx.imageInterpolation = .high
            NSColor.clear.set()
            targetRect.fill()
            source.draw(in: targetRect, from: .zero, operation: .sourceOver, fraction: 1.0)
        }
        NSGraphicsContext.restoreGraphicsState()

        let image = NSImage(size: targetSize)
        image.addRepresentation(rep)
        return (image, byteCost)
    }
}
