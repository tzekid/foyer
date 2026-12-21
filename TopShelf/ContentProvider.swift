import Foundation
import TVServices

final class ContentProvider: TVTopShelfContentProvider {
    override func loadTopShelfContent(completionHandler: @escaping ((any TVTopShelfContent)?) -> Void) {
        completionHandler(programme())
    }

    private func programme() -> (any TVTopShelfContent)? {
        guard let dir = ShelfSnapshot.directory, let snapshot = ShelfSnapshot.read() else { return nil }
        let items: [TVTopShelfCarouselItem] = snapshot.entries.compactMap { entry in
            let image = dir.appending(path: entry.handle + ".jpg")
            guard FileManager.default.fileExists(atPath: image.path) else { return nil }
            let item = TVTopShelfCarouselItem(identifier: entry.handle)
            item.title = entry.title
            item.contextTitle = entry.caption
            if entry.runtime > 0 { item.duration = entry.runtime }
            item.setImageURL(image, for: [.screenScale1x, .screenScale2x])
            if let play = URL(string: "foyertv://play/" + entry.handle) { item.playAction = TVTopShelfAction(url: play) }
            if let open = URL(string: "foyertv://title/" + entry.handle) { item.displayAction = TVTopShelfAction(url: open) }
            item.expirationDate = snapshot.created.addingTimeInterval(48 * 3600)
            return item
        }
        return items.isEmpty ? nil : TVTopShelfCarouselContent(style: .details, items: items)
    }
}
