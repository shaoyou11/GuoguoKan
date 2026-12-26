import Foundation

// A card may mount at a different path next time. Identify the volume first.
struct ViewingMark: Codable, Equatable {
    let path: String
    let volume: String?
    let relativeFolder: String
    let fileID: Int?
    let bytes: Int
    let created: Date?
    let index: Int
    let count: Int

    static func location(_ url: URL) -> (String?, String) {
        let parent = url.deletingLastPathComponent()
        let values = try? parent.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeURLKey])
        if let uuid = values?.volumeUUIDString, let root = values?.volume?.path {
            let prefix = root == "/" ? "/" : root + "/"
            if parent.path == root { return (uuid, "") }
            if parent.path.hasPrefix(prefix) { return (uuid, String(parent.path.dropFirst(prefix.count))) }
            return (uuid, parent.path)
        }
        return (nil, parent.path)
    }
    init(_ photo: Photo, index: Int, count: Int) {
        path = photo.url.path
        (volume, relativeFolder) = Self.location(photo.url)
        fileID = photo.fileID
        created = photo.created
        bytes = photo.bytes
        self.index = index
        self.count = count
    }
    var label: String { "\(index + 1) / \(count)    \(URL(fileURLWithPath: path).lastPathComponent)" }
    func sameFolder(_ url: URL) -> Bool {
        let location = Self.location(url)
        return location.0 == volume && location.1 == relativeFolder
    }
    func resolve(in items: [Photo]) -> Photo? {
        let name = URL(fileURLWithPath: path).lastPathComponent
        func compatible(_ p: Photo) -> Bool {
            p.bytes == bytes && (created == nil || p.created == created)
        }
        if let p = items.first(where: { $0.url.lastPathComponent == name && compatible($0) && sameFolder($0.url) }) { return p }
        if let fileID, let p = items.first(where: { $0.fileID == fileID && compatible($0) && sameFolder($0.url) }) { return p }
        return nil
    }
}

@MainActor
extension Library {
    func savePosition() {
        guard rememberPosition, !busyOpening, let selected,
              let index = photos.firstIndex(where: { $0.url == selected }) else { return }
        let photo = photos[index]
        let mark = ViewingMark(photo, index: index, count: photos.count)
        var history = positions
        if let old = history.first, old.path != mark.path {
            let jump = old.volume != mark.volume || old.relativeFolder != mark.relativeFolder || abs(old.index - index) > 1
            if jump || Date().timeIntervalSince(lastSelectionTime) >= 2 {
                returns = Array(([old] + returns.filter { $0.path != old.path }).prefix(16))
            }
        }
        lastSelectionTime = Date()
        history.removeAll { $0.volume == mark.volume && $0.relativeFolder == mark.relativeFolder }
        history.insert(mark, at: 0)
        positions = Array(history.prefix(80))
    }

    func resume(_ items: [Photo], target: ViewingMark? = nil) -> Photo? {
        guard let first = items.first else { return nil }
        guard let mark = target ?? (rememberPosition ? positions.first(where: { $0.sameFolder(first.url) }) : nil) else { return nil }
        if let found = mark.resolve(in: items) {
            fileStatus = "已回到 \(found.url.lastPathComponent)"
            return found
        }
        let nearest = items[min(mark.index, items.count - 1)]
        fileStatus = "原图已变动，定位到附近的 \(nearest.url.lastPathComponent)"
        return nearest
    }

    func goBack(_ mark: ViewingMark) {
        guard !busy else { return }
        if let match = mark.resolve(in: photos) {
            query = ""; onlyFavorites = false
            choose(match)
        } else {
            var folder = URL(fileURLWithPath: mark.path).deletingLastPathComponent()
            if let volume = mark.volume, !mark.sameFolder(URL(fileURLWithPath: mark.path)) {
                let roots = FileManager.default.mountedVolumeURLs(includingResourceValuesForKeys: [.volumeUUIDStringKey]) ?? []
                if let root = roots.first(where: { (try? $0.resourceValues(forKeys: [.volumeUUIDStringKey]).volumeUUIDString) == volume }) {
                    folder = root.appendingPathComponent(mark.relativeFolder)
                }
            }
            guard mark.sameFolder(folder.appendingPathComponent("probe")), FileManager.default.fileExists(atPath: folder.path) else {
                error = "找不到原文件夹，请检查存储卡是否已连接。"; return
            }
            open([folder], restoring: mark)
        }
    }
}
