import Observation
import UIKit

/// Looks dish photos up on Wikipedia and keeps them in memory while Menu Lens is open.
@MainActor
@Observable
final class DishPhotoStore {
    enum State {
        case loading
        case found(UIImage, DishPhoto)
        /// No fitting photo, which is normal: a wrong photo is worse than none.
        case none
    }

    private(set) var states: [String: State] = [:]

    func state(for dish: MenuDish) -> State {
        dish.photoSearch.isEmpty ? .none : (states[key(dish)] ?? .loading)
    }

    /// Starts the lookup for a dish unless it has already been done.
    func load(for dish: MenuDish) {
        let key = key(dish)
        guard !dish.photoSearch.isEmpty, states[key] == nil else { return }
        states[key] = .loading
        Task {
            states[key] = await Self.fetch(term: dish.photoSearch)
        }
    }

    private func key(_ dish: MenuDish) -> String { dish.photoSearch.lowercased() }

    private static func fetch(term: String) async -> State {
        guard let searchURL = DishPhotoSearch.searchURL(term: term),
              let found = await data(from: searchURL),
              var photo = DishPhotoSearch.pick(searchResponse: found),
              let imageData = await data(from: photo.imageURL),
              let image = UIImage(data: imageData) else { return .none }
        // The credit is fetched separately and is best effort; the source link is always shown.
        if let name = photo.pageURL.lastPathComponent.removingPercentEncoding?.replacingOccurrences(of: "File:", with: ""),
           let creditURL = DishPhotoSearch.creditURL(fileName: name),
           let creditData = await data(from: creditURL),
           let credit = DishPhotoSearch.credit(response: creditData) {
            photo.artist = credit.artist
            photo.license = credit.license
        }
        return .found(image, photo)
    }

    private static func data(from url: URL) async -> Data? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 20
        request.setValue(DishPhotoSearch.userAgent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return data
    }
}
