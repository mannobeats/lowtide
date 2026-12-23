import AppKit
import LowtideKit
import QuickLookThumbnailing
import SwiftUI

/// What a file looks like (Quick Look's thumbnail), its icon until that's
/// there; only the icon in Privacy Mode.
struct Thumbnail: View {
    @Environment(\.palette) private var palette
    @Environment(\.displayScale) private var scale
    let path: String
    var size: CGFloat = 44
    @State private var image: NSImage?

    private static let cache = NSCache<NSString, NSImage>()

    var body: some View {
        ZStack {
            if let image, !AppModel.shared.privacy {
                Image(nsImage: image).resizable().aspectRatio(contentMode: .fit)
                    .clipShape(.rect(cornerRadius: Radius.sm - 2, style: .continuous))
                    .overlay { RoundedRectangle(cornerRadius: Radius.sm - 2, style: .continuous).strokeBorder(palette.edge) }
                    .transition(.opacity)
            } else {
                FileIcon(path: path, size: (size * 0.8 / 8).rounded(.down) * 8)
            }
        }
        .frame(width: size, height: size)
        .accessibilityHidden(true)
        .task(id: path) {
            let key = "\(path)#\(Int(size))" as NSString
            if let hit = Self.cache.object(forKey: key) { return image = hit }
            let request = QLThumbnailGenerator.Request(fileAt: URL(fileURLWithPath: path), size: CGSize(width: size, height: size), scale: scale,
                                                       representationTypes: .thumbnail)
            guard let made = try? await QLThumbnailGenerator.shared.generateBestRepresentation(for: request).nsImage, !Task.isCancelled else { return }
            Self.cache.setObject(made, forKey: key)
            withAnimation(Motion.base) { image = made }
        }
    }
}
