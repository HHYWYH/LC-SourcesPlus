import SwiftUI
import UIKit

/// AsyncImage replacement backed by the plugin-private cache
/// session, so image caching never touches URLCache.shared.
/// Non-generic with an AnyView box: a generic Content parameter
/// could not be inferred at switch-based call sites.
struct CachedAsyncImage: View {
    private static let memory: NSCache<NSURL, UIImage> = {
        let cache = NSCache<NSURL, UIImage>()
        cache.totalCostLimit = 64 * 1024 * 1024
        return cache
    }()
    enum Phase {
        case empty
        case success(Image)
        case failure
    }

    let url: URL?
    private let content: (Phase) -> AnyView
    @State private var phase: Phase = .empty

    init<Content: View>(url: URL?,
                        @ViewBuilder content: @escaping (Phase) -> Content) {
        self.url = url
        self.content = { phase in AnyView(content(phase)) }
    }

    var body: some View {
        content(phase)
            .task(id: url) {
                guard let url else { phase = .failure; return }
                if let hit = Self.memory.object(forKey: url as NSURL) {
                    phase = .success(Image(uiImage: hit)); return
                }
                do {
                    let (data, _) = try await SourceService.imageSession.data(from: url)
                    if let raw = UIImage(data: data),
                       let ready = await raw.byPreparingForDisplay() {
                        let cost = Int(ready.size.width
                            * ready.size.height
                            * ready.scale * ready.scale * 4)
                        Self.memory.setObject(ready,
                                              forKey: url as NSURL,
                                              cost: cost)
                        phase = .success(Image(uiImage: ready))
                    } else {
                        phase = .failure
                    }
                } catch {
                    if !Task.isCancelled { phase = .failure }
                }
            }
    }
}
