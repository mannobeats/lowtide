// Puts captures side by side on one image:  sheet out.png <columns> <tile width> a.png b.png …
import AppKit

let args = Array(CommandLine.arguments.dropFirst())
let columns = Int(args[1])!, width = Int(args[2])!
let tiles: [(CGImage, Int, String)] = args.dropFirst(3).compactMap { path in
    guard let source = CGImageSourceCreateWithURL(URL(fileURLWithPath: path) as CFURL, nil),
          let image = CGImageSourceCreateImageAtIndex(source, 0, nil) else { return nil }
    return (image, image.height * width / image.width, (path as NSString).lastPathComponent)
}
let row = tiles.map(\.1).max()! + 18
let rows = (tiles.count + columns - 1) / columns
let context = CGContext(data: nil, width: columns * width, height: rows * row, bitsPerComponent: 8, bytesPerRow: 0,
                        space: CGColorSpace(name: CGColorSpace.sRGB)!, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue)!
context.interpolationQuality = .high
NSGraphicsContext.current = NSGraphicsContext(cgContext: context, flipped: false)
for (index, tile) in tiles.enumerated() {
    let x = (index % columns) * width, y = (rows - index / columns) * row
    context.draw(tile.0, in: CGRect(x: x, y: y - 18 - tile.1, width: width, height: tile.1))
    (tile.2 as NSString).draw(at: CGPoint(x: x + 8, y: y - 16), withAttributes: [.foregroundColor: NSColor.systemOrange, .font: NSFont.systemFont(ofSize: 12)])
}
let out = CGImageDestinationCreateWithURL(URL(fileURLWithPath: args[0]) as CFURL, "public.png" as CFString, 1, nil)!
CGImageDestinationAddImage(out, context.makeImage()!, nil)
CGImageDestinationFinalize(out)
