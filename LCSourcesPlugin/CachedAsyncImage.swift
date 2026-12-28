import SwiftUI
import UIKit

/// AsyncImage replacement backed by the plugin-private cache
/// session, so image caching never touches URLCache.shared.
/// Non-generic with an AnyView box: a generic Content parameter
/// could not be inferred at switch-based call sites.
struct CachedAsyncImage: View {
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
