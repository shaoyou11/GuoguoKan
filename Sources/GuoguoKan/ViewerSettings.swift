import AppKit
import SwiftUI

struct FolderNavigationIcon: View {
    let forward: Bool
    var body: some View {
        Image(nsImage: symbol)
    }
    private var symbol: NSImage {
        let image = NSImage(size: NSSize(width: 20, height: 18), flipped: false) { _ in
            NSImage(systemSymbolName: "folder", accessibilityDescription: nil)?.draw(in: NSRect(x: 0, y: 0, width: 20, height: 18))
            NSImage(systemSymbolName: forward ? "arrow.right" : "arrow.left", accessibilityDescription: nil)?.draw(in: NSRect(x: 6, y: 3, width: 8, height: 8))
            return true
        }
        image.isTemplate = true
        return image
    }
}

struct CopyDestinationMenu: View {
    @Bindable var library: Library
    let photo: Photo?
    var body: some View {
        Menu("拷贝到", systemImage: "folder.badge.plus") {
            Button("选择文件夹…") { library.transferFile(photo, move: false) }

            ForEach(library.destinations, id: \.self) { folder in
                DestinationButton(library: library, folder: folder, move: false, photo: photo)
            }
            Divider()
            Button("添加常用文件夹…", systemImage: "plus") { library.addDestination() }
            Button("设置文件夹快捷键…") { library.settings(2) }
        }.disabled(photo == nil || library.busy)
    }
}

struct CopyBadge: View {
    @Bindable var library: Library
    let photo: Photo
    var body: some View {
        if let destination = library.copiedPhotos[photo.url.path] {
            Label("已拷贝", systemImage: "checkmark.circle.fill")
                .font(.caption2).padding(5).background(.regularMaterial, in: Capsule())
                .help("已成功拷贝到：\(destination)").padding(4)
        } else if library.clipboardPhoto == photo.url {
            Label("已放入剪贴板", systemImage: "doc.on.clipboard")
                .font(.caption2).padding(5).background(.regularMaterial, in: Capsule()).padding(4)
        }
    }
}

struct ViewerSettings: View {
    @AppStorage("pageEffect") var effect = "slide"
    @AppStorage("wheelFolders") var wheelFolders = false
    @AppStorage("confirmMove") var confirmMove = true
    @AppStorage("hideDelay") var delay = 2.0
    @AppStorage("topAlpha") var top = 0.58
    @AppStorage("filmAlpha") var film = 0.52
    @AppStorage("tipAlpha") var tip = 0.35
    @AppStorage("alwaysCount") var count = true
    @AppStorage("showHeart") var heart = true
    @AppStorage("showZoom") var zoom = true
    private func slider(_ label: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(label).frame(width: 100, alignment: .leading)
            Slider(value: value, in: 0...0.85, step: 0.01)
            Text(value.wrappedValue, format: .percent.precision(.fractionLength(0))).monospacedDigit().frame(width: 48)
        }
    }
    private func cap(_ action: ViewerAction) -> some View {
        VStack(spacing: 6) {
            ShortcutRecorder(value: library.bindings[action.rawValue], accent: action == .next) { library.assign($0, to: action) }
                .frame(width: 122,height: 40)
            Text(action.title).font(.caption).foregroundStyle(.secondary)
        }
    }
    private var keys: some View {
        VStack(alignment: .leading, spacing: 14) {
            HStack {
                VStack(alignment: .leading, spacing: 10) {
                    Text("01   /   NAV").font(.system(.caption,design:.monospaced)).foregroundStyle(Color.citrus)
                    Text("浏览照片").font(.title2)
                    if let photo = library.current { Thumbnail(photo: photo, width: 126, imageHeight: 66, selected: false) }
                }
                Spacer()
                VStack {
                    cap(.previous)
                    HStack { cap(.backFolder); cap(.next); cap(.forwardFolder) }
                }
            }
            Divider()
            HStack {
                Text("02   /   FILE").font(.system(.caption,design:.monospaced)).foregroundStyle(Color.citrus)
                Spacer()
                cap(.clipboard); cap(.copy); cap(.move)
            }
            Spacer()
            HStack {
                Text("点按键帽后按新键，Esc 取消，退格清除。").foregroundStyle(.secondary)
                Spacer()
                Button("恢复默认键位") { library.bindings = ViewerAction.defaults; library.shortcutError = nil }
            }
        }.padding(24).background(Color.white.opacity(0.045), in: RoundedRectangle(cornerRadius: 18))
    }
    @Bindable var library: Library
    var body: some View {
        VStack(alignment: .leading, spacing: 18) {
            HStack {
                Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 40, height: 40)
                Text("特好看").font(.title2.bold())
                Spacer()
                Button("完成") { library.showSettings = false }.keyboardShortcut(.defaultAction)
            }
            Picker("设置", selection: $library.settingsPage) {
                Label("浏览", systemImage: "photo").tag(0)
                Label("快捷键", systemImage: "keyboard").tag(1)
                Label("文件夹", systemImage: "folder").tag(2)
                Label("外观", systemImage: "slider.horizontal.3").tag(3)
                Label("更新", systemImage: "arrow.down.circle").tag(4)
            }.labelsHidden().pickerStyle(.segmented)
            if library.settingsPage == 1 { keys } else { Form {
                if library.settingsPage == 0 {
                    Section("看图") {
                        Toggle("记住每个文件夹的浏览位置", isOn: $library.rememberPosition)
                        Text("再次打开文件夹时继续看。关闭会清除位置记录。").font(.caption).foregroundStyle(.secondary)
                        Toggle("始终显示张数与位置菜单", isOn: $count)
                        Toggle("显示底部缩略图", isOn: $library.showNavigation)
                        Toggle("关闭窗口后在后台待命", isOn: $library.keepInBackground)
                        Text("再次打开图片时直接看图；⌘Q 可完全退出。").font(.caption).foregroundStyle(.secondary)
                        Toggle("自动隐藏看图控件", isOn: $library.autoHideToolbar)
                        Text("鼠标移到顶边或底边显示，离开后自动收起，不改变图片位置。").font(.caption).foregroundStyle(.secondary)
                        Toggle("翻页动画", isOn: $library.animatePhotos)
                        if library.animatePhotos {
                            Picker("切换方式", selection: $effect) {
                                Text("左右滑动").tag("slide")
                                Text("淡入").tag("fade")
                            }.pickerStyle(.segmented)
                        }
                        Toggle("滚轮切换图片", isOn: $library.scrollNavigation)
                        Text("关闭后滚轮不切图；放大后的平移、触控板捏合及 Shift / Command 滚轮缩放仍可使用。").font(.caption).foregroundStyle(.secondary)
                        Toggle("左右滚动切换文件夹", isOn: $wheelFolders).disabled(!library.scrollNavigation)
                        Toggle("窗口随图片大小调整", isOn: $library.autoSize)
                    }
                } else if library.settingsPage == 3 {
                    Section("透明度") {
                        Toggle("玻璃效果", isOn: $library.glassControls)
                        slider("顶部工具栏", $top)
                        slider("底部导航", $film)
                        slider("状态提示", $tip)
                        HStack {
                            Button("轻透") { top = 0.74; film = 0.70; tip = 0.53 }
                            Button("默认") { top = 0.58; film = 0.52; tip = 0.35 }
                            Button("不透明") { top = 0; film = 0; tip = 0 }
                        }
                    }
                    Section("控件") {
                        Toggle("收藏按钮", isOn: $heart)
                        Toggle("缩放按钮", isOn: $zoom)
                        Stepper("隐藏延时  \(delay, specifier: "%.1f") 秒", value: $delay, in: 0.5...10, step: 0.5)
                    }
                } else if library.settingsPage == 2 {
                    Section("快速归档") {
                        Toggle("移动原图前确认", isOn: $confirmMove)
                        Button("添加常用目标文件夹…") { library.addDestination() }
                        Text("点击录入后按下组合键；Esc 取消，退格清除。拷贝与移动可分别设置，旧编号快捷键自动保留。").font(.caption).foregroundStyle(.secondary)
                        if let error = library.shortcutError { Text(error).foregroundStyle(.red).font(.callout).accessibilityLabel("快捷键冲突：\(error)") }
                        ForEach(library.destinations, id: \.self) { folder in
                            VStack(alignment: .leading) {
                                HStack {
                                    Text(folder.lastPathComponent).lineLimit(1)
                                    Spacer()
                                    Button("移除", role: .destructive) { library.removeDestination(folder) }
                                }
                                HStack {
                                    Text("拷贝")
                                    ShortcutRecorder(value: library.recordedShortcuts[RecordedShortcut.identifier(folder, move: false)]) {
                                        library.recordShortcut($0, folder: folder, move: false)
                                    }.frame(width: 150, height: 28)
                                    Text("移动")
                                    ShortcutRecorder(value: library.recordedShortcuts[RecordedShortcut.identifier(folder, move: true)]) {
                                        library.recordShortcut($0, folder: folder, move: true)
                                    }.frame(width: 150, height: 28)
                                }
                                Text(folder.path).font(.caption2).foregroundStyle(.secondary).textSelection(.enabled)
                            }
                        }
                        Text("检测应用内重复及常见系统冲突；其他软件的全局快捷键占用无法完全检测。").font(.caption).foregroundStyle(.secondary)
                    }
                } else {
                    Section("更新") {
                        Button("检查更新…") { UpdateManager.shared.check() }
                        Toggle("自动检查更新", isOn: Binding(get: { UpdateManager.shared.controller.updater.automaticallyChecksForUpdates }, set: { UpdateManager.shared.controller.updater.automaticallyChecksForUpdates = $0 }))
                        Text("从发布版本获取签名更新，下载后确认安装。请将应用放在本机“应用程序”目录，不要直接从 iCloud 或压缩包运行。").font(.caption).foregroundStyle(.secondary)
                    }
                }
            }.formStyle(.grouped).tint(Color.citrus) }
            if library.settingsPage == 1, let error = library.shortcutError { Text(error).foregroundStyle(Color.citrus) } else { Text("跟随系统的“减少动态效果”和“降低透明度”。").font(.caption).foregroundStyle(.secondary)
            }
        }.padding(24).frame(width: 690, height: 536).background(Color(white:0.105)).preferredColorScheme(.dark).tint(Color.citrus)
    }
}

struct ControlMaterial: NSViewRepresentable {
    let glass: Bool
    func makeNSView(context: Context) -> NSView { NSView() }
    func updateNSView(_ view: NSView, context: Context) {
        let useGlass = glass && !NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency
        if (view.subviews.first is NSGlassEffectView) != useGlass { view.subviews.first?.removeFromSuperview() }
        let effect: NSView
        if useGlass {
            let glassView = (view.subviews.first as? NSGlassEffectView) ?? NSGlassEffectView()
            glassView.style = .clear
            glassView.cornerRadius = 14
            glassView.tintColor = NSColor.white.withAlphaComponent(0.12)
            glassView.effectIsInteractive = true
            effect = glassView
        } else {
            let solid = (view.subviews.first as? NSVisualEffectView) ?? NSVisualEffectView()
            solid.material = .windowBackground
            solid.blendingMode = .withinWindow
            solid.state = .active
            effect = solid
        }
        effect.frame = view.bounds
        effect.autoresizingMask = [.width, .height]
        if effect.superview == nil { view.addSubview(effect) }
    }
}
