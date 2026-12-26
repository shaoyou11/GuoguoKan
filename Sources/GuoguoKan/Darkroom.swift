import SwiftUI

extension View {
    func hud(_ transparency: Double, _ glass: Bool) -> some View {
        let level = NSWorkspace.shared.accessibilityDisplayShouldReduceTransparency ? 0 : transparency
        let shape = RoundedRectangle(cornerRadius: 16, style: .continuous)
        return self.foregroundStyle(.white)
            .background {
                ZStack {
                    if glass && level > 0 { ControlMaterial(glass: true).opacity(0.7) }
                    Color(white: 0.06).opacity(1 - level)
                }.clipShape(shape).allowsHitTesting(false)
            }
            .overlay(shape.strokeBorder(.white.opacity(0.18)).allowsHitTesting(false))
            .shadow(color: .black.opacity(0.18), radius: 6, y: 3)
            .environment(\.colorScheme,.dark)
    }
}

struct DarkroomBar: View {
    let library: Library
    @AppStorage("topAlpha") var top = 0.58
    @AppStorage("showHeart") var heart = true
    private var folders: some View {
        Menu {
            ForEach(library.destinations, id: \.self) { folder in
                Section(folder.lastPathComponent) {
                    Button("拷贝到 " + folder.lastPathComponent) { library.transferFile(to: folder, move: false) }.help(folder.path)
                    Button("移动到 " + folder.lastPathComponent) { library.transferFile(to: folder, move: true) }.help(folder.path)
                }
            }
            Divider()
            Button("拷贝到其他文件夹…") { library.transferFile(move: false) }
            Button("移动到其他文件夹…") { library.transferFile(move: true) }
            Button("添加常用文件夹…") { library.addDestination() }
            Button("管理文件夹与快捷键…") { library.settings(2) }
        } label: { Image(systemName:"folder.badge.plus") }
        .help("拷贝或移动到文件夹").disabled(library.busy)
    }
    var body: some View {
        GeometryReader { geo in
            HStack(spacing: 10) {
                if geo.size.width > 555, let photo = library.current {
                    HStack(spacing: 10) {
                        Button(action: library.openPanel) { Image(systemName:"folder") }.help("打开")
                        VStack(alignment: .leading,spacing: 1) {
                            Text(photo.url.deletingLastPathComponent().lastPathComponent).font(.caption).foregroundStyle(.secondary)
                            Text(photo.url.lastPathComponent).font(.callout.weight(.medium))
                        }.lineLimit(1).truncationMode(.middle)
                    }.padding(.horizontal,14).frame(height: 42).hud(top,library.glassControls)
                }
                Spacer(minLength: 0)
                HStack(spacing: 15) {
                    StudioToolbar(library: library).compactMenu.labelStyle(.iconOnly)
                    if geo.size.width > 420 {
                        if heart, let photo = library.current { FavoriteButton(library: library,photo: photo) }
                        if let folder = library.destinations.first, geo.size.width > 720 {
                            Button { library.transferFile(to: folder,move:false) } label: {
                                Label(folder.lastPathComponent,systemImage:"doc.on.doc").font(.callout).lineLimit(1).frame(maxWidth:110)
                            }.help("拷贝到 " + folder.path).disabled(library.busy)
                        }
                    }
                    folders
                    if geo.size.width > 350 {
                        Button { library.showInfo.toggle() } label: { Image(systemName:"info.circle") }.help("图片信息")
                        Button { library.settings(3) } label: { Image(systemName:"slider.horizontal.3") }.help("调整透明度")
                    }
                    Button { library.settings(0) } label: { Image(systemName:"gearshape") }.help("设置")
                }.padding(.horizontal,14).frame(height:42).hud(top,library.glassControls)
            }.padding(.leading,80).padding(.trailing,12).padding(.top,8)
                .buttonStyle(.plain).menuStyle(.borderlessButton).menuIndicator(.hidden).font(.system(size:15))
        }.frame(height:52)
    }
}

private struct FilmFrame: View {
    let photo: Photo
    let selected: Bool
    @State private var image: CGImage?
    var body: some View {
        ZStack {
            Color.black.opacity(0.26)
            if let image { Image(decorative:image,scale:1).resizable().scaledToFill() }
        }.frame(width:56,height:42).clipShape(RoundedRectangle(cornerRadius:7))
            .overlay(RoundedRectangle(cornerRadius:7).strokeBorder(selected ? Color.citrus : .clear,lineWidth:2))
            .task(id:photo.url) { image = await ImageLoader.shared.image(photo.url,pixels:144) }
    }
}

struct DarkroomBottom: View {
    let library: Library
    let visible: Bool
    @AppStorage("filmAlpha") var film = 0.52
    @AppStorage("alwaysCount") var count = true
    @State private var width: CGFloat = 0
    @AppStorage("showZoom") var zoom = true
    @Environment(\.accessibilityReduceMotion) private var reduced
    private var history: some View {
        Menu {
            if let photo = library.current { Text(photo.url.lastPathComponent) }
            if let mark = library.returns.first { Button("回到刚才  " + mark.label) { library.goBack(mark) } }
            Section("之前看过") {
                ForEach(library.returns.dropFirst(),id:\.path) { mark in
                    Button(mark.label) { library.goBack(mark) }
                }
            }
            Section("最近文件夹") {
                ForEach(library.positions,id:\.path) { mark in
                    Button(URL(fileURLWithPath:mark.path).deletingLastPathComponent().lastPathComponent + "   " + mark.label) { library.goBack(mark) }
                }
            }
            Button("浏览设置…") { library.settings(0) }
        } label: {
            HStack { Image(systemName:"clock.arrow.circlepath"); Text(library.position).monospacedDigit() }
        }.menuStyle(.borderlessButton).fixedSize().padding(.horizontal,11).frame(height:32)
            .hud(film,library.glassControls).help("查看位置 · 回到刚才")
    }
    private var strip: some View {
        let items = library.filtered
        let index = items.firstIndex(where: { $0.url == library.selected }) ?? 0
        let start = max(0,min(index - 3,items.count - 7))
        return HStack(spacing:6) {
            Button { library.move(-1) } label: { Image(systemName:"chevron.left").frame(width:22,height:42) }
            ForEach(items.dropFirst(start).prefix(7),id:\.url) { photo in
                Button { library.choose(photo) } label: { FilmFrame(photo: photo,selected:photo.url == library.selected) }
                    .help(photo.url.lastPathComponent)
            }
            Button { library.move(1) } label: { Image(systemName:"chevron.right").frame(width:22,height:42) }
        }.padding(8).hud(film,library.glassControls).fixedSize()
    }
    var body: some View {
        HStack(spacing:10) {
            if count || visible { history }
            if visible {
                Spacer(minLength:0)
                ViewThatFits(in:.horizontal) {
                    if library.showNavigation { strip }
                    HStack { Button("上一张") { library.move(-1) }; Button("下一张") { library.move(1) } }
                        .fixedSize().padding(10).hud(film,library.glassControls)
                    Color.clear.frame(width:0,height:1)
                }
                Spacer(minLength:0)
                if zoom && width >= 410 {
                    HStack(spacing:12) {
                        Button { library.zoom("out") } label: { Image(systemName:"minus") }
                        Button("适应") { library.zoom("fit") }
                        Button { library.zoom("in") } label: { Image(systemName:"plus") }
                    }.padding(.horizontal,12).frame(height:32).hud(film,library.glassControls)
                }
            } else { Spacer() }
        }.buttonStyle(.plain).padding(12)
            .onGeometryChange(for: CGFloat.self) { $0.size.width } action: { width = $0 }
            .overlay(alignment:.topLeading) {
                if visible,let photo = library.current { CopyBadge(library:library,photo:photo).offset(x:12,y:-22) }
            }
            .animation(reduced ? nil : .easeOut(duration:0.18),value:visible)
    }
}
