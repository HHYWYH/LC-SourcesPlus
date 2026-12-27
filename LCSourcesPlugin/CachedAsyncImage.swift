import SwiftUI
import UIKit

/// AsyncImage replacement backed by the plugin-private cache
/// session, so image caching never touches URLCache.shared.
struct CachedAsyncImage<Content: View>: View {
    enum Phase {
        case empty
        case success(Image)
        case failure
    }

    let url: URL?
    var content: (Phase) -> Content

    init(url: URL?, @ViewBuilder content: @escaping (Phase) -> Content) {
        self.url = url
        self.content = content
    }
    @State private var phase: Phase = .empty

    var body: some View {
        content(phase)
            .task(id: url) {
                guard let url else { phase = .failure; return }
                do {
                    let (data, _) = try await SourceService.imageSession.data(from: url)
                    if let uiImage = UIImage(data: data) {
                        phase = .success(Image(uiImage: uiImage))
                    } else {
                        phase = .failure
                    }
                } catch {
                    if !Task.isCancelled { phase = .failure }
                }
            }
    }
}
