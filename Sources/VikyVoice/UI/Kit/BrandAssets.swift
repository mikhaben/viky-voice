import AppKit
import CoreGraphics
import Foundation
import SwiftUI

@MainActor
enum BrandAssets {
    static let sidebarIcon: NSImage = sizedIcon("icon-inapp-60")
    static let aboutIcon: NSImage = sizedIcon("icon-inapp-116")

    private struct FilterCacheKey: Hashable {
        let kind: Int
        let filter: ThemeLogoFilter
    }

    private static var filteredCache: [FilterCacheKey: NSImage] = [:]

    static func sidebarIcon(for theme: Theme, scheme: ColorScheme) -> NSImage {
        tintedIcon(base: sidebarIcon, kind: 0, filter: theme.palette.logoFilter.resolved(for: scheme))
    }

    static func aboutIcon(for theme: Theme, scheme: ColorScheme) -> NSImage {
        tintedIcon(base: aboutIcon, kind: 1, filter: theme.palette.logoFilter.resolved(for: scheme))
    }

    private static func tintedIcon(base: NSImage, kind: Int, filter: ThemeLogoFilter) -> NSImage {
        guard filter != .identity else { return base }
        let key = FilterCacheKey(kind: kind, filter: filter)
        if let cached = filteredCache[key] { return cached }
        guard let filtered = applyFilter(filter, to: base) else { return base }
        filteredCache[key] = filtered
        return filtered
    }

    private static func applyFilter(_ filter: ThemeLogoFilter, to image: NSImage) -> NSImage? {
        var proposed = NSRect(origin: .zero, size: image.size)
        guard let cgImage = image.cgImage(forProposedRect: &proposed, context: nil, hints: nil) else {
            return nil
        }
        let width = cgImage.width
        let height = cgImage.height
        let bytesPerRow = width * 4
        var pixels = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpace(name: CGColorSpace.sRGB) ?? CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard
            let context = CGContext(
                data: &pixels,
                width: width,
                height: height,
                bitsPerComponent: 8,
                bytesPerRow: bytesPerRow,
                space: colorSpace,
                bitmapInfo: bitmapInfo
            )
        else {
            return nil
        }
        context.draw(cgImage, in: CGRect(x: 0, y: 0, width: width, height: height))

        let matrix = colorMatrix(for: filter)
        for idx in stride(from: 0, to: pixels.count, by: 4) {
            let alphaByte = pixels[idx + 3]
            guard alphaByte > 0 else { continue }
            let alpha = Double(alphaByte) / 255.0
            let r = (Double(pixels[idx]) / 255.0) / alpha
            let g = (Double(pixels[idx + 1]) / 255.0) / alpha
            let b = (Double(pixels[idx + 2]) / 255.0) / alpha

            let nr = min(1, max(0, matrix[0] * r + matrix[1] * g + matrix[2] * b))
            let ng = min(1, max(0, matrix[3] * r + matrix[4] * g + matrix[5] * b))
            let nb = min(1, max(0, matrix[6] * r + matrix[7] * g + matrix[8] * b))

            pixels[idx] = UInt8((nr * alpha * 255.0).rounded())
            pixels[idx + 1] = UInt8((ng * alpha * 255.0).rounded())
            pixels[idx + 2] = UInt8((nb * alpha * 255.0).rounded())
        }

        guard let outCG = context.makeImage() else { return nil }
        return NSImage(cgImage: outCG, size: image.size)
    }

    private static func colorMatrix(for filter: ThemeLogoFilter) -> [Double] {
        let radians = filter.hueDegrees * .pi / 180.0
        let cosA = cos(radians)
        let sinA = sin(radians)
        let hue: [Double] = [
            0.213 + cosA * 0.787 - sinA * 0.213,
            0.715 - cosA * 0.715 - sinA * 0.715,
            0.072 - cosA * 0.072 + sinA * 0.928,
            0.213 - cosA * 0.213 + sinA * 0.143,
            0.715 + cosA * 0.285 + sinA * 0.140,
            0.072 - cosA * 0.072 - sinA * 0.283,
            0.213 - cosA * 0.213 - sinA * 0.787,
            0.715 - cosA * 0.715 + sinA * 0.715,
            0.072 + cosA * 0.928 + sinA * 0.072,
        ]

        let s = filter.saturation
        let sat: [Double] = [
            0.213 + 0.787 * s, 0.715 - 0.715 * s, 0.072 - 0.072 * s,
            0.213 - 0.213 * s, 0.715 + 0.285 * s, 0.072 - 0.072 * s,
            0.213 - 0.213 * s, 0.715 - 0.715 * s, 0.072 + 0.928 * s,
        ]

        let combined = multiply3x3(sat, hue)
        let b = filter.brightness
        return combined.map { $0 * b }
    }

    private static func multiply3x3(_ a: [Double], _ b: [Double]) -> [Double] {
        var result = [Double](repeating: 0, count: 9)
        for row in 0..<3 {
            for col in 0..<3 {
                result[row * 3 + col] =
                    a[row * 3] * b[col]
                    + a[row * 3 + 1] * b[3 + col]
                    + a[row * 3 + 2] * b[6 + col]
            }
        }
        return result
    }

    private static let resources: Bundle? = {
        if let shared = ThemeGrain.resourceBundle { return shared }
        let name = "VikyVoice_VikyVoice.bundle"
        let roots = [Bundle.main.resourceURL, Bundle.main.bundleURL]
        return roots.lazy
            .compactMap { $0?.appendingPathComponent(name) }
            .compactMap(Bundle.init(url:))
            .first
    }()

    private static func sizedIcon(_ resource: String) -> NSImage {
        if let url = resources?.url(forResource: resource, withExtension: "png"),
            let image = NSImage(contentsOf: url)
        {
            return image
        }
        return NSApplication.shared.applicationIconImage
    }

    static let butterfly: NSImage? = {
        guard let url = resources?.url(forResource: "menubar-icon", withExtension: "png"),
            let image = NSImage(contentsOf: url)
        else { return nil }
        image.isTemplate = true
        return image
    }()

    static let menuBarIcon: NSImage? = {
        guard let image = butterfly?.copy() as? NSImage else { return nil }
        let width: CGFloat = 18
        image.size = NSSize(width: width, height: width * image.size.height / image.size.width)
        return image
    }()
}
