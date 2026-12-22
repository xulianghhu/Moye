import SwiftUI
import UniformTypeIdentifiers

private let ink = Color(red: 0.11, green: 0.29, blue: 0.26)
private let muted = Color(red: 0.36, green: 0.39, blue: 0.37)
private let paper = Color(red: 0.978, green: 0.973, blue: 0.952)
private let strokeColor = Color.black.opacity(0.10)
private let seal = Color(red: 0.68, green: 0.25, blue: 0.17)

private struct Pill: ButtonStyle {
    var primary = false
    @Environment(\.isEnabled) private var enabled
    func makeBody(configuration: Configuration) -> some View {
        configuration.label
            .font(.system(size: primary ? 14 : 13, weight: .medium))
            .foregroundStyle(primary ? .white : ink)
            .padding(.horizontal, primary ? 20 : 13)
            .frame(height: primary ? 40 : 32)
            .background(primary ? ink : Color.white, in: RoundedRectangle(cornerRadius: 8))
            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(primary ? .clear : strokeColor))
            .opacity(enabled ? (configuration.isPressed ? 0.68 : 1) : 0.42)
    }
}

struct WindowContent: View {
    @ObservedObject var model: Model

    var body: some View {
        HStack(spacing: 0) {
            VStack(alignment: .leading,spacing: 16) {
                header
                queue
                controls
            }
            .padding(24)
            .frame(minWidth: 455, maxWidth: 480, maxHeight: .infinity)
            .background(Color.white)
            Divider()
            preview
                .padding(.horizontal,20).padding(.vertical,14)
                .frame(minWidth: 425, maxWidth: .infinity, maxHeight: .infinity)
                .background(paper)
        }
        .frame(minWidth: 930, minHeight: 665)
        .foregroundStyle(Color(red: 0.12,green: 0.16,blue: 0.15))
        .tint(ink)
        .environment(\.colorScheme, .light)
        .overlay {
            if model.over {
                RoundedRectangle(cornerRadius: 14).fill(ink.opacity(0.08))
                    .overlay(RoundedRectangle(cornerRadius: 14).strokeBorder(ink, lineWidth: 3)).padding(5)
                    .allowsHitTesting(false)
            }
        }
        .onDrop(of: [UTType.fileURL], isTargeted: $model.over, perform: model.drop)
        .alert("墨叶",isPresented: Binding(get: { !model.alert.isEmpty },set: { if !$0 { model.alert = "" } })) {
            Button("好",role: .cancel) {}
        } message: { Text(model.alert) }
        .sheet(isPresented: $model.enlarged) {
            VStack {
                HStack {
                    Text(model.selected?.url.lastPathComponent ?? "排版示例").font(.headline).lineLimit(1)
                    Spacer()
                    if model.pages?.file.existing != true {
                        punctuation.labelsHidden().frame(width: 115)
                        Picker("版心样式",selection: Binding(get: { model.halfRail },set: model.chooseHalfRail)) {
                            Text("完整版心").tag(false)
                            Text("半边版心").tag(true)
                        }.labelsHidden().frame(width: 115).disabled(model.busy)
                        typefaces.frame(width: 180)
                    }
                    pager
                    Button("完成") { model.enlarged = false }.keyboardShortcut(.cancelAction)
                }
                if let p = model.pages, p.images.indices.contains(model.tab) {
                    ScrollView([.horizontal,.vertical]) {
                        pageImage(p).frame(width: 770,height: 1089)
                    }.id("\(model.tab)-\(p.positions[model.tab] ?? 0)")
                } else {
                    ProgressView("正在更新预览…").frame(maxWidth: .infinity,maxHeight: .infinity)
                }
            }.padding(18).frame(width: 830,height: min(900,(NSScreen.main?.visibleFrame.height ?? 800)-120))
        }
        .sheet(isPresented: $model.report) { details }
    }

    private var header: some View {
        HStack(spacing: 11) {
            Image(nsImage: NSApp.applicationIconImage).resizable().frame(width: 52,height: 52)
            VStack(alignment: .leading,spacing: 3) {
                Text("墨叶").font(.system(size: 25,weight: .semibold, design: .serif)).foregroundStyle(ink)
                Text("古籍竖排  ·  本地生成 PDF").font(.system(size: 12)).foregroundStyle(muted)
            }
            Spacer()
            Button(action: model.pickFiles) { Label("添加文档",systemImage: "plus") }
                .buttonStyle(Pill()).disabled(model.busy).help("选择多个文件或文件夹（⌘O）")
        }
    }

    private var queue: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text("转换队列").font(.headline)
                Text("\(model.jobs.count)").font(.system(size: 12,weight: .medium)).foregroundStyle(muted)
                    .padding(.horizontal,7).padding(.vertical,2).background(.black.opacity(0.05),in: Capsule())
                Spacer()
                if model.scanning { ProgressView().controlSize(.small) }
                Button("清空", action: { model.remove(nil) }).buttonStyle(.plain).foregroundStyle(muted)
                    .disabled(model.busy || model.jobs.isEmpty).help("仅移除队列记录，不删除文件")
            }.padding(.bottom,10)
            if model.jobs.isEmpty {
                Button(action: model.pickFiles) {
                    VStack(spacing: 12) {
                        Image(systemName: "tray.and.arrow.down").font(.system(size: 33,weight: .light)).foregroundStyle(ink)
                        Text("拖入文档或文件夹").font(.system(size: 16,weight: .medium))
                        Text("EPUB  /  TXT  /  DOCX  /  文字版 PDF\nKindle：MOBI  /  AZW  /  AZW3（无 DRM）")
                            .multilineTextAlignment(.center).lineSpacing(4).foregroundStyle(muted).font(.system(size: 12))
                    }.frame(maxWidth: .infinity,maxHeight: .infinity).contentShape(Rectangle())
                }.buttonStyle(.plain).disabled(model.busy).help("点击选择多个文档或文件夹")
                    .background(paper.opacity(0.7),in: RoundedRectangle(cornerRadius: 12))
                    .overlay(RoundedRectangle(cornerRadius: 12).strokeBorder(ink.opacity(0.28), style: StrokeStyle(lineWidth: 1,dash: [5,4])))
            } else {
                ScrollView {
                    LazyVStack(spacing: 4) { ForEach(model.jobs) { job in row(job) } }.padding(5)
                }.frame(maxWidth: .infinity,maxHeight: .infinity)
                    .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(strokeColor).allowsHitTesting(false))
            }
        }
    }

    private func row(_ job: Job) -> some View {
        let active = model.selection == job.id
        let running = model.current == job.id
        let color = job.error != nil ? seal : (job.output == nil && !running ? muted : ink)
        return HStack(spacing: 10) {
            Text(job.url.pathExtension.uppercased())
                .font(.system(size: 10,weight: .bold,design: .rounded)).foregroundStyle(ink)
                .frame(width: 43,height: 31).background(ink.opacity(0.08),in: RoundedRectangle(cornerRadius: 6))
            VStack(alignment: .leading,spacing: 4) {
                Text(job.url.lastPathComponent).font(.system(size: 14,weight: .medium)).lineLimit(1).truncationMode(.middle)
                Text(job.error ?? job.output?.url.lastPathComponent ?? job.url.deletingLastPathComponent().lastPathComponent)
                    .font(.system(size: 11)).foregroundStyle(job.error != nil ? seal : muted).lineLimit(1).truncationMode(.middle)
            }.help(job.error ?? job.output?.url.path ?? job.url.path)
            Spacer(minLength: 2)
            Text(running ? "转换中" : job.state).foregroundStyle(job.state == "需核对" ? seal : color).font(.system(size: 12)).fixedSize()
            if let result = job.output {
                Button { NSWorkspace.shared.activateFileViewerSelecting([result.url]) } label: {
                    Image(systemName: "magnifyingglass")
                }.buttonStyle(.plain).help("在访达中显示生成的 PDF")
            }
            Button { model.remove(job.id) } label: { Image(systemName: "xmark").font(.system(size: 11)) }
                .buttonStyle(.plain).disabled(model.busy).foregroundStyle(muted).help("从队列移除")
        }.padding(.horizontal,12).frame(height: 57)
            .background(active ? ink.opacity(0.09) : .clear,in: RoundedRectangle(cornerRadius: 7))
            .contentShape(Rectangle())
            .onTapGesture { if !active && !model.working { model.select(job.id) } }
            .contextMenu {
                Button("在访达中显示原件") { NSWorkspace.shared.activateFileViewerSelecting([job.url]) }
                if let result = job.output {
                    Button("打开 PDF") { open(result.url) }
                }
            }
    }

    private func option(_ title: String, _ value: Binding<Bool>, _ hint: String) -> some View {
        Toggle(isOn: value) {
            Text(title).font(.headline).frame(maxWidth: .infinity,alignment: .leading)
        }.toggleStyle(.switch).controlSize(.small).help(hint)
    }

    private func field(_ title: String) -> some View {
        Text(title).font(.headline).frame(width: 42,alignment: .leading)
    }

    private var controls: some View {
        let fixed = model.pages?.file.existing == true && model.jobs.count == 1
        return VStack(alignment: .leading,spacing: 10) {
            HStack(spacing: 8) {
                field("字体")
                typefaces.labelsHidden().controlSize(.large).frame(maxWidth: .infinity,alignment: .leading)
            }.disabled(model.busy || fixed)
            HStack(spacing: 8) {
                field("标点")
                ForEach(Punctuation.allCases,id: \.self) { style in
                    choice(style.title,active: model.punctuation == style) { model.choosePunctuation(style) }
                }
            }.disabled(model.busy || fixed).help("朱色句读：朱笔圈点，隐藏引号与夹注外括号，保留原文字层。")
            HStack(spacing: 8) {
                field("版心")
                choice("完整版心",active: !model.halfRail) { model.chooseHalfRail(false) }
                choice("半边版心",active: model.halfRail) { model.chooseHalfRail(true) }
            }.disabled(model.busy || fixed).help("半边版心：从目录起两面一叶，正面在左，反面在右。")
            Divider()
            HStack(spacing: 20) {
                option("智能排版",$model.smart,"识别诗词、署名、题序和评注，配对注号可双向跳转。")
                    .onChange(of: model.smart) { _ in model.changeSetting() }
                Divider().frame(height: 16)
                option("简转繁",$model.traditional,"使用系统简繁转换，专名和多义字请核对。")
                    .onChange(of: model.traditional) { _ in model.changeSetting() }
            }.disabled(model.busy || fixed)
            HStack(spacing: 20) {
                option("移除版权页",Binding(get: { model.omitCopyright },set: model.chooseCopyright),
                       "仅在预览和导出中跳过可明确识别的独立版权页或章节，不改原件。")
                    .disabled(fixed)
                Divider().frame(height: 16)
                option("自动封面",$model.cover,"生成彩底白签封面，关闭后从目录开始。")
                    .onChange(of: model.cover) { _ in model.changeSetting() }
            }.disabled(model.busy)
            if model.cover { palette }
            HStack(spacing: 8) {
                field("保存到")
                Button { open(model.folder) } label: {
                    Label(FileManager.default.displayName(atPath: model.folder.path), systemImage: "folder")
                        .lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).foregroundStyle(ink).help(model.folder.path)
                Spacer()
                Button("更改…",action: model.pickFolder).buttonStyle(Pill()).disabled(model.busy)
            }
            Divider()
            HStack(spacing: 14) {
                VStack(alignment: .leading,spacing: 6) {
                    Text(model.status.isEmpty ? "重名自动编号，不覆盖原件" : model.status)
                        .font(.system(size: 12)).foregroundStyle(muted).lineLimit(2).truncationMode(.middle)
                    if model.working { ProgressView(value: model.progress).progressViewStyle(.linear) }
                }
                Spacer(minLength: 0)
                if model.working {
                    Button(model.stopping ? "正在停止…" : "停止",action: model.stop).buttonStyle(Pill()).disabled(model.stopping)
                } else {
                    Button(model.pending.isEmpty && !model.jobs.isEmpty ? "全部重新生成" : "生成 PDF",action: model.start)
                        .buttonStyle(Pill(primary: true)).disabled(model.busy || model.jobs.isEmpty)
                }
            }.frame(height: 42)
        }
    }

    private var punctuation: some View {
        Picker("标点样式",selection: Binding(get: { model.punctuation },set: model.choosePunctuation)) {
            ForEach(Punctuation.allCases,id: \.self) { style in Text(style.title).tag(style) }
        }.disabled(model.busy).help("朱色句读：朱笔圈点，智能排版下编号诗题在正文只显示篇名，目录保留卷篇编号。")
    }

    private func choice(_ title: String, active: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Text(title)
                .font(.system(size: 13, weight: active ? .medium : .regular))
                .lineLimit(1).minimumScaleFactor(0.88)
                .foregroundStyle(active ? Color.white : ink)
                .frame(maxWidth: .infinity, minHeight: 29)
                .background(active ? ink : Color.white, in: RoundedRectangle(cornerRadius: 7))
                .overlay(RoundedRectangle(cornerRadius: 7).strokeBorder(active ? ink : strokeColor))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(active ? .isSelected : [])
    }

    private var typefaces: some View {
        Picker("字体",selection: Binding(get: { model.face },set: model.chooseFace)) {
            ForEach(BodyFace.allCases) { face in Text(face.title).tag(face) }
        }.pickerStyle(.menu).disabled(model.busy)
            .help("更换正文字体，保留当前阅读位置。封面题签不变。")
    }

    private var palette: some View {
        HStack(spacing: 7) {
            field("底色").help("封面底色")
            ForEach(CoverColor.palette, id: \.color.rgb) { item in
                let selected = item.color == model.coverColor
                Button { model.chooseColor(item.color) } label: {
                    Circle().fill(Color(nsColor: item.color.color)).frame(width: 22, height: 22)
                        .overlay {
                            if selected {
                                Image(systemName: "checkmark").font(.system(size: 11, weight: .bold)).foregroundStyle(.white)
                            }
                        }
                        .padding(2)
                        .overlay(Circle().strokeBorder(selected ? Color(nsColor: item.color.color) : .clear, lineWidth: 1))
                }
                .buttonStyle(.plain).help(item.name).accessibilityLabel(item.name)
                .accessibilityAddTraits(selected ? .isSelected : [])
            }
            Text(model.coverColor.name).font(.system(size: 11, design: .monospaced)).foregroundStyle(muted)
            Spacer(minLength: 0)
            ColorPicker("自定义", selection: Binding(
                get: { Color(nsColor: model.coverColor.color) },
                set: { value in
                    guard let color = CoverColor(color: NSColor(value)) else {
                        model.alert = "无法转换为 RGB 颜色，请重新选色。"
                        return
                    }
                    model.chooseColor(color)
                }), supportsOpacity: false)
                .fixedSize().help("使用系统颜色面板选择整批文档的封面底色")
        }.disabled(model.busy)
    }

    private func pageImage(_ pages: Pages) -> some View {
        Image(nsImage: pages.images[model.tab]).resizable()
            .background(pages.labels[model.tab] == "封面" ? Color(nsColor: model.coverColor.color) : .white)
            .overlay {
                GeometryReader { proxy in
                    Color.clear.contentShape(Rectangle()).onTapGesture { point in
                        if pages.labels[model.tab] == "目录" {
                            model.jump(CGPoint(x: point.x*550/proxy.size.width,y: point.y*778/proxy.size.height))
                        } else { model.enlarged = true }
                    }
                }
            }
    }

    private func open(_ url: URL) {
        if !NSWorkspace.shared.open(url) { model.alert = "无法打开 \(url.path)，请确认文件仍在原处。" }
    }

    @ViewBuilder private var pager: some View {
        if let range = model.pages?.range(at: model.tab) {
            let local = model.pages?.localAnchor != nil && model.pages?.labels[model.tab] != "目录"
            HStack(spacing: 16) {
                Button { model.turn(-1) } label: { Label("上一页",systemImage: "chevron.left") }
                    .disabled(range.page == 0 && (!local || model.pages?.localAnchor == 0))
                Text(local ? "局部试排" : "\(range.page+1) / \(range.done ? String(range.total) : "…")").monospacedDigit().foregroundStyle(muted)
                Button { model.turn(1) } label: {
                    HStack(spacing: 5) { Text("下一页"); Image(systemName: "chevron.right") }
                }.disabled(!local && range.done && range.page+1 == range.total)
            }.fixedSize().buttonStyle(.plain).foregroundStyle(ink)
                .font(.system(size: 13,weight: .medium)).disabled(model.turning || model.busy)
        }
    }

    private var previewWarnings: [String] {
        if let output = model.selected?.output { return output.warnings }
        guard let p = model.pages else { return [] }
        var warnings = p.state.warnings ?? p.file.warnings
        if p.localAnchor != nil, let raw = p.file.source?.raw, raw.skipped > 0 {
            warnings.removeAll { $0 == raw.copyrightNotice }
            if model.omitCopyright { warnings.append(raw.copyrightNotice) }
        }
        return warnings
    }

    private var preview: some View {
        VStack(spacing: 9) {
            HStack {
                Text(model.selected == nil ? "排版示例" : "版面预览").font(.system(size: 16,weight: .semibold))
                Spacer()
                if let p = model.pages {
                    Picker("",selection: Binding(get: { model.tab },set: model.chooseTab)) {
                        ForEach(p.labels.indices,id: \.self) { i in Text(p.labels[i]).tag(i) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                    Button { model.enlarged = true } label: { Image(systemName: "arrow.up.left.and.arrow.down.right") }
                        .buttonStyle(.plain).help("放大预览")
                }
            }.frame(height: 32)
            ZStack {
                if let p = model.pages, p.images.indices.contains(model.tab) {
                    pageImage(p).aspectRatio(550/778,contentMode: .fit)
                        .background(.white).shadow(color: .black.opacity(0.13),radius: 9,x: 0,y: 3)
                } else if !model.previewError.isEmpty {
                    VStack(spacing: 12) {
                        Image(systemName: "exclamationmark.triangle").font(.largeTitle).foregroundStyle(seal)
                        Text(model.previewError).multilineTextAlignment(.center).textSelection(.enabled)
                    }
                } else { ProgressView("正在读取并排印开篇…") }
            }.frame(maxWidth: .infinity,maxHeight: .infinity)
            pager
            HStack(spacing: 10) {
                if let p = model.pages, let selected = model.selected {
                    if p.file.existing {
                        Text("成书仅调整封面 · 更改排版请导入原件").foregroundStyle(seal)
                    } else if let output = selected.output {
                        Text("\(output.pages) 页  ·  \(output.entries) 项目录").foregroundStyle(muted)
                    } else if p.localAnchor != nil, let raw = p.file.source?.raw, raw.skipped > 0,
                              p.file.source?.settings?.omit != model.omitCopyright {
                        Text(model.omitCopyright ? "已跳过 \(raw.skipped) 个独立版权页或章节" : "已保留版权页")
                            .foregroundStyle(muted)
                    } else if p.state.complete {
                        Text("\(p.state.indexCount+p.state.bodyCount+(model.cover ? 1 : 0)) 页  ·  \(p.file.entries) 项目录").foregroundStyle(muted)
                    } else {
                        Text("按需预览 · 正文已排 \(p.state.bodyCount) 页 · 目录 \(p.file.entries) 项").foregroundStyle(muted)
                    }
                    Spacer()
                    if let output = selected.output {
                        Button("打开 PDF") { open(output.url) }.buttonStyle(.plain).foregroundStyle(ink)
                    }
                    let n = previewWarnings.count
                    Button(n > 0 ? "需核对 \(n) 项" : "详情") { model.report = true }.buttonStyle(.plain).foregroundStyle(n > 0 ? seal : ink)
                } else if model.selected == nil {
                    Spacer()
                    Text("添加文档后，这里会显示实际排版").foregroundStyle(muted)
                    Spacer()
                }
            }.font(.system(size: 12)).frame(height: 20)
        }
    }

    private var details: some View {
        VStack(alignment: .leading,spacing: 14) {
            Text("排版详情").font(.title2.bold())
            ScrollView {
                VStack(alignment: .leading,spacing: 10) {
                    Text("原件　"+(model.selected?.url.path ?? ""))
                    if let file = model.selected?.output { Text("输出　"+file.url.path) }
                    if let error = model.selected?.error { Text(error).foregroundStyle(seal) }
                    Divider()
                    if let file = model.selected?.output ?? model.pages?.file, file.pairs>0 {
                        Text("已配对 \(file.pairs) 组注号，点击 PDF 中的朱色注号可往返原文和注释。")
                    }
                    let messages = previewWarnings
                    ForEach(messages,id: \.self) { message in Text(message).foregroundStyle(seal) }
                    if model.selected?.output == nil { Text("预览仅检查所示样页的缺字。生成 PDF 后可查看全书结果。") }
                    if model.traditional { Text("系统自动简转繁，专名与多义字请人工核对。") }
                    Text("按文本重排，不还原原图、复杂表格或原页码。点击 PDF 目录跳转，点击版心返回。")
                }.textSelection(.enabled).frame(maxWidth: .infinity,alignment: .leading)
            }
            HStack { Spacer(); Button("完成") { model.report = false }.keyboardShortcut(.cancelAction) }
        }.padding(24).frame(width: 510,height: 320)
    }
}
