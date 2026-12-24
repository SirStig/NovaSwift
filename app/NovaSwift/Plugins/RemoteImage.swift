import SwiftUI
import ImageIO
import NovaSwiftPluginStore

struct RemoteImage<Placeholder: View>: View {
    let url: URL?
    var contentMode: ContentMode = .fill
    var maxPixelSize: Int = 1200
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var loaded: (url: URL, image: CGImage)?

    private var image: CGImage? {
        guard let url else { return nil }
        if let loaded, loaded.url == url { return loaded.image }
        return DecodedImageCache.shared.image(for: url, maxPixelSize: maxPixelSize)
    }

    var body: some View {
        ZStack {
            if let image {
                Image(decorative: image, scale: 1).resizable().aspectRatio(contentMode: contentMode)
            } else {
                placeholder()
            }
        }
        .task(id: url) {
            guard let url, DecodedImageCache.shared.image(for: url, maxPixelSize: maxPixelSize) == nil else { return }
            guard let data = try? await RemoteImageCache.shared.data(for: url) else { return }
            let size = maxPixelSize
            let decoded = await Task.detached(priority: .userInitiated) {
                DecodedImageCache.decode(data, maxPixelSize: size)
            }.value
            guard let decoded, !Task.isCancelled else { return }
            DecodedImageCache.shared.store(decoded, for: url, maxPixelSize: size)
            loaded = (url, decoded)
        }
    }
}

/// Decodes off main, downscaled to `maxPixelSize`, and cached.
final class DecodedImageCache: @unchecked Sendable {
    static let shared = DecodedImageCache()
    private let cache: NSCache<NSString, CGImage> = {
        let c = NSCache<NSString, CGImage>()
        c.totalCostLimit = 256 * 1024 * 1024
        return c
    }()

    private func key(_ url: URL, _ size: Int) -> NSString { "\(size)|\(url.absoluteString)" as NSString }

    func image(for url: URL, maxPixelSize: Int) -> CGImage? { cache.object(forKey: key(url, maxPixelSize)) }

    func store(_ image: CGImage, for url: URL, maxPixelSize: Int) {
        cache.setObject(image, forKey: key(url, maxPixelSize), cost: image.bytesPerRow * image.height)
    }

    static func decode(_ data: Data, maxPixelSize: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, nil) else { return nil }
        let options: [CFString: Any] = [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceShouldCacheImmediately: true,
            kCGImageSourceThumbnailMaxPixelSize: maxPixelSize,
        ]
        return CGImageSourceCreateThumbnailAtIndex(source, 0, options as CFDictionary)
    }
}
