import AppKit
import CoreGraphics
import SwiftUI

private final class ThemeGrainBundleToken {}

enum ThemeGrain {
    static let tileScale: CGFloat = 2
    static let tilePoints: CGFloat = 190

    static let cgImage: CGImage? = {
        guard let url = resourceBundle?.url(forResource: "folio-grain", withExtension: "png"),
            let nsImage = NSImage(contentsOf: url)
        else {
            return nil
        }
        var rect = NSRect(origin: .zero, size: nsImage.size)
        return nsImage.cgImage(forProposedRect: &rect, context: nil, hints: nil)
    }()

    static let darkCGImage: CGImage? = cgImage.flatMap(makeDarkGrain(from:))

    static let tileImage: Image? = cgImage.map {
        Image(decorative: $0, scale: tileScale, orientation: .up)
    }

    static let darkTileImage: Image? = darkCGImage.map {
        Image(decorative: $0, scale: tileScale, orientation: .up)
    }

    private static func makeDarkGrain(from source: CGImage) -> CGImage? {
        let width = source.width
        let height = source.height
        let bytesPerRow = width * 4
        var input = [UInt8](repeating: 0, count: bytesPerRow * height)
        let colorSpace = CGColorSpaceCreateDeviceRGB()
        let bitmapInfo = CGImageAlphaInfo.premultipliedLast.rawValue | CGBitmapInfo.byteOrder32Big.rawValue

        guard
            let readContext = CGContext(
                data: &input,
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
        readContext.draw(source, in: CGRect(x: 0, y: 0, width: width, height: height))

        var output = [UInt8](repeating: 0, count: bytesPerRow * height)
        let meanAlpha: Double = 10.47
        for idx in stride(from: 0, to: input.count, by: 4) {
            let alpha = Double(input[idx + 3])
            let normalized = max(-1, min(1, (alpha - meanAlpha) / 14.5))
            if normalized >= 0 {
                let outA = min(1, normalized * 0.37)
                let v = UInt8((255.0 * outA).rounded())
                output[idx] = v
                output[idx + 1] = v
                output[idx + 2] = v
                output[idx + 3] = v
            } else {
                let outA = min(1, -normalized * 0.51)
                output[idx] = UInt8((12.0 * outA).rounded())
                output[idx + 1] = UInt8((6.0 * outA).rounded())
                output[idx + 2] = UInt8((17.0 * outA).rounded())
                output[idx + 3] = UInt8((255.0 * outA).rounded())
            }
        }

        guard
            let writeContext = CGContext(
                data: &output,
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
        return writeContext.makeImage()
    }

    static let resourceBundle: Bundle? = {
        let name = "VikyVoice_VikyVoice.bundle"
        let tokenBundle = Bundle(for: ThemeGrainBundleToken.self)
        var roots: [URL] = []
        if let resourceURL = Bundle.main.resourceURL { roots.append(resourceURL) }
        roots.append(Bundle.main.bundleURL)
        if let execDir = Bundle.main.executableURL?.deletingLastPathComponent() { roots.append(execDir) }
        if let tokenResources = tokenBundle.resourceURL { roots.append(tokenResources) }
        roots.append(tokenBundle.bundleURL)
        roots.append(tokenBundle.bundleURL.deletingLastPathComponent())
        for bundle in Bundle.allBundles {
            roots.append(bundle.bundleURL)
            roots.append(bundle.bundleURL.deletingLastPathComponent())
        }
        return roots.lazy
            .map { $0.appendingPathComponent(name) }
            .compactMap(Bundle.init(url:))
            .first
    }()
}

struct PaperGrainOverlay: View {
    @Environment(\.colorScheme) private var colorScheme
    var opacity: Double = 1

    var body: some View {
        if colorScheme == .dark {
            if let tile = ThemeGrain.darkTileImage {
                Rectangle()
                    .fill(.image(tile, scale: 1))
                    .blendMode(.overlay)
                    .opacity(opacity * 0.62)
                    .allowsHitTesting(false)
            }
        } else if let tile = ThemeGrain.tileImage {
            Rectangle()
                .fill(.image(tile, scale: 1))
                .opacity(opacity)
                .allowsHitTesting(false)
        }
    }
}
