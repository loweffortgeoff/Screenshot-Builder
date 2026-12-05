import AppKit

/// Lays a set out side by side, as the App Store shows it, on a mid-gray ground with 24 px gaps.
@MainActor
enum ContactSheet {
    static let gap = 24

    /// With `maxDimension`, the whole sheet, gaps included, scales down so that its longest side is at most that value.
    static func make(_ tiles: [NSBitmapImageRep], maxDimension: CGFloat? = nil) throws -> NSBitmapImageRep {
        let width = tiles.reduce(gap) { $0 + $1.pixelsWide + gap }
        let height = (tiles.map(\.pixelsHigh).max() ?? 0) + gap * 2
        let scale = maxDimension.map { min(1, $0 / CGFloat(max(width, height))) } ?? 1
        guard let context = CGContext(data: nil, width: Int((CGFloat(width) * scale).rounded()),
                                      height: Int((CGFloat(height) * scale).rounded()), bitsPerComponent: 8, bytesPerRow: 0,
                                      space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue)
        else { throw BuilderError.message("Could not make the contact sheet.") }
        context.interpolationQuality = .high
        context.scaleBy(x: scale, y: scale)
        context.setFillColor(CGColor(gray: 0.5, alpha: 1))
        context.fill(CGRect(x: 0, y: 0, width: width, height: height))
        var x = gap
        for tile in tiles {
            guard let image = tile.cgImage else { throw BuilderError.message("Could not read a contact sheet tile.") }
            context.draw(image, in: CGRect(x: x, y: gap, width: tile.pixelsWide, height: tile.pixelsHigh))
            x += tile.pixelsWide + gap
        }
        guard let sheet = context.makeImage() else { throw BuilderError.message("Could not make the contact sheet.") }
        return NSBitmapImageRep(cgImage: sheet)
    }
}
