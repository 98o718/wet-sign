import AppKit

@main
struct MakeIcon {
    static func main() throws {
        let source = URL(fileURLWithPath: CommandLine.arguments[1])
        let iconURL = URL(fileURLWithPath: CommandLine.arguments[2])
        let stampURL = URL(fileURLWithPath: CommandLine.arguments[3])
        guard let scan = NSBitmapImageRep(data: try Data(contentsOf: source))?.cgImage else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let stamp = try extractBlueInk(from: scan)
        try writePNG(stamp, to: stampURL)
        if CommandLine.arguments.dropFirst(4).first == "--ios" {
            try writePNG(makeMobileIcon(from: stamp), to: iconURL)
            return
        }
        let stampImage = NSImage(cgImage: stamp, size: NSSize(width: stamp.width, height: stamp.height))

        let size = NSSize(width: 1024, height: 1024)
        let canvas = NSImage(size: size, flipped: true) { _ in
            let tile = NSBezierPath(roundedRect: NSRect(x: 68, y: 68, width: 888, height: 888), xRadius: 205, yRadius: 205)
            let paper = NSColor(srgbRed: 246.0 / 255, green: 235.0 / 255, blue: 216.0 / 255, alpha: 1)
            NSGraphicsContext.saveGraphicsState()
            let shadow = NSShadow()
            shadow.shadowColor = NSColor.black.withAlphaComponent(0.22)
            shadow.shadowOffset = NSSize(width: 0, height: -12)
            shadow.shadowBlurRadius = 22
            shadow.set()
            paper.setFill()
            tile.fill()
            NSGraphicsContext.restoreGraphicsState()

            NSColor(srgbRed: 0.74, green: 0.70, blue: 0.62, alpha: 0.63).setStroke()
            tile.lineWidth = 3
            tile.stroke()

            let width: CGFloat = 736
            let height = width * stampImage.size.height / stampImage.size.width
            let rect = NSRect(x: (size.width - width) / 2, y: (size.height - height) / 2, width: width, height: height)
            stampImage.draw(in: rect, from: .zero, operation: .sourceOver, fraction: 1, respectFlipped: true,
                            hints: [.interpolation: NSImageInterpolation.high])
            return true
        }

        var rect = NSRect(origin: .zero, size: size)
        guard let image = canvas.cgImage(forProposedRect: &rect, context: nil, hints: nil) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try writePNG(image, to: iconURL)
    }

    private static func makeMobileIcon(from stamp: CGImage) throws -> CGImage {
        let size = 1024
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.noneSkipLast.rawValue
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: size, height: size, bitsPerComponent: 8,
                                      bytesPerRow: size * 4, space: colorSpace, bitmapInfo: format) else {
            throw CocoaError(.fileWriteUnknown)
        }
        let bounds = CGRect(x: 0, y: 0, width: size, height: size)
        context.setFillColor(red: 246.0 / 255, green: 235.0 / 255, blue: 216.0 / 255, alpha: 1)
        context.fill(bounds)

        let width: CGFloat = 776
        let height = width * CGFloat(stamp.height) / CGFloat(stamp.width)
        context.interpolationQuality = .high
        context.draw(stamp, in: CGRect(x: bounds.midX - width / 2, y: bounds.midY - height / 2,
                                       width: width, height: height))
        guard let image = context.makeImage() else { throw CocoaError(.fileWriteUnknown) }
        return image
    }

    private static func extractBlueInk(from scan: CGImage) throws -> CGImage {
        let width = scan.width
        let height = scan.height
        let stride = width * 4
        let format = CGBitmapInfo.byteOrder32Big.rawValue | CGImageAlphaInfo.premultipliedLast.rawValue
        guard let colorSpace = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                      bytesPerRow: stride, space: colorSpace, bitmapInfo: format),
              let bytes = context.data?.assumingMemoryBound(to: UInt8.self) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        context.draw(scan, in: CGRect(x: 0, y: 0, width: width, height: height))

        // Blue pigment and warm paper have opposite red–blue contrast in the approved artwork.
        var left = width, top = height, right = -1, bottom = -1
        for y in 0..<height {
            for x in 0..<width {
                let i = y * stride + x * 4
                let contrast = Int(bytes[i + 2]) - Int(bytes[i])
                let alpha = min(255, max(0, (contrast - 4) * 255 / 111))
                bytes[i] = UInt8(31 * alpha / 255)
                bytes[i + 1] = UInt8(64 * alpha / 255)
                bytes[i + 2] = UInt8(143 * alpha / 255)
                bytes[i + 3] = UInt8(alpha)
                if alpha >= 24 {
                    left = min(left, x)
                    top = min(top, y)
                    right = max(right, x)
                    bottom = max(bottom, y)
                }
            }
        }
        let bounds = CGRect(x: left, y: top, width: right - left + 1, height: bottom - top + 1).insetBy(dx: -8, dy: -8)
        guard right >= left, bottom >= top, let image = context.makeImage(),
              let crop = image.cropping(to: bounds) else { throw CocoaError(.fileReadCorruptFile) }
        return crop
    }

    private static func writePNG(_ image: CGImage, to url: URL) throws {
        guard let png = NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) else {
            throw CocoaError(.fileWriteUnknown)
        }
        try png.write(to: url)
    }
}
