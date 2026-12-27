import AppKit
import SwiftUI

extension Color {
    static let citrus = Color(red: 1, green: 0.52, blue: 0.18)
    static let ink = Color(red: 0.065, green: 0.095, blue: 0.14)
}

struct Welcome: View {
    let library: Library
    let targeted: Bool
    private static let beacon = Bundle.main.url(forResource: "Beacon", withExtension: "png")
        .flatMap { NSImage(contentsOf: $0) }
    @Environment(\.accessibilityReduceMotion) private var reduced

    var body: some View {
        GeometryReader { geo in
            let compact = geo.size.height < 340 || geo.size.width < 400
            let inset = min(64, geo.size.width * 0.068)
            let recent = NSDocumentController.shared.recentDocumentURLs.prefix(8)
            ZStack(alignment: .bottomLeading) {
                Color.ink
                if let beacon = Self.beacon {
                    Image(nsImage: beacon).resizable().scaledToFill()
                        .frame(width: geo.size.width, height: geo.size.height, alignment: .trailing)
                        .scaleEffect(targeted && !reduced ? 1.035 : 1, anchor: .trailing)
                        .clipped().allowsHitTesting(false)
                }
                LinearGradient(colors: [.clear, .black.opacity(compact ? 0.68 : 0.38)],
                               startPoint: .center, endPoint: .bottom)
                VStack(alignment: .leading, spacing: compact ? 8 : 14) {
                    HStack(spacing: compact ? 8 : 13) {
                        Image(systemName: "viewfinder")
                            .font(.system(size: compact ? 24 : 39, weight: .medium))
                            .overlay(Circle().fill(Color.citrus).frame(width: compact ? 9 : 15))
                            .scaleEffect(targeted && !reduced ? 1.12 : 1)
                            .accessibilityHidden(true)
                        Text("特好看").font(.system(size: compact ? 25 : 42, weight: .semibold))
                    }
                    Text(targeted ? "松开即可查看" : "将图片或文件夹拖到这里")
                        .font(.system(size: compact ? 12 : 15)).foregroundStyle(.white.opacity(0.84))
                    HStack(spacing: 16) {
                        Button(action: library.openPanel) {
                            HStack(spacing: 10) {
                                Label("打开", systemImage: "folder").fontWeight(.medium)
                                if geo.size.width >= 340 { Text("⌘O").opacity(0.68) }
                            }.padding(.horizontal, compact ? 14 : 20).frame(height: compact ? 32 : 40)
                                .foregroundStyle(Color.ink).background(Color.citrus, in: Capsule())
                        }.buttonStyle(.plain)
                        if !recent.isEmpty {
                            Menu("最近打开") {
                                ForEach(Array(recent), id: \.self) { url in
                                    Button(url.lastPathComponent) { library.open([url]) }.help(url.path)
                                }
                            }.menuStyle(.borderlessButton).fixedSize()
                        }
                    }.padding(.top, compact ? 0 : 9)
                    if let mark = library.positions.first {
                        Button { library.goBack(mark) } label: {
                            Label("继续查看  " + mark.label, systemImage: "clock.arrow.circlepath")
                                .font(.callout.monospacedDigit()).lineLimit(1).truncationMode(.middle)
                        }.buttonStyle(.plain).foregroundStyle(.white.opacity(0.85))
                    }
                }.padding(.horizontal, inset).padding(.bottom, compact ? 16 : min(64, geo.size.height * 0.105))
            }
            .environment(\.colorScheme, .dark)
            .foregroundStyle(.white)
            .animation(reduced ? nil : .easeOut(duration: 0.28), value: targeted)
        }
    }
}

struct FavoriteButton: View {
    let library: Library
    let photo: Photo
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        let saved = library.favorites.contains(photo.url.path)
        Button {
            library.toggleFavorite(photo)
        } label: {
            Image(systemName: saved ? "star.fill" : "star")
                .foregroundStyle(saved ? Color.citrus : Color.primary)
                .symbolEffect(.bounce, options: .nonRepeating, value: !reduced && saved)
                .accessibilityLabel(saved ? "取消收藏" : "收藏")
        }.help(saved ? "取消收藏" : "收藏")
    }
}

struct LibraryBar: View {
    @Bindable var library: Library
    var body: some View {
        HStack(spacing: 10) {
            HStack {
                Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
                TextField("搜索", text: $library.query).textFieldStyle(.plain)
                if !library.query.isEmpty {
                    Button("清空搜索", systemImage: "xmark.circle.fill") { library.query = "" }
                        .labelStyle(.iconOnly).buttonStyle(.plain)
                }
            }.padding(.horizontal, 10).frame(minWidth: 60, maxWidth: 340, minHeight: 30)
                .background(.primary.opacity(0.06), in: Capsule())
            Spacer(minLength: 0)
            if library.galleryStyle == "waterfall" {
                Stepper("\(library.columns) 列", value: $library.columns, in: 1...6).fixedSize().monospacedDigit()
            }
            Button {
                library.onlyFavorites.toggle()
            } label: {
                Image(systemName: library.onlyFavorites ? "star.fill" : "star")
                    .foregroundStyle(library.onlyFavorites ? Color.citrus : .primary)
            }.buttonStyle(ViewerButtonStyle()).help("仅收藏").accessibilityLabel("仅收藏")
                .accessibilityValue(library.onlyFavorites ? "开" : "关")
        }.padding(.horizontal, 14).padding(.bottom, 6).padding(.top, 48)
    }
}

struct Filmstrip: View {
    let library: Library
    @Environment(\.accessibilityReduceMotion) private var reduced
    var body: some View {
        ScrollViewReader { reader in
            ScrollView {
                LazyVStack(spacing: 10) {
                    ForEach(library.filtered) { photo in
                        Thumbnail(photo: photo, width: 110, imageHeight: 76, selected: library.selected == photo.url)
                            .onTapGesture { library.choose(photo) }
                            .overlay(alignment: .topTrailing) { CopyBadge(library: library, photo: photo) }
                            .id(photo.url)
                    }
                }.padding(8)
            }
            .onChange(of: library.selected, initial: true) { old, selection in
                if let selection {
                    withAnimation(reduced || old == nil ? nil : .easeOut(duration: 0.18)) {
                        reader.scrollTo(selection, anchor: .center)
                    }
                }
            }
        }.frame(width: 126).background(.thinMaterial)
    }
}

struct StudioToolbar: View {
    @Environment(\.colorScheme) private var scheme
    @Bindable var library: Library
    @Environment(\.accessibilityReduceMotion) private var reduced
    @Environment(\.accessibilityReduceTransparency) private var opaque
    @Namespace private var switcher
    private var modes: [(String, String)] {
        [("单图", "photo"), ("自适应网格", "square.grid.2x2"), ("瀑布流", "square.grid.3x2"), ("单列", "rectangle.split.1x2"), ("横排", "rectangle.split.2x1")]
    }
    private var mode: Int {
        if !library.gallery { return 0 }
        switch library.galleryStyle {
        case "grid": return 1
        case "row": return 4
        default: return library.columns == 1 ? 3 : 2
        }
    }
    private func activate(_ index: Int) {
        switch index {
        case 0:
            if let photo = library.filtered.first(where: { $0.url == library.selected }) {
                library.choose(photo)
            }
            return
        case 1: library.galleryStyle = "grid"
        case 4: library.galleryStyle = "row"
        default:
            library.galleryStyle = "waterfall"
            library.columns = index == 3 ? 1 : max(2, library.columns == 1 ? 3 : library.columns)
        }
        library.gallery = true
    }
    private var layouts: some View {
        HStack(spacing: 1) {
            ForEach(modes.indices, id: \.self) { index in
                let item = modes[index]
                Button(item.0, systemImage: item.1) { activate(index) }
                    .help(item.0)
                    .accessibilityAddTraits(mode == index ? .isSelected : [])
                    .background {
                        if mode == index {
                            RoundedRectangle(cornerRadius: 8).fill(Color.citrus.opacity(0.38))
                                .matchedGeometryEffect(id: "mode", in: switcher)
                        }
                    }
            }
        }.padding(2).background(.primary.opacity(0.055), in: RoundedRectangle(cornerRadius: 10))
            .animation(reduced ? nil : .spring(duration: 0.28, bounce: 0.12), value: mode)
    }
    var compactMenu: some View {
        Menu("显示模式", systemImage: modes[mode].1) {
            ForEach(modes.indices, id: \.self) { index in
                Button(modes[index].0, systemImage: modes[index].1) { activate(index) }
            }
            Divider()
            Button("图片信息") { library.showInfo.toggle() }
            Button("缩略图导航") { library.showNavigation.toggle() }
            Button("窗口置顶") { library.pinned.toggle() }
            Button("滚轮切图") { library.scrollNavigation.toggle() }
            if !library.gallery {
                Button("缩小") { library.zoom("out") }
                Button("放大") { library.zoom("in") }
                Button("适合图片大小") { library.autoSize = true; library.zoom("fit") }
                Button("向右旋转") { library.rotation = (library.rotation + 90) % 360 }
            }
        }.menuStyle(.borderlessButton).fixedSize().help("显示模式与图片操作")
    }

    private var actions: some View {
        HStack(spacing: 4) {
            Button("打开", systemImage: "folder") { library.openPanel() }.help("打开（⌘O）")
            layouts
            Divider().frame(height: 15).padding(.horizontal, 4)
            Button("上一张", systemImage: "chevron.left") { library.move(-1) }.help("上一张")
            Text(library.position).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            Button("下一张", systemImage: "chevron.right") { library.move(1) }.help("下一张")
            if let photo = library.current { FavoriteButton(library: library, photo: photo) }
            Button("检查器", systemImage: library.showInfo ? "info.circle.fill" : "info.circle") { library.showInfo.toggle() }.help("图片信息（⌘I）")
            Button("导航栏", systemImage: library.showNavigation ? "sidebar.right.fill" : "sidebar.right") { library.showNavigation.toggle() }.help("缩略图导航")
            if !library.gallery {
                Divider().frame(height: 15).padding(.horizontal, 4)
                Button("缩小", systemImage: "minus.magnifyingglass") { library.zoom("out") }.help("缩小")
                Button("放大", systemImage: "plus.magnifyingglass") { library.zoom("in") }.help("放大")
                Button("适合图片大小", systemImage: "viewfinder") { library.autoSize = true; library.zoom("fit") }.help("适合图片大小")
                Button("旋转", systemImage: "rotate.right") { library.rotation = (library.rotation + 90) % 360 }.help("向右旋转（⌘R）")
            }
            Button("置顶", systemImage: library.pinned ? "pin.fill" : "pin") { library.pinned.toggle() }.help("窗口置顶")
            Button("滚轮切图", systemImage: library.scrollNavigation ? "computermouse.fill" : "computermouse") { library.scrollNavigation.toggle() }
                .help("滚轮切图：\(library.scrollNavigation ? "已开启" : "已关闭")")
                .accessibilityValue(library.scrollNavigation ? "已开启" : "已关闭")
        }.fixedSize()
    }
    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 8) {
                if library.photos.isEmpty {
                    Spacer()
                } else if geo.size.width < 420 {
                    Button("打开", systemImage: "folder") { library.openPanel() }.help("打开（⌘O）")
                    compactMenu
                    Spacer(minLength: 0)
                    if geo.size.width >= 320 {
                        Button("上一张", systemImage: "chevron.left") { library.move(-1) }
                        Button("下一张", systemImage: "chevron.right") { library.move(1) }
                    }
                    if geo.size.width >= 360, let photo = library.current {
                        FavoriteButton(library: library, photo: photo)
                    }
                } else {
                    if geo.size.width >= (library.gallery ? 740 : 860) {
                        Text(library.gallery ? library.current?.url.deletingLastPathComponent().lastPathComponent ?? "概览" : library.current?.url.lastPathComponent ?? "特好看")
                            .font(.system(size: 13, weight: .semibold)).lineLimit(1).truncationMode(.middle)
                            .frame(width: min(200, geo.size.width * 0.16), alignment: .leading)
                    }
                    ScrollView(.horizontal, showsIndicators: false) { actions }
                }
                Button("设置", systemImage: "gearshape") { library.settings(0) }
                    .help("设置（⌘,）")
                    .background { if library.photos.isEmpty { Circle().fill(.black.opacity(0.26)) } }
                    .environment(\.colorScheme, library.photos.isEmpty ? .dark : scheme)
            }
            .font(.system(size: 14, weight: .medium)).labelStyle(.iconOnly).buttonStyle(ViewerButtonStyle())
            .padding(.leading, 82).padding(.trailing, 12).frame(height: 44)
            .background {
                if !library.photos.isEmpty {
                    if library.glassControls && !opaque {
                        Rectangle().fill(.regularMaterial).glassEffect(.regular, in: Rectangle())
                    } else {
                        Color(nsColor: .windowBackgroundColor)
                    }
                }
            }
        }.frame(height: 44)
    }
}
