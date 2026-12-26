import AppKit
import SwiftUI

struct RecordedShortcut: Codable, Equatable {
    let key: String
    let modifiers: UInt
    var flags: NSEvent.ModifierFlags { NSEvent.ModifierFlags(rawValue: modifiers) }
    var label: String {
        (flags.contains(.control) ? "⌃" : "") + (flags.contains(.option) ? "⌥" : "") + (flags.contains(.shift) ? "⇧" : "") + (flags.contains(.command) ? "⌘" : "") + (Self.arrows[key] ?? key.uppercased())
    }
    var swiftModifiers: EventModifiers {
        var result: EventModifiers = []
        if flags.contains(.command) { result.insert(.command) }
        if flags.contains(.option) { result.insert(.option) }
        if flags.contains(.shift) { result.insert(.shift) }
        if flags.contains(.control) { result.insert(.control) }
        return result
    }
    static func identifier(_ folder: URL, move: Bool) -> String { folder.path + (move ? "|move" : "|copy") }
    static func read() -> [String: RecordedShortcut] {
        if let data = UserDefaults.standard.data(forKey: "recordedShortcuts"), let result = try? JSONDecoder().decode([String: RecordedShortcut].self, from: data) { return result }
        let slots = UserDefaults.standard.dictionary(forKey: "destinationSlots") as? [String: Int] ?? [:]
        var result: [String: RecordedShortcut] = [:]
        for (path, slot) in slots where (1...9).contains(slot) {
            for move in [false, true] {
                let flags: NSEvent.ModifierFlags = move ? [.command, .option, .shift] : [.command, .option]
                result[identifier(URL(fileURLWithPath: path), move: move)] = .init(key: String(slot), modifiers: flags.rawValue)
            }
        }
        return result
    }
    var validationError: String? {
        guard key.count == 1, key.unicodeScalars.allSatisfy({ $0.value >= 33 && $0.value < 127 }) else { return "请使用字母、数字或标点键。" }
        guard flags.contains(.command) || flags.contains(.control) else { return "快捷键需要包含 Command 或 Control。" }
        if flags == .command && "acvxyzqwhmoinrgf0123456789,+-=".contains(key) { return "与应用或系统已有快捷键冲突，请换一组。" }
        if flags == [.command, .shift] && "cmozgs".contains(key) { return "与现有菜单快捷键冲突，请换一组。" }
        if flags.contains(.command) && key == "q" { return "此组合用于退出或锁定系统，不能分配。" }
        if flags == [.command, .option] && "hwm".contains(key) { return "与系统窗口快捷键冲突，请换一组。" }
        return nil
    }
    @MainActor
    func menuConflict(_ menu: NSMenu?) -> String? {
        for item in menu?.items ?? [] {
            if ["拷贝到常用目录", "移动到常用目录"].contains(item.title) { continue }
            if item.keyEquivalent.lowercased() == key && item.keyEquivalentModifierMask.intersection([.command, .control, .option, .shift]) == flags { return item.title }
            if let found = menuConflict(item.submenu) { return found }
        }
        return nil
    }
}

struct ShortcutRecorder: NSViewRepresentable {
    let value: RecordedShortcut?
    var accent = false
    let record: (RecordedShortcut?) -> Bool
    func makeNSView(context: Context) -> RecorderButton { RecorderButton() }
    func updateNSView(_ view: RecorderButton, context: Context) {
        view.accent = accent
        view.record = record
        view.savedTitle = value?.label ?? "录入快捷键"
        if view.monitor == nil { view.title = view.savedTitle }
    }
}

final class RecorderButton: NSButton {
    var accent = false
    override var intrinsicContentSize: NSSize { NSSize(width: 96, height: 32) }
    override func draw(_ dirtyRect: NSRect) {
        let hot = accent || monitor != nil
        let base = bounds.insetBy(dx: 2, dy: 1)
        NSColor.black.withAlphaComponent(0.55).setFill()
        NSBezierPath(roundedRect: base, xRadius: 8, yRadius: 8).fill()
        var top = base
        top.size.height -= isHighlighted ? 1 : 4
        if !isFlipped { top.origin.y += isHighlighted ? 1 : 4 }
        let shape = NSBezierPath(roundedRect: top, xRadius: 8, yRadius: 8)
        let color = hot ? NSColor.systemOrange : NSColor(white: 0.28, alpha: 1)
        NSGradient(starting: color, ending: color.blended(withFraction: 0.23, of: .black) ?? color)?.draw(in: shape, angle: 90)
        NSColor.white.withAlphaComponent(0.22).setStroke()
        shape.stroke()
        let attributes: [NSAttributedString.Key:Any] = [.foregroundColor: hot ? NSColor.black : NSColor.white,
            .font: NSFont.systemFont(ofSize: title.count == 1 ? 18 : 12, weight: .medium)]
        let size = title.size(withAttributes: attributes)
        title.draw(at: NSPoint(x: top.midX-size.width/2, y: top.midY-size.height/2), withAttributes: attributes)
    }
    private static weak var active: RecorderButton?
    var record: ((RecordedShortcut?) -> Bool)?
    var savedTitle = "录入快捷键"
    var monitor: Any?
    override init(frame: NSRect) {
        super.init(frame: frame)
        bezelStyle = .rounded
        target = self
        action = #selector(beginRecording)
        toolTip = "点击后按组合键；Esc 取消；退格清除。"
    }
    required init?(coder: NSCoder) { fatalError("init(coder:) has not been implemented") }
    @objc private func beginRecording() {
        Self.active?.stopRecording()
        stopRecording()
        Self.active = self
        title = "按下组合键…"
        monitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { [weak self] event in
            guard let self, event.window === window else { return event }
            if event.keyCode == 53 { stopRecording(); return nil }
            let flags = event.modifierFlags.intersection([.command, .control, .shift, .option])
            if [51, 117].contains(event.keyCode), flags.isEmpty {
                if record?(nil) == true { stopRecording() }
                return nil
            }
            let shortcut = RecordedShortcut.capture(event)
            if record?(shortcut) == true { stopRecording() }
            else { title = "冲突，请重录…" }
            return nil
        }
    }
    private func stopRecording() {
        if let monitor { NSEvent.removeMonitor(monitor) }
        monitor = nil
        if Self.active === self { Self.active = nil }
        title = savedTitle
    }
    override func viewWillMove(toWindow newWindow: NSWindow?) {
        if newWindow == nil { stopRecording() }
        super.viewWillMove(toWindow: newWindow)
    }
}

enum ViewerAction: String, CaseIterable {
    case previous, next, backFolder, forwardFolder, clipboard, copy, move
    var title: String {
        switch self {
        case .previous: "上一张"
        case .next: "下一张"
        case .backFolder: "上一个文件夹"
        case .forwardFolder: "下一个文件夹"
        case .clipboard: "放入剪贴板"
        case .copy: "拷贝到文件夹…"
        case .move: "移动到文件夹…"
        }
    }
    static let defaults: [String: RecordedShortcut] = [
        "previous": .init(key: "\u{F700}", modifiers: 0),
        "next": .init(key: "\u{F701}", modifiers: 0),
        "backFolder": .init(key: "\u{F702}", modifiers: 0),
        "forwardFolder": .init(key: "\u{F703}", modifiers: 0),
        "clipboard": .init(key: "c", modifiers: NSEvent.ModifierFlags.command.rawValue),
        "copy": .init(key: "c", modifiers: NSEvent.ModifierFlags([.shift,.command]).rawValue),
        "move": .init(key: "m", modifiers: NSEvent.ModifierFlags([.shift,.command]).rawValue)
    ]
    static func load() -> [String: RecordedShortcut] {
        guard let data = UserDefaults.standard.data(forKey: "viewerKeys") else { return defaults }
        return (try? JSONDecoder().decode([String: RecordedShortcut].self, from: data)) ?? defaults
    }
    @MainActor func run(_ model: Library) {
        switch self {
        case .previous: model.move(-1)
        case .next: model.move(1)
        case .backFolder: model.moveFolder(-1)
        case .forwardFolder: model.moveFolder(1)
        case .clipboard: model.copyFile()
        case .copy: model.transferFile(move: false)
        case .move: model.transferFile(move: true)
        }
    }
}

extension RecordedShortcut {
    static let arrows = ["\u{F700}":"↑","\u{F701}":"↓","\u{F702}":"←","\u{F703}":"→"]
    static func capture(_ event: NSEvent) -> Self {
        let arrows: [UInt16:String] = [126:"\u{F700}",125:"\u{F701}",123:"\u{F702}",124:"\u{F703}"]
        return Self(key: arrows[event.keyCode] ?? (event.charactersIgnoringModifiers ?? "").lowercased(),
                    modifiers: event.modifierFlags.intersection([.command,.shift,.control,.option]).rawValue)
    }
}

@MainActor extension Library {
    func assign(_ key: RecordedShortcut?, to action: ViewerAction) -> Bool {
        shortcutError = nil
        if let key, bindings[action.rawValue] != key {
            if let other = ViewerAction.allCases.first(where: { bindings[$0.rawValue] == key }) {
                shortcutError = "已用于「\(other.title)」"; return false
            }
            if recordedShortcuts.values.contains(key) { shortcutError = "已用于常用文件夹"; return false }
            let simple = key.flags.isEmpty && (RecordedShortcut.arrows[key.key] != nil ||
                (key.key.count == 1 && "abcdefghijklmnopqrstuvwxyz0123456789".contains(key.key)))
            if !ViewerAction.defaults.values.contains(key) && !simple {
                if let error = key.validationError { shortcutError = error; return false }
                if let menu = key.menuConflict(NSApp?.mainMenu) { shortcutError = "已用于「\(menu)」"; return false }
            }
        }
        bindings[action.rawValue] = key
        return true
    }
}
