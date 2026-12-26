import AppKit
import ImageIO
import Observation
import UniformTypeIdentifiers

enum PhotoFileOperation {
    static func transfer(_ source: URL, to folder: URL, move: Bool) throws -> URL {
        let source = source.resolvingSymlinksInPath().standardizedFileURL
        let destination = folder.appendingPathComponent(source.lastPathComponent).resolvingSymlinksInPath().standardizedFileURL
        guard source != destination else {
            throw NSError(domain: "GuoguoKan", code: 1, userInfo: [NSLocalizedDescriptionKey: "图片已经在这个文件夹中。"])
        }
        guard !FileManager.default.fileExists(atPath: destination.path) else {
            throw NSError(domain: "GuoguoKan", code: 2, userInfo: [NSLocalizedDescriptionKey: "目标文件夹中已有同名文件，未覆盖任何文件。"])
        }
        if move { try FileManager.default.moveItem(at: source, to: destination) }
        else { try FileManager.default.copyItem(at: source, to: destination) }
        return destination
    }
}

struct Photo: Identifiable, Sendable {
    var id: URL { url }
    let url: URL
    let width: Int
    let height: Int
    let bytes: Int
    let detail: String
    var fileID: Int? = nil
    var created: Date? = nil
    var color: String = "未知"
    var ratio: CGFloat { CGFloat(max(width, 1)) / CGFloat(max(height, 1)) }
}

enum Catalog {
    static func adjacentFolder(to folder: URL, direction: Int) throws -> [Photo]? {
        let folder = folder.resolvingSymlinksInPath().standardizedFileURL
        let siblings = try FileManager.default.contentsOfDirectory(at: folder.deletingLastPathComponent(), includingPropertiesForKeys: [.isDirectoryKey], options: [.skipsHiddenFiles])
            .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
            .map { $0.resolvingSymlinksInPath().standardizedFileURL }
            .sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }
        guard let index = siblings.firstIndex(of: folder), direction != 0 else { return nil }
        var next = index + (direction > 0 ? 1 : -1)
        while siblings.indices.contains(next) {
            let photos = try scan([siblings[next]])
            if !photos.isEmpty { return photos }
            next += direction > 0 ? 1 : -1
        }
        return nil
    }

    static func scan(_ urls: [URL]) throws -> [Photo] {
        let manager = FileManager.default
        var files = Set<URL>()
        for url in urls {
            let values = try url.resourceValues(forKeys: [.isDirectoryKey])
            if values.isDirectory == true {
                let children = try manager.contentsOfDirectory(at: url, includingPropertiesForKeys: [.isRegularFileKey], options: [.skipsHiddenFiles])
                files.formUnion(children.map { $0.resolvingSymlinksInPath().standardizedFileURL })
            } else {
                files.insert(url.resolvingSymlinksInPath().standardizedFileURL)
            }
        }
        return files.sorted { $0.lastPathComponent.localizedStandardCompare($1.lastPathComponent) == .orderedAscending }.compactMap { url in
            guard let type = UTType(filenameExtension: url.pathExtension), type.conforms(to: .image),
                  let source = CGImageSourceCreateWithURL(url as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary),
                  let properties = CGImageSourceCopyPropertiesAtIndex(source, 0, nil) as? [CFString: Any] else { return nil }
            let rawWidth = properties[kCGImagePropertyPixelWidth] as? Int ?? 1
            let rawHeight = properties[kCGImagePropertyPixelHeight] as? Int ?? 1
            let orientation = properties[kCGImagePropertyOrientation] as? Int ?? 1
            let swapped = (5...8).contains(orientation)
            let exif = properties[kCGImagePropertyExifDictionary] as? [CFString: Any] ?? [:]
            let tiff = properties[kCGImagePropertyTIFFDictionary] as? [CFString: Any] ?? [:]
            var lines: [String] = []
            if let model = tiff[kCGImagePropertyTIFFModel] as? String { lines.append("相机：\(model)") }
            if let date = exif[kCGImagePropertyExifDateTimeOriginal] as? String { lines.append("拍摄时间：\(date)") }
            if let aperture = exif[kCGImagePropertyExifFNumber] as? Double { lines.append("光圈：ƒ/\(aperture)") }
            if let exposure = exif[kCGImagePropertyExifExposureTime] as? Double { lines.append("曝光：\(exposure) 秒") }
            return Photo(url: url, width: swapped ? rawHeight : rawWidth, height: swapped ? rawWidth : rawHeight,
                         bytes: (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0,
                         detail: lines.joined(separator: "\n"), fileID: (try? url.resourceValues(forKeys: [.fileIdentifierKey]).fileIdentifier).map { Int(truncatingIfNeeded: $0) },
                         created: (try? url.resourceValues(forKeys: [.creationDateKey]).creationDate),
                         color: [properties[kCGImagePropertyColorModel] as? String, properties[kCGImagePropertyProfileName] as? String].compactMap { $0 }.joined(separator: " "))
        }
    }
}

final class ImageLoader: @unchecked Sendable {
    static let shared = ImageLoader()
    private let cache = NSCache<NSString, CGImage>()
    private let queue = OperationQueue()
    init() {
        cache.totalCostLimit = 256 * 1024 * 1024
        queue.maxConcurrentOperationCount = 3
        queue.qualityOfService = .userInitiated
    }

    private func key(_ url: URL, pixels: Int) -> String {
        let modified = (try? url.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)?.timeIntervalSince1970 ?? 0
        return "\(url.path)|\(modified)|\(pixels)"
    }
    func cached(_ url: URL, pixels: Int) -> CGImage? { cache.object(forKey: key(url, pixels: pixels) as NSString) }

    func image(_ url: URL, pixels: Int) async -> CGImage? {
        let key = key(url, pixels: pixels)
        if let image = cache.object(forKey: key as NSString) { return image }
        return await withCheckedContinuation { continuation in
            queue.addOperation { [self] in
                let image = decode(url, pixels: pixels)
                if let image { cache.setObject(image, forKey: key as NSString, cost: image.bytesPerRow * image.height) }
                continuation.resume(returning: image)
            }
        }
    }
    private func decode(_ url: URL, pixels: Int) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil),
              let image = CGImageSourceCreateThumbnailAtIndex(source, 0, [
                kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true,
                kCGImageSourceThumbnailMaxPixelSize: pixels,
                kCGImageSourceShouldCacheImmediately: true
              ] as CFDictionary) else { return nil }
        return image
    }
}

@MainActor @Observable
final class Library {
    var photos: [Photo] = []
    var selected: URL? { didSet {
        if selected != oldValue { savePosition() }
        prefetchNeighbors()
    } }
    var busyOpening = false
    var lastSelectionTime = Date()
    var rememberPosition = UserDefaults.standard.object(forKey: "rememberPosition") as? Bool ?? true {
        didSet {
            UserDefaults.standard.set(rememberPosition, forKey: "rememberPosition")
            if !rememberPosition { positions = []; returns = [] } else { savePosition() }
        }
    }
    var positions: [ViewingMark] = Library.readMarks("folderPositions") {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(positions), forKey: "folderPositions") }
    }
    var returns: [ViewingMark] = Library.readMarks("previousLocations") {
        didSet { UserDefaults.standard.set(try? JSONEncoder().encode(returns), forKey: "previousLocations") }
    }
    static func readMarks(_ key: String) -> [ViewingMark] {
        (try? JSONDecoder().decode([ViewingMark].self, from: UserDefaults.standard.data(forKey: key) ?? Data())) ?? []
    }
    var settingsPage = 0
    var bindings = ViewerAction.load() { didSet { UserDefaults.standard.set(try? JSONEncoder().encode(bindings), forKey: "viewerKeys") } }
    func settings(_ tab: Int) { settingsPage = tab; shortcutError = nil; showSettings = true }
    var gallery = true
    var busy = false
    var launching = true
    var windowPresentation = 0
    @ObservationIgnored var presentWindowAction: (() -> Void)?
    var keepInBackground = UserDefaults.standard.object(forKey: "keepInBackground") as? Bool ?? true {
        didSet { UserDefaults.standard.set(keepInBackground, forKey: "keepInBackground") }
    }
    var error: String?
    var query = ""
    var columns = 3
    var galleryStyle = "waterfall"
    var onlyFavorites = false
    var customScripts = (UserDefaults.standard.stringArray(forKey: "customScripts") ?? []).map { URL(fileURLWithPath: $0) }
    var showInfo = false
    var pinned = false
    var showSettings = false
    var autoHideToolbar = UserDefaults.standard.object(forKey: "autoHideToolbar") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoHideToolbar, forKey: "autoHideToolbar") }
    }
    var animatePhotos = UserDefaults.standard.object(forKey: "animatePhotos") as? Bool ?? true {
        didSet { UserDefaults.standard.set(animatePhotos, forKey: "animatePhotos") }
    }
    var glassControls = UserDefaults.standard.object(forKey: "glassControls") as? Bool ?? true {
        didSet { UserDefaults.standard.set(glassControls, forKey: "glassControls") }
    }
    var scrollNavigation = UserDefaults.standard.object(forKey: "scrollNavigation") as? Bool ?? true {
        didSet { UserDefaults.standard.set(scrollNavigation, forKey: "scrollNavigation") }
    }
    var copiedPhotos = UserDefaults.standard.dictionary(forKey: "copiedPhotos") as? [String: String] ?? [:]
    var clipboardPhoto: URL?
    var autoSize = UserDefaults.standard.object(forKey: "autoSize") as? Bool ?? true {
        didSet { UserDefaults.standard.set(autoSize, forKey: "autoSize") }
    }
    var showNavigation = UserDefaults.standard.object(forKey: "showFilm") as? Bool ?? true { didSet { UserDefaults.standard.set(showNavigation, forKey: "showFilm") } }
    var destinations: [URL] = (UserDefaults.standard.stringArray(forKey: "destinations") ?? []).map { URL(fileURLWithPath: $0) }
    var destinationSlots = UserDefaults.standard.dictionary(forKey: "destinationSlots") as? [String: Int] ?? [:]
    var recordedShortcuts = RecordedShortcut.read()
    var shortcutError: String?
    var favorites: Set<String> = Set(UserDefaults.standard.stringArray(forKey: "favorites") ?? [])
    var fileStatus: String?
    var rotation = 0
    var zoomCommand = 0
    var windowFitRequest = 0
    var zoomAction = "fit"
    private var request = UUID()
    private var prefetchTask: Task<Void, Never>?
    var zoomStatus: String?
    var filtered: [Photo] { if query.isEmpty && !onlyFavorites { return photos }; return photos.filter { (query.isEmpty || $0.url.lastPathComponent.localizedCaseInsensitiveContains(query)) && (!onlyFavorites || favorites.contains($0.url.path)) } }
    var current: Photo? { photos.first { $0.url == selected } }
    var position: String {
        guard let index = filtered.firstIndex(where: { $0.url == selected }) else { return "\(filtered.count) 张照片" }
        return "\(index + 1) / \(filtered.count)"
    }

    func presentWindow() {
        launching = false
        windowPresentation += 1
        presentWindowAction?()
    }

    func openPanel() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = [.image, .folder]
        panel.prompt = "打开"
        if panel.runModal() == .OK { open(panel.urls) }
    }

    func open(_ urls: [URL], restoring target: ViewingMark? = nil) {
        guard !urls.isEmpty else { return }
        let token = UUID()
        request = token
        busy = true
        launching = false
        busyOpening = true
        photos = []
        selected = nil
        showInfo = false
        error = nil
        query = ""
        let first = urls[0].resolvingSymlinksInPath().standardizedFileURL
        let isSingleImage = urls.count == 1 && UTType(filenameExtension: first.pathExtension)?.conforms(to: .image) == true
        let inputs = isSingleImage ? [first.deletingLastPathComponent()] : urls
        gallery = !isSingleImage
        onlyFavorites = false
        Task {
            var presentedInitial = false
            do {
                if isSingleImage {
                    let initial = try await Task.detached(priority: .userInitiated) { try Catalog.scan([first]) }.value
                    guard request == token else { return }
                    if let photo = initial.first {
                        _ = await ImageLoader.shared.image(photo.url, pixels: min(8192, max(photo.width, photo.height)))
                        guard request == token else { return }
                    }
                    photos = initial
                    selected = initial.first?.url
                    rotation = 0
                    if !initial.isEmpty { presentWindow(); presentedInitial = true }
                }
                let found = try await Task.detached(priority: .userInitiated) { try Catalog.scan(inputs) }.value
                guard request == token else { return }
                photos = found
                let restored = !isSingleImage && urls.count == 1 ? resume(found, target: target) : nil
                let explicit = found.first { $0.url == first }
                if isSingleImage && explicit == nil {
                    busyOpening = false
                    busy = false
                    selected = nil
                    gallery = true
                    error = "找不到指定的照片，请检查文件是否已移动。"
                    presentWindow()
                    return
                }
                selected = (explicit ?? restored ?? found.first)?.url
                busyOpening = false
                gallery = !isSingleImage && restored == nil
                if !gallery { savePosition() }
                rotation = 0
                busy = false
                if !presentedInitial { presentWindow() }
                if found.isEmpty { error = "没有找到可读取的图片。请选择图片或直接包含图片的文件夹。" }
                NSDocumentController.shared.noteNewRecentDocumentURL(first)
            } catch {
                guard request == token else { return }
                busyOpening = false
                busy = false
                self.error = "无法打开：\(error.localizedDescription)"
                presentWindow()
            }
        }
    }

    func choose(_ photo: Photo) {
        let unchanged = selected == photo.url
        selected = photo.url; rotation = 0; gallery = false
        if unchanged { savePosition() }
    }
    func prefetchNeighbors() {
        prefetchTask?.cancel()
        guard let index = photos.firstIndex(where: { $0.url == selected }) else { return }
        let nearby = [index + 1, index - 1, index + 2].filter { photos.indices.contains($0) }.map { photos[$0] }
        prefetchTask = Task(priority: .utility) {
            for photo in nearby {
                guard !Task.isCancelled else { return }
                _ = await ImageLoader.shared.image(photo.url, pixels: min(8192, max(photo.width, photo.height)))
            }
        }
    }
    func exitViewing(closeWindow: (() -> Void)? = nil) {
        if showSettings { showSettings = false }
        else if showInfo { showInfo = false }
        else if let closeWindow { closeWindow() }
        else { NSApp.keyWindow?.performClose(nil) }
    }
    func move(_ delta: Int) {
        guard !busyOpening else { return }
        let items = filtered
        guard !items.isEmpty else { return }
        guard let index = items.firstIndex(where: { $0.url == selected }) else {
            guard let currentIndex = photos.firstIndex(where: { $0.url == selected }) else {
                fileStatus = "当前位置已变化，请从位置菜单找回"; return
            }
            let urls = Set(items.map(\.url))
            let offsets = photos.indices.filter { urls.contains(photos[$0].url) }
            let next = delta > 0 ? offsets.first { $0 > currentIndex } : offsets.last { $0 < currentIndex }
            guard let next else { fileStatus = "筛选范围已到边界"; return }
            selected = photos[next].url
            rotation = 0
            return
        }
        guard items.indices.contains(index + delta) else {
            fileStatus = delta > 0 ? "已是最后一张" : "已是第一张"; return
        }
        selected = items[index + delta].url
        rotation = 0
    }
    func zoom(_ action: String) {
        zoomAction = action
        if action == "fit" { windowFitRequest += 1 }
        zoomCommand += 1
    }

    func moveFolder(_ direction: Int) {
        guard !busy, let folder = current?.url.deletingLastPathComponent() else { return }
        busy = true
        let token = UUID()
        request = token
        Task {
            defer { if request == token { busy = false } }
            do {
                let found = try await Task.detached { try Catalog.adjacentFolder(to: folder, direction: direction) }.value
                guard request == token else { return }
                guard let found else { fileStatus = "没有更多包含图片的同级文件夹"; return }
                photos = found
                fileStatus = nil
                selected = (resume(found) ?? found.first)?.url
                query = ""
                onlyFavorites = false
                rotation = 0
                if fileStatus == nil { fileStatus = found.first?.url.deletingLastPathComponent().lastPathComponent }
            } catch { if request == token { self.error = error.localizedDescription } }
        }
    }

    func toggleFavorite(_ photo: Photo? = nil) {
        guard let path = (photo ?? current)?.url.path else { return }
        if favorites.contains(path) {
            let index = onlyFavorites && selected?.path == path ? filtered.firstIndex { $0.url == selected } : nil
            favorites.remove(path)
            if let index {
                let remaining = filtered
                if remaining.isEmpty {
                    gallery = true
                    showInfo = false
                } else {
                    selected = remaining[min(index, remaining.count - 1)].url
                    rotation = 0
                }
            }
        } else {
            favorites.insert(path)
        }
        UserDefaults.standard.set(Array(favorites), forKey: "favorites")
    }

    func addCustomScript() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = false
        panel.allowedContentTypes = [UTType(filenameExtension: "sh") ?? .data]
        panel.message = "选择你信任的 shell 脚本。执行时会将当前图片路径作为第一个参数，每次运行前需要确认。"
        guard panel.runModal() == .OK, let script = panel.url else { return }
        if !customScripts.contains(script) { customScripts.append(script) }
        UserDefaults.standard.set(customScripts.map(\.path), forKey: "customScripts")
    }

    func runCustomScript(_ script: URL) {
        guard let photo = current, !busy else { return }
        let alert = NSAlert()
        alert.messageText = "运行自定义脚本？"
        alert.informativeText = "脚本：\(script.path)\n图片：\(photo.url.path)\n脚本可修改文件或访问网络，请仅运行你信任的脚本。"
        alert.addButton(withTitle: "运行")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        busy = true
        Task {
            do {
                let result = try await Task.detached {
                    let process = Process()
                    process.executableURL = URL(fileURLWithPath: "/bin/zsh")
                    process.arguments = [script.path, photo.url.path]
                    process.standardOutput = FileHandle.nullDevice
                    process.standardError = FileHandle.nullDevice
                    try process.run()
                    process.waitUntilExit()
                    return process.terminationStatus
                }.value
                if result == 0 { fileStatus = "脚本运行完成" }
                else { error = "脚本退出状态：\(result)" }
            } catch { self.error = error.localizedDescription }
            busy = false
        }
    }

    func addDestination() {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.prompt = "添加文件夹"
        if panel.runModal() == .OK, let folder = panel.url { rememberDestination(folder) }
    }

    private func rememberDestination(_ folder: URL) {
        destinations.removeAll { $0 == folder }
        destinations.insert(folder, at: 0)
        UserDefaults.standard.set(destinations.map(\.path), forKey: "destinations")
    }

    func setDestinationSlot(_ slot: Int, for folder: URL) {
        guard (0...9).contains(slot) else { return }
        guard slot == 0 || !destinationSlots.contains(where: { $0.key != folder.path && $0.value == slot }) else {
            error = "这个快捷键编号已分配给其他文件夹。"
            return
        }
        destinationSlots[folder.path] = slot == 0 ? nil : slot
        UserDefaults.standard.set(destinationSlots, forKey: "destinationSlots")
    }

    func removeDestination(_ folder: URL) {
        destinations.removeAll { $0 == folder }
        setDestinationSlot(0, for: folder)
        _ = recordShortcut(nil, folder: folder, move: false)
        _ = recordShortcut(nil, folder: folder, move: true)
        UserDefaults.standard.set(destinations.map(\.path), forKey: "destinations")
    }

    func removeFromCatalog(_ photo: Photo) {
        guard let index = photos.firstIndex(where: { $0.url == photo.url }) else { return }
        let visible = filtered
        photos.remove(at: index)
        guard selected == photo.url else { return }
        if let i = visible.firstIndex(where: { $0.url == photo.url }), visible.count > 1 {
            selected = visible[i + 1 < visible.count ? i + 1 : i - 1].url
        } else {
            query = ""; onlyFavorites = false
            selected = photos.isEmpty ? nil : photos[min(index, photos.count - 1)].url
        }
        rotation = 0
    }

    func trashCurrent() {
        guard !busy, let photo = current else { return }
        let alert = NSAlert()
        alert.messageText = "将这张图片移到废纸篓？"
        alert.informativeText = photo.url.lastPathComponent
        alert.addButton(withTitle: "移到废纸篓")
        alert.addButton(withTitle: "取消")
        guard alert.runModal() == .alertFirstButtonReturn else { return }
        do {
            try FileManager.default.trashItem(at: photo.url, resultingItemURL: nil)
            removeFromCatalog(photo)
        } catch { self.error = error.localizedDescription }
    }

    func recordShortcut(_ shortcut: RecordedShortcut?, folder: URL, move: Bool) -> Bool {
        let identifier = RecordedShortcut.identifier(folder, move: move)
        if let shortcut {
            if bindings.values.contains(shortcut) { shortcutError = "已用于看图快捷键"; return false }
            if let message = shortcut.validationError { shortcutError = message; return false }
            if let title = shortcut.menuConflict(NSApp?.mainMenu) { shortcutError = "与“\(title)”的快捷键冲突。"; return false }
            if let conflict = recordedShortcuts.first(where: { $0.key != identifier && $0.value == shortcut }) {
                let path = conflict.key.components(separatedBy: "|").dropLast().joined(separator: "|")
                shortcutError = "已分配给“\(URL(fileURLWithPath: path).lastPathComponent)”的\(conflict.key.hasSuffix("|move") ? "移动" : "拷贝")操作。"
                return false
            }
        }
        shortcutError = nil
        recordedShortcuts[identifier] = shortcut
        if let data = try? JSONEncoder().encode(recordedShortcuts) { UserDefaults.standard.set(data, forKey: "recordedShortcuts") }
        return true
    }

    func copyFile(_ photo: Photo? = nil) {
        if photo == nil, let editor = NSApp.keyWindow?.firstResponder as? NSTextView {
            editor.copy(nil)
            return
        }
        guard let photo = photo ?? current else { return }
        NSPasteboard.general.clearContents()
        if NSPasteboard.general.writeObjects([photo.url as NSURL]) {
            clipboardPhoto = photo.url
            fileStatus = "已拷贝，可在 Finder 中粘贴"
        }
    }

    func transferFile(_ photo: Photo? = nil, move: Bool) {
        guard !busy, let photo = photo ?? current else { return }
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = move ? "移动到这里" : "拷贝到这里"
        panel.message = "选择“\(photo.url.lastPathComponent)”的目标文件夹。同名文件不会被覆盖。"
        guard panel.runModal() == .OK, let folder = panel.url else { return }
        transferFile(photo, to: folder, move: move)
    }

    func transferFile(_ photo: Photo? = nil, to folder: URL, move: Bool) {
        guard !busy, let photo = photo ?? current else { return }
        if move && UserDefaults.standard.object(forKey: "confirmMove") as? Bool != false {
            let alert = NSAlert()
            alert.messageText = "移动到「\(folder.lastPathComponent)」？"
            alert.informativeText = "\(photo.url.lastPathComponent) 将从原位置移出。\n\(folder.path)"
            alert.addButton(withTitle: "取消")
            alert.addButton(withTitle: "改为拷贝")
            alert.addButton(withTitle: "确认移动")
            switch alert.runModal() {
            case .alertSecondButtonReturn: transferFile(photo, to: folder, move: false); return
            case .alertThirdButtonReturn: break
            default: return
            }
        }
        rememberDestination(folder)
        busy = true
        let token = request
        Task {
            do {
                _ = try await Task.detached(priority: .userInitiated) {
                    try PhotoFileOperation.transfer(photo.url, to: folder, move: move)
                }.value
                if !move {
                    copiedPhotos[photo.url.path] = folder.path
                    UserDefaults.standard.set(copiedPhotos, forKey: "copiedPhotos")
                }
                guard request == token else { return }
                if move { removeFromCatalog(photo) }
                busy = false
                fileStatus = (move ? "已移动到 " : "已拷贝到 ") + folder.lastPathComponent
            } catch {
                guard request == token else { return }
                busy = false
                self.error = error.localizedDescription
            }
        }
    }
}
