import AppKit
import CoreGraphics
import Darwin
import ImageIO

/// Bounded icon bitmaps for palette rows.
///
/// App icons are drawn into an owned 64×64 px buffer before they enter the
/// cache, so a 1024×1024 workspace representation is never retained. Clipboard
/// thumbnails live in a second cache and are dropped when the palette hides.
@MainActor
final class IconCache {
    static let shared = IconCache()

    private static let appIconPixelSize = 64
    private static let appIconByteCost = 64 * 64 * 4
    private static let thumbnailMaxPixelSize = 160
    /// Bounded hot set prewarmed off-main (covers ~4 full browse-all viewports +
    /// frequent apps without decoding CoreSVG `.icon` bundles for 80+ idle utilities).
    static let prewarmCap = 32

    private let icons: NSCache<NSString, NSImage>
    private let thumbnails: NSCache<NSString, NSImage>
    private let glyphTiles: NSCache<NSString, NSImage>
    private var cachedPlaceholder: NSImage?
    private var cachedEmpty: NSImage?
    private var hotAppPaths: Set<String> = []
    private var extraLoadedAppPaths: Set<String> = []
    private var inFlightAppPaths: Set<String> = []

    /// Fired on `@MainActor` when an on-demand off-main app icon decode completes.
    var onAppIconLoaded: (@MainActor (String) -> Void)?

    init() {
        let icons = NSCache<NSString, NSImage>()
        icons.totalCostLimit = 2 * 1024 * 1024
        icons.name = "Jump.IconCache.Apps"
        self.icons = icons

        let thumbnails = NSCache<NSString, NSImage>()
        thumbnails.totalCostLimit = 2 * 1024 * 1024
        thumbnails.name = "Jump.IconCache.Thumbnails"
        self.thumbnails = thumbnails

        let glyphTiles = NSCache<NSString, NSImage>()
        glyphTiles.totalCostLimit = 512 * 1024
        glyphTiles.name = "Jump.IconCache.GlyphTiles"
        self.glyphTiles = glyphTiles
    }

    var emptyImage: NSImage {
        if let cachedEmpty { return cachedEmpty }
        let image = NSImage(size: NSSize(width: 1, height: 1))
        image.cacheMode = .never
        cachedEmpty = image
        return image
    }

    /// Cached 2× Retina glyph tile so Liquid Glass pills render
    /// app icons and SF Symbols through one unconditional `Image(nsImage:)` path
    /// without SwiftUI `_ConditionalContent` swaps or `RBSymbolAnimator` overhead.
    func glyphTile(symbol: String, size: CGFloat, dark: Bool, tint: NSColor? = nil) -> NSImage {
        var resolvedTint: NSColor?
        if let tint {
            NSAppearance(named: dark ? .darkAqua : .aqua)?.performAsCurrentDrawingAppearance {
                resolvedTint = tint.usingColorSpace(.sRGB)
            }
        }
        let roundedSize = Int(size.rounded())
        let key = "\(symbol)|\(roundedSize)|\(dark ? 1 : 0)|\(resolvedTint?.description ?? "neutral")" as NSString
        if let cached = glyphTiles.object(forKey: key) {
            return cached
        }
        let pixelSize = max(roundedSize * 2, 2)
        guard let cgImage = Self.renderCGImage(pixelSize: pixelSize, pointSize: size, draw: {
            let bounds = NSRect(x: 0, y: 0, width: size, height: size)
            let radius = size * 0.28
            let fillPath = NSBezierPath(roundedRect: bounds, xRadius: radius, yRadius: radius)
            let neutralFill = dark ? NSColor.white.withAlphaComponent(0.14) : NSColor.black.withAlphaComponent(0.08)
            (resolvedTint?.withAlphaComponent(dark ? 0.26 : 0.15) ?? neutralFill).setFill()
            fillPath.fill()

            let strokeRect = bounds.insetBy(dx: 0.25, dy: 0.25)
            let strokePath = NSBezierPath(roundedRect: strokeRect, xRadius: max(0, radius - 0.25), yRadius: max(0, radius - 0.25))
            strokePath.lineWidth = 0.5
            (resolvedTint?.withAlphaComponent(0.22) ?? NSColor.white.withAlphaComponent(dark ? 0.18 : 0.60)).setStroke()
            strokePath.stroke()

            let neutralGlyph = dark ? NSColor.white.withAlphaComponent(0.55) : NSColor.black.withAlphaComponent(0.50)
            let config = NSImage.SymbolConfiguration(pointSize: size * 0.5, weight: .semibold)
                .applying(NSImage.SymbolConfiguration(paletteColors: [resolvedTint ?? neutralGlyph]))
            if let symbolImage = NSImage(systemSymbolName: symbol, accessibilityDescription: nil)?
                .withSymbolConfiguration(config)
            {
                let symbolSize = symbolImage.size
                let drawRect = NSRect(
                    x: ((size - symbolSize.width) / 2).rounded(.toNearestOrEven),
                    y: ((size - symbolSize.height) / 2).rounded(.toNearestOrEven),
                    width: symbolSize.width,
                    height: symbolSize.height
                )
                symbolImage.draw(in: drawRect, from: .zero, operation: .sourceOver, fraction: 1)
            }
        }) else {
            return emptyImage
        }
        let raster = Self.detachedImage(cgImage)
        glyphTiles.setObject(raster, forKey: key, cost: pixelSize * pixelSize * 4)
        return raster
    }

    func icon(forAppBundlePath path: String, allowAsync: Bool = false) -> NSImage {
        let key = path as NSString
        if let cached = icons.object(forKey: key) {
            return cached
        }
        // Offscreen QA snapshots and callers without async refresh hooks decode synchronously
        // inside a tight autoreleasepool so 1024px NSWorkspace reps are reclaimed immediately.
        if !allowAsync || PaletteTheme.approximatesGlassForSnapshots {
            let raster: NSImage? = autoreleasepool {
                let source = NSWorkspace.shared.icon(forFile: path)
                return Self.ownedRaster(of: source, pixelSize: Self.appIconPixelSize)
            }
            guard let raster else {
                return placeholderIcon()
            }
            icons.setObject(raster, forKey: key, cost: Self.appIconByteCost)
            if !hotAppPaths.contains(path) {
                extraLoadedAppPaths.insert(path)
            }
            return raster
        }
        // Interactive Liquid Glass path: never block @MainActor decoding `.icns`/`.icon` from disk.
        scheduleAsyncIconDecode(for: path)
        return placeholderIcon()
    }

    private func scheduleAsyncIconDecode(for path: String) {
        guard inFlightAppPaths.insert(path).inserted else { return }
        let pixelSize = Self.appIconPixelSize
        let cost = Self.appIconByteCost
        Task.detached(priority: .userInitiated) { [weak self] in
            let cg: CGImage? = autoreleasepool {
                let source = NSWorkspace.shared.icon(forFile: path)
                return Self.ownedCGImage(of: source, pixelSize: pixelSize)
            }
            await MainActor.run { [weak self] in
                guard let self else { return }
                self.inFlightAppPaths.remove(path)
                guard let cg else { return }
                self.icons.setObject(Self.detachedImage(cg), forKey: path as NSString, cost: cost)
                if !self.hotAppPaths.contains(path) {
                    self.extraLoadedAppPaths.insert(path)
                }
                self.onAppIconLoaded?(path)
            }
        }
    }

    private var prewarmTask: Task<Void, Never>?

    /// Rasterizes the top user-visible app icons off-main so the very first
    /// keystroke never blocks `@MainActor` decoding `.icns`/`.icon` files from disk.
    func prewarm(appBundlePaths paths: [String]) {
        prewarmTask?.cancel()
        let hot = Array(paths.prefix(Self.prewarmCap))
        hotAppPaths = Set(hot)
        let missing = hot.filter { icons.object(forKey: $0 as NSString) == nil }
        guard !missing.isEmpty else { return }

        let pixelSize = Self.appIconPixelSize
        let cost = Self.appIconByteCost
        prewarmTask = Task.detached(priority: .utility) { [weak self] in
            var batch: [(String, CGImage)] = []
            batch.reserveCapacity(8)
            for path in missing {
                if Task.isCancelled { return }
                let cg: CGImage? = autoreleasepool {
                    let source = NSWorkspace.shared.icon(forFile: path)
                    return Self.ownedCGImage(of: source, pixelSize: pixelSize)
                }
                if let cg {
                    batch.append((path, cg))
                }
                if batch.count >= 8 {
                    let flush = batch
                    batch.removeAll(keepingCapacity: true)
                    await MainActor.run { [weak self] in
                        guard let self else { return }
                        for (p, cg) in flush {
                            self.icons.setObject(Self.detachedImage(cg), forKey: p as NSString, cost: cost)
                        }
                    }
                }
            }
            if !batch.isEmpty, !Task.isCancelled {
                let flush = batch
                await MainActor.run { [weak self] in
                    guard let self else { return }
                    for (p, cg) in flush {
                        self.icons.setObject(Self.detachedImage(cg), forKey: p as NSString, cost: cost)
                    }
                }
            }
            malloc_zone_pressure_relief(nil, 0)
        }
    }

    func thumbnail(for id: UUID, pngDataProvider: () -> Data?) -> NSImage? {
        let key = id.uuidString as NSString
        if let cached = thumbnails.object(forKey: key) {
            return cached
        }
        guard let data = pngDataProvider(), !data.isEmpty else { return nil }
        guard let created = Self.downscaledThumbnail(pngData: data, maxPixelSize: Self.thumbnailMaxPixelSize) else {
            return nil
        }
        thumbnails.setObject(created.image, forKey: key, cost: created.cost)
        return created.image
    }

    func purgeTransientThumbnails() {
        thumbnails.removeAllObjects()
    }

    /// Drops transient clipboard thumbnails, glyph tile rasters, and any app icons
    /// decoded outside the bounded hot set when the palette hides.
    func purgeTransientCachesOnHide() {
        thumbnails.removeAllObjects()
        glyphTiles.removeAllObjects()
        if !extraLoadedAppPaths.isEmpty {
            for path in extraLoadedAppPaths {
                icons.removeObject(forKey: path as NSString)
            }
            extraLoadedAppPaths.removeAll(keepingCapacity: false)
        }
    }

    nonisolated private static func ownedCGImage(of source: NSImage, pixelSize: Int) -> CGImage? {
        let pointSize = CGFloat(pixelSize) / 2
        return renderCGImage(pixelSize: pixelSize, pointSize: pointSize) {
            let hints: [NSImageRep.HintKey: Any] = [
                .interpolation: NSNumber(value: NSImageInterpolation.high.rawValue)
            ]
            source.draw(
                in: NSRect(x: 0, y: 0, width: pointSize, height: pointSize),
                from: .zero,
                operation: .sourceOver,
                fraction: 1,
                respectFlipped: true,
                hints: hints
            )
        }
    }

    /// Draws directly into a caller-owned `NSMutableData` pixel buffer and wraps
    /// it in a `CGImage` via `CGDataProvider` — avoids both `NSBitmapImageRep.cgImage`
    /// (96 KB `vm_allocate` slabs) and `CGContext.makeImage()` (`create_protected_copy`
    /// 32 KB `mmap` regions per 64×64 icon).
    nonisolated private static func renderCGImage(
        pixelSize: Int,
        pointSize: CGFloat,
        draw: () -> Void
    ) -> CGImage? {
        guard pixelSize > 0, pointSize > 0 else { return nil }
        let bytesPerRow = pixelSize * 4
        let byteCount = bytesPerRow * pixelSize
        guard let mutableData = NSMutableData(length: byteCount) else { return nil }
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        do {
            guard let cgContext = CGContext(
                data: mutableData.mutableBytes,
                width: pixelSize,
                height: pixelSize,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            ) else {
                return nil
            }
            cgContext.interpolationQuality = .high
            cgContext.clear(CGRect(x: 0, y: 0, width: pixelSize, height: pixelSize))
            let scale = CGFloat(pixelSize) / pointSize
            cgContext.scaleBy(x: scale, y: scale)

            NSGraphicsContext.saveGraphicsState()
            let graphics = NSGraphicsContext(cgContext: cgContext, flipped: false)
            graphics.imageInterpolation = .high
            NSGraphicsContext.current = graphics
            draw()
            graphics.flushGraphics()
            NSGraphicsContext.restoreGraphicsState()
        }

        guard let provider = CGDataProvider(data: mutableData as CFData) else { return nil }
        return CGImage(
            width: pixelSize,
            height: pixelSize,
            bitsPerComponent: 8,
            bitsPerPixel: 32,
            bytesPerRow: bytesPerRow,
            space: colorSpace,
            bitmapInfo: CGBitmapInfo(rawValue: bitmapInfo),
            provider: provider,
            decode: nil,
            shouldInterpolate: true,
            intent: .defaultIntent
        )
    }

    private static func ownedRaster(of source: NSImage, pixelSize: Int) -> NSImage? {
        guard let cgImage = ownedCGImage(of: source, pixelSize: pixelSize) else { return nil }
        return detachedImage(cgImage)
    }

    private static func downscaledThumbnail(pngData: Data, maxPixelSize: Int) -> (image: NSImage, cost: Int)? {
        let sourceOptions: [CFString: Any] = [
            kCGImageSourceShouldCache: false
        ]
        guard let source = CGImageSourceCreateWithData(pngData as CFData, sourceOptions as CFDictionary) else {
            return nil
        }
        let thumbnailOptions: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
            kCGImageSourceShouldCacheImmediately: true
        ]
        guard let cgImage = CGImageSourceCreateThumbnailAtIndex(source, 0, thumbnailOptions as CFDictionary) else {
            return nil
        }
        let cost = max(cgImage.width * cgImage.height * 4, 1)
        return (detachedImage(cgImage), cost)
    }

    /// Point size is half the pixel size so a 64 px buffer is a 32 pt image at 2x.
    private static func detachedImage(_ cgImage: CGImage) -> NSImage {
        let size = NSSize(
            width: CGFloat(cgImage.width) / 2,
            height: CGFloat(cgImage.height) / 2
        )
        let image = NSImage(cgImage: cgImage, size: size)
        image.cacheMode = .never
        image.isTemplate = false
        return image
    }

    private func placeholderIcon() -> NSImage {
        if let cachedPlaceholder { return cachedPlaceholder }
        let image = NSImage(size: NSSize(width: 32, height: 32))
        image.cacheMode = .never
        cachedPlaceholder = image
        return image
    }
}
