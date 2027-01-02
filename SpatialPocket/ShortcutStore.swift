import UIKit

struct WebShortcut: Codable {
    let id: UUID
    var title: String
    let url: URL
}

/// The user's own Home icons: the list lives in UserDefaults, the pictures in Application Support.
@MainActor
final class ShortcutStore {
    private static let key = "webShortcuts"
    private nonisolated static let agent = "Mozilla/5.0 (iPhone; CPU iPhone OS 17_0 like Mac OS X) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/17.0 Mobile/15E148 Safari/604.1"

    private(set) var items: [WebShortcut] = []
    private var icons: [UUID: UIImage] = [:]
    private let folder: URL
    var onChange: (() -> Void)?

    init() {
        let support = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
        folder = support.appendingPathComponent("ShortcutIcons", isDirectory: true)
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        if let data = UserDefaults.standard.data(forKey: Self.key) {
            items = (try? JSONDecoder().decode([WebShortcut].self, from: data)) ?? []
        }
        for s in items { icons[s.id] = UIImage(contentsOfFile: iconFile(s.id).path) }
    }

    /// nil until a picture was found; the grid then shows the first letter.
    func icon(for id: UUID) -> UIImage? { icons[id] }

    /// Shows up at once with a letter icon; the site's own name and icon follow when they arrive.
    func add(url: URL, name: String) {
        let custom = name.trimmingCharacters(in: .whitespacesAndNewlines)
        let host = (url.host ?? "").replacingOccurrences(of: "^www\\.", with: "", options: .regularExpression)
        let item = WebShortcut(id: UUID(), title: custom.isEmpty ? host : custom, url: url)
        items.append(item)
        save()
        Task { [weak self] in
            let page = await Self.load(url)
            guard let self = self, let i = self.items.firstIndex(where: { $0.id == item.id }) else { return } // removed meanwhile
            if custom.isEmpty, let title = page.title { self.items[i].title = title }
            if let icon = page.icon {
                self.icons[item.id] = icon
                try? icon.pngData()?.write(to: self.iconFile(item.id), options: .atomic)
            }
            self.save()
        }
    }

    func remove(_ id: UUID) {
        items.removeAll { $0.id == id }
        icons[id] = nil
        try? FileManager.default.removeItem(at: iconFile(id))
        save()
    }

    private func save() {
        UserDefaults.standard.set(try? JSONEncoder().encode(items), forKey: Self.key)
        onChange?()
    }

    private func iconFile(_ id: UUID) -> URL { folder.appendingPathComponent(id.uuidString + ".png") }

    private nonisolated static func load(_ url: URL) async -> (title: String?, icon: UIImage?) {
        var title: String?
        var candidates: [URL] = []
        if let (data, response) = await get(url) {
            let html = String(decoding: data.prefix(1_500_000), as: UTF8.self)
            let head = html.range(of: "</head>", options: .caseInsensitive).map { String(html[..<$0.lowerBound]) } ?? html
            title = WebPageInfo.title(in: head)
            candidates = Array(WebPageInfo.icons(in: head, base: response.url ?? url).prefix(4))
        }
        // Google only knows public sites, so home-network addresses aren't sent to it.
        if let host = url.host, host.last?.isLetter == true, host != "localhost", !host.hasSuffix(".local") {
            var google = URLComponents(string: "https://www.google.com/s2/favicons")!
            google.queryItems = [URLQueryItem(name: "domain", value: host), URLQueryItem(name: "sz", value: "128")]
            if let u = google.url { candidates.append(u) }
        }
        for candidate in candidates {
            if let (data, _) = await get(candidate), let image = UIImage(data: data), image.size.width >= 16,
               let small = await image.byPreparingThumbnail(ofSize: CGSize(width: 192, height: 192 * image.size.height / image.size.width)) {
                return (title, small)
            }
        }
        return (title, nil)
    }

    private nonisolated static func get(_ url: URL) async -> (Data, URLResponse)? {
        var request = URLRequest(url: url, timeoutInterval: 12)
        request.setValue(agent, forHTTPHeaderField: "User-Agent")
        guard let (data, response) = try? await URLSession.shared.data(for: request),
              (response as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return (data, response)
    }
}
