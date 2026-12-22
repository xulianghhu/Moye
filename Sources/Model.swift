import SwiftUI
import PDFKit
import UniformTypeIdentifiers

struct Job: Identifiable {
    let id = UUID()
    let url: URL
    var coverEdits = CoverEdits()
    var edited: Book?
    var original: Book?
    var undo: Book?
    var output: ResultFile?
    var error: String?
    var state: String {
        if error != nil { return "失败" }
        if let output { return output.warnings.isEmpty ? "已完成" : "需核对" }
        return "等待"
    }
}

private final class StopFlag {
    private let lock = NSLock()
    private var stopped = false
    func stop() { lock.lock(); stopped = true; lock.unlock() }
    func check() throws {
        lock.lock()
        defer { lock.unlock() }
        if stopped { throw CancellationError() }
    }
}

struct Pages {
    let file: ResultFile
    var images: [NSImage]
    var positions: [Int:Int] = [:]
    var labels: [String]
    var state: PreviewProgress
    var localAnchor: Int?
    var localSlip: CoverSlip?
    var automaticSlip: CoverSlip? { localSlip ?? file.source?.slip }

    func range(at tab: Int) -> (page: Int, total: Int, done: Bool)? {
        guard let page = positions[tab] else { return nil }
        return labels[tab] == "目录" ? (page,state.indexCount,state.indexDone) : (page,state.bodyCount,state.bodyDone)
    }

    init(_ result: ResultFile) throws {
        defer { try? FileManager.default.removeItem(at: result.url) }
        guard let doc = PDFDocument(url: result.url) else { throw Problem("预览文件读取失败。") }
        file = result
        images = try (0..<doc.pageCount).map { index in
            guard let page = doc.page(at: index) else { throw Problem("预览页读取失败。") }
            let size = NSSize(width: 1100, height: 1556)
            guard index == 0, result.labels.first == "封面" else {
                return page.thumbnail(of: size, for: .mediaBox)
            }
            return try Self.slipImage(page)
        }
        guard !images.isEmpty, let source = result.source, result.labels.count == images.count else {
            throw Problem("无法生成预览图。")
        }
        labels = result.labels
        state = source.initial
        for (i,label) in labels.enumerated() {
            if label == "目录" { positions[i] = source.indexSample }
            if label == "正文" || label == "诗词" { positions[i] = source.sample }
        }

    }

    static func slipImage(_ page: PDFPage) throws -> NSImage {
        guard let ref = page.pageRef,
              let context = CGContext(data: nil, width: 1100, height: 1556,
                bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Problem("无法绘制题签。") }
        context.scaleBy(x: 2, y: 2)
        context.drawPDFPage(ref)
        guard let slip = context.makeImage() else { throw Problem("无法生成题签预览。") }
        return NSImage(cgImage: slip, size: NSSize(width: 1100, height: 1556))
    }
}

final class Model: ObservableObject {
    @Published var over = false
    @Published var enlarged = false {
        didSet { if !enlarged { showDetail = false } }
    }
    @Published var showDetail = false
    @Published var report = false
    @Published var jobs = [Job]()
    @Published var selection: UUID?
    @Published var folder: URL
    @Published var traditional = UserDefaults.standard.bool(forKey: "traditional")
    @Published var smart = UserDefaults.standard.object(forKey: "smart") as? Bool ?? true
    @Published var cover = UserDefaults.standard.object(forKey: "cover") as? Bool ?? true
    @Published private(set) var face = BodyFace.kai
    @Published private(set) var punctuation: Punctuation
    @Published private(set) var halfRail: Bool
    @Published private(set) var omitCopyright = false
    @Published private(set) var coverColor = CoverColor.saved(.standard)
    @Published private(set) var format = OutputFormat.pdf
    @Published var scanning = false
    @Published var working = false
    @Published var stopping = false
    @Published var current: UUID?
    @Published var progress = 0.0
    @Published var status = ""
    @Published var pages: Pages? {
        didSet {
            if oldValue?.file.url != pages?.file.url || oldValue?.localSlip != pages?.localSlip { refreshSlip() }
        }
    }
    @Published private(set) var customSlip: (image: NSImage, warning: String?)?
    private var slipFlag = StopFlag()
    @Published var columnSelection: ColumnSelection?
    @Published var tab = 0 {
        didSet {
            if tab != oldValue {
                columnSelection = nil
                showDetail = false
            }
        }
    }
    @Published private(set) var turning = false
    @Published private(set) var changingFace = false
    private var paintFlag = StopFlag()
    @Published var previewError = ""
    @Published var alert = ""
    private var sampleFlag = StopFlag()
    private var batchFlag = StopFlag()
    private let queue = DispatchQueue(label: "InkLeaf.render", qos: .userInitiated)
    var selected: Job? { jobs.first { $0.id == selection } }
    var busy: Bool { scanning || working }
    var pending: [Job] { jobs.filter { $0.output == nil } }

    static func styles(_ defaults: UserDefaults) -> (Punctuation,Bool) {
        if defaults.object(forKey: "wood") != nil {
            if defaults.bool(forKey: "wood") { defaults.set(true,forKey: "vermilion") }
            defaults.removeObject(forKey: "wood")
        }
        return (defaults.bool(forKey: "vermilion") ? .vermilion : .original,defaults.bool(forKey: "halfRail"))
    }

    init() {
        #if UI_TEST
        punctuation = .original
        halfRail = false
        #else
        (punctuation,halfRail) = Self.styles(.standard)
        omitCopyright = UserDefaults.standard.bool(forKey: "omitCopyright")
        #endif
        let fm = FileManager.default
        let saved = UserDefaults.standard.url(forKey: "directory")
        folder = saved.flatMap { fm.isWritableFile(atPath: $0.path) ? $0 : nil }
            ?? fm.urls(for: .downloadsDirectory, in: .userDomainMask).first ?? fm.homeDirectoryForCurrentUser
        if let id = UserDefaults.standard.string(forKey: "bodyFace"), let choice = BodyFace(rawValue: id) {
            face = choice
        }
    }

    func pickFiles() {
        guard !busy else { return }
        let panel = NSOpenPanel()
        panel.title = "选择文档或文件夹"
        panel.prompt = "添加"
        panel.canChooseFiles = true
        panel.canChooseDirectories = true
        panel.allowsMultipleSelection = true
        panel.allowedContentTypes = Inputs.formats.compactMap { UTType(filenameExtension: $0) } + [.folder]
        if panel.runModal() == .OK { add(panel.urls) }
    }

    func pickFolder() {
        let panel = NSOpenPanel()
        panel.title = "选择 \(format.rawValue) 输出目录"
        panel.prompt = "选择"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        if panel.runModal() == .OK, let url = panel.url {
            folder = url
            UserDefaults.standard.set(url, forKey: "directory")
        }
    }

    func drop(_ providers: [NSItemProvider]) -> Bool {
        guard !busy else { return false }
        let group = DispatchGroup()
        var urls = [Int:URL]()
        for (i,provider) in providers.enumerated() {
            group.enter()
            provider.loadDataRepresentation(forTypeIdentifier: UTType.fileURL.identifier) { data,_ in
                DispatchQueue.main.async {
                    if let data, let u = URL(dataRepresentation: data, relativeTo: nil), u.isFileURL { urls[i] = u }
                    group.leave()
                }
            }
        }
        group.notify(queue: .main) {
            self.add(urls.sorted { $0.key < $1.key }.map(\.value))
        }
        return true
    }

    func add(_ urls: [URL]) {
        guard !busy else { alert = "正在处理队列，请稍后再添加。"; return }
        scanning = true
        queue.async {
            let result = Inputs(urls)
            DispatchQueue.main.async {
                self.scanning = false
                let known = Set(self.jobs.map { $0.url.resolvingSymlinksInPath().standardizedFileURL })
                let fresh = result.files.filter { !known.contains($0.resolvingSymlinksInPath().standardizedFileURL) }
                if !result.failures.isEmpty { self.alert = result.failures.prefix(6).joined(separator: "\n") }
                else if fresh.isEmpty {
                    self.alert = result.files.isEmpty ? "请选择 EPUB、无 DRM 的 MOBI / AZW / AZW3、TXT、DOCX 或文字版 PDF。" : "这些文档已在队列中。"
                }
                guard !fresh.isEmpty else { return }
                let additions = fresh.map { Job(url: $0) }
                self.jobs += additions
                self.status = ""
                self.select(additions[0].id)
            }
        }
    }

    func remove(_ id: UUID?) {
        guard !busy else { return }
        jobs.removeAll { id == nil || $0.id == id }
        status = ""
        if selected == nil { select(jobs.first?.id) }
    }

    func select(_ id: UUID?) {
        columnSelection = nil
        selection = id
        sampleFlag.stop()
        let token = StopFlag()
        sampleFlag = token
        let settings = traditional, intelligent = smart, includeCover = cover, typeface = face
        tab = 0
        enlarged = false
        let marks = punctuation, folded = halfRail, omit = omitCopyright, edited = selected?.edited
        turning = false
        changingFace = false
        pages = nil
        previewError = ""
        guard let url = selected?.url ?? Bundle.main.url(forResource: "江南小記", withExtension: "txt") else { return }
        queue.async {
            autoreleasepool {
                do {
                    let c = Converter(traditional: settings, smart: intelligent, cover: includeCover, face: typeface,
                                      style: marks, halfRail: folded, omitCopyright: omit, cachedBook: edited, check: token.check)
                    let pages = try Pages(c.convert(url, to: FileManager.default.temporaryDirectory, preview: true))
                    DispatchQueue.main.async {
                        guard token === self.sampleFlag else { return }
                        if !pages.labels.indices.contains(self.tab) { self.tab = includeCover ? 1 : 0 }
                        self.pages = pages
                        if self.face != typeface && !pages.file.existing { self.repaint() }
                    }
                } catch is CancellationError {
                    return
                } catch {
                    DispatchQueue.main.async {
                        if token === self.sampleFlag {
                            self.enlarged = false
                            self.previewError = error.localizedDescription
                        }
                    }
                }
            }
        }
    }

    func turn(_ delta: Int) {
        let target = tab
        guard !turning, !busy, let range = pages?.range(at: target) else { return }
        let page = range.page+delta
        let local = pages?.localAnchor != nil && pages?.labels[target] != "目录"
        guard local || (page >= 0 && (page < range.total || (!range.done && page == range.total))) else { return }
        repaint(turn: (target,page))
    }

    enum PageEdit { case remove(BodyPages), undo, restore }

    func beginColumns() {
        guard !busy, !turning, selected != nil, let pages, pages.file.source?.plan != nil,
              pages.range(at: tab) != nil, pages.labels[tab] != "目录" else { return }
        columnSelection = ColumnSelection()
        if pages.localAnchor != nil { turn(0) }
    }

    var visibleColumns: [(column: BodyColumn, rect: CGRect)] {
        guard !busy, !turning, columnSelection != nil, let pages, pages.localAnchor == nil,
              let page = pages.range(at: tab)?.page, pages.labels[tab] != "目录",
              let plan = pages.file.source?.plan else { return [] }
        return plan.bodyColumns(page)
    }

    func pickColumn(_ point: CGPoint) {
        guard let hit = visibleColumns.first(where: { $0.rect.contains(point) }) else { return }
        columnSelection?.pick(hit.column)
    }

    func editPages(_ action: PageEdit) {
        guard !busy, !turning, let job = selected, let current = pages, let range = current.range(at: tab),
              current.labels[tab] != "目录", let source = current.file.source, let raw = source.raw,
              let settings = source.settings, let plan = source.plan else { return }
        guard current.localAnchor == nil else { turn(0); return }
        if case .remove(let pages) = action, let columns = pages.columns {
            guard columnSelection?.range == columns else { return }
        }
        columnSelection = nil
        let typeface = face, include = cover, folded = halfRail
        let token = sampleFlag, paint = StopFlag()
        paintFlag.stop()
        paintFlag = paint
        turning = true
        queue.async {
            do {
                var next = job
                var target = range.page
                let check = { try token.check(); try paint.check() }
                switch action {
                case .remove(let numbers):
                    next.edited = try raw.removing(numbers,from: plan,settings: settings,check: check)
                    if let columns = numbers.columns { target = columns.lowerBound.page }
                    else { target -= numbers.numbers.count(in: 0..<(range.page+1)) }
                    next.original = job.original ?? raw
                    next.undo = raw
                case .undo:
                    guard let prior = job.undo else { throw Problem("没有可以撤销的删除。") }
                    next.edited = prior
                    next.undo = nil
                case .restore:
                    next.edited = job.original
                    next.original = nil
                    next.undo = nil
                }
                let converter = Converter(traditional: settings.traditional,smart: settings.smart,cover: include,
                    face: typeface,style: settings.style,halfRail: folded,omitCopyright: settings.omit,
                    cachedBook: next.edited,bodyNumber: target,previewCheck: token.check,check: check)
                let proof = try Pages(converter.convert(job.url,to: FileManager.default.temporaryDirectory,preview: true))
                next.output = nil
                next.error = nil
                let result = next
                DispatchQueue.main.async {
                    guard token === self.sampleFlag, paint === self.paintFlag,
                          let index = self.jobs.firstIndex(where: { $0.id == job.id }) else { return }
                    self.turning = false
                    guard !self.busy else { self.alert = "队列正在处理，未修改正文。"; return }
                    let edits = self.jobs[index].coverEdits
                    self.jobs[index] = result
                    self.jobs[index].coverEdits = edits
                    self.status = ""
                    self.tab = proof.labels.firstIndex(where: { ["正文","诗词"].contains($0) }) ?? 0
                    self.pages = proof
                }
            } catch {
                DispatchQueue.main.async {
                    guard token === self.sampleFlag, paint === self.paintFlag else { return }
                    self.turning = false
                    if self.enlarged { NSAlert(error: error).runModal() }
                    else { self.alert = error.localizedDescription }
                }
            }
        }
    }

    func jump(_ point: CGPoint) {
        guard !turning, !busy, let p = pages, p.labels[tab] == "目录", let index = p.positions[tab] else { return }
        repaint(jump: (index,point))
    }

    private func repaint(turn: (Int,Int)? = nil, jump: (Int,CGPoint)? = nil) {
        if turn == nil { columnSelection = nil }
        guard let current = pages, let base = current.file.source else { return }
        paintFlag.stop()
        let paint = StopFlag(), choice = face, token = sampleFlag
        paintFlag = paint
        changingFace = turn == nil && jump == nil
        let folded = halfRail, visible = tab, include = cover
        let settings = PreviewSettings(smart: smart,traditional: traditional,style: punctuation,
                                       omit: omitCopyright && (base.raw?.skipped ?? 0) > 0)
        let url = selected?.url ?? Bundle.main.url(forResource: "江南小記",withExtension: "txt")
        turning = true
        queue.async {
            autoreleasepool {
                do {
                    try token.check()
                    try paint.check()
                    try base.plan?.setRail(folded,check: paint.check)
                    var updated = current
                    var source = base
                    var selectedSlot = visible
                    var destination = turn
                    if let raw = base.raw, let plan = base.plan, let url,
                       let body = current.labels.firstIndex(where: { ["正文","诗词"].contains($0) }),
                       let toc = current.labels.firstIndex(of: "目录"),
                       settings != base.settings || include != (current.labels.first == "封面") ||
                       (current.localAnchor != nil && visible == body) {
                        let old = current.positions[body] ?? 0
                        let anchor = try raw.retained(current.localAnchor ?? plan.content[old].origin,omit: settings.omit)
                        let index = current.positions[toc] ?? 0
                        var converter = Converter(traditional: settings.traditional,smart: settings.smart,cover: include,
                                                  face: choice,style: settings.style,halfRail: folded,omitCopyright: settings.omit,
                                                  cachedBook: raw,previewCheck: token.check,check: { try token.check(); try paint.check() })
                        let far = old >= 8 || current.localAnchor != nil || (raw.lines.last?.origin ?? 0) > 80000 || raw.lines.count > 2000
                        if far && current.labels[visible] == "封面" && include &&
                            settings.traditional == base.settings?.traditional && settings.omit == base.settings?.omit {
                            DispatchQueue.main.async {
                                guard token === self.sampleFlag, paint === self.paintFlag else { return }
                                self.pages?.localAnchor = anchor
                                self.turning = false
                                self.changingFace = false
                                if self.tab != visible { self.repaint() }
                            }
                            return
                        }
                        if far && visible == body && turn == nil && jump == nil &&
                            (settings != base.settings || anchor != plan.content[old].origin) &&
                            include == (current.labels.first == "封面") {
                            converter.cachedBook = raw.excerpt(at: anchor,omit: settings.omit)
                            converter.localPosition = plan.position(old)
                            converter.cover = false
                            let proof = try Pages(converter.convert(url,to: FileManager.default.temporaryDirectory,preview: true))
                            updated.images[body] = proof.images[0]
                            updated.localAnchor = anchor
                            updated.localSlip = nil
                            if include && (settings.traditional != base.settings?.traditional || settings.omit != base.settings?.omit) {
                                // A local excerpt may be thousands of pages away from the printed credit.
                                var opening = Book(title: raw.title,author: raw.author)
                                for i in raw.lines.indices where !settings.omit || !raw.excluded.contains(i) {
                                    opening.lines.append(raw.lines[i])
                                    if opening.lines.count == 20 { break }
                                }
                                let book = try opening.prepared(traditional: settings.traditional,omitCopyright: false,check: paint.check)
                                updated.localSlip = book.automaticSlip
                            }
                            let result = updated
                            DispatchQueue.main.async {
                                guard token === self.sampleFlag, paint === self.paintFlag else { return }
                                self.pages = result
                                self.turning = false
                                self.changingFace = false
                                if self.tab != visible { self.repaint() }
                            }
                            return
                        }
                        if settings == base.settings && include == (current.labels.first == "封面") &&
                            anchor == plan.content[old].origin {
                            updated.localAnchor = nil
                            updated.localSlip = nil
                        } else {
                            converter.indexAnchor = plan.indexOrigin(index)
                            let deferBody = far && (settings != base.settings || current.localAnchor != nil)
                                && (visible != body || include != (current.labels.first == "封面")) && jump == nil
                            if settings == base.settings { converter.cachedLayout = plan }
                            converter.bodyAnchor = deferBody ? nil : anchor
                            converter.delta = turn.map { $0.0 == body ? $0.1-old : 0 } ?? 0
                            updated = try Pages(converter.convert(url,to: FileManager.default.temporaryDirectory,preview: true))
                            if deferBody {
                                updated.localAnchor = anchor
                                if let slot = updated.labels.firstIndex(where: { ["正文","诗词"].contains($0) }) {
                                    updated.images[slot] = current.images[body]
                                }
                            }
                            guard let prepared = updated.file.source else { throw Problem("无法更新预览。") }
                            source = prepared
                            selectedSlot = updated.labels.firstIndex(of: current.labels[visible]) ?? (include ? 1 : 0)
                            if turn?.0 == body { destination = nil }
                        }
                    }
                    if let (index,point) = jump {
                        guard let body = updated.labels.firstIndex(where: { $0 == "正文" || $0 == "诗词" }),
                              let page = try source.jump?(index,point,paint.check) else {
                            DispatchQueue.main.async {
                                if token === self.sampleFlag && paint === self.paintFlag { self.turning = false }
                            }
                            return
                        }
                        destination = (body,page)
                    }
                    func draw(_ slot: Int, _ page: Int) throws {
                        try paint.check()
                        try token.check()
                        let (image,state) = try source.image(updated.labels[slot]=="目录",page,choice)
                        updated.images[slot] = image
                        updated.state = state
                    }
                    if let (target,page) = destination {
                        try draw(target,page)
                        updated.positions[target] = page
                        if jump != nil { updated.localAnchor = nil }
                        if updated.state.bodyCount != current.state.bodyCount,
                           let toc = current.labels.firstIndex(of: "目录") {
                            try draw(toc,current.positions[toc] ?? 0)
                        }
                    } else if source.plan === base.plan && updated.labels == current.labels {
                        for (slot,page) in updated.positions { try draw(slot,page) }
                    }
                    if let (label,page) = updated.state.extra,
                       turn == nil || current.state.extra?.0 != label {
                        try paint.check()
                        let (image,state) = try source.image(false,page,choice)
                        updated.state = state
                        if let slot = updated.labels.firstIndex(where: { $0 == "夹注" || $0 == "注释" }) {
                            updated.labels[slot] = label
                            updated.images[slot] = image
                        } else {
                            updated.labels.append(label)
                            updated.images.append(image)
                        }
                    }
                    let result = updated, targetTab = jump == nil ? (selectedSlot == visible ? nil : selectedSlot) : destination?.0
                    DispatchQueue.main.async {
                        guard token === self.sampleFlag, paint === self.paintFlag else { return }
                        self.pages = result
                        if let targetTab { self.tab = targetTab }
                        else if !result.labels.indices.contains(self.tab) { self.tab = include ? 1 : 0 }
                        self.turning = false
                        self.changingFace = false
                        if result.localAnchor != nil && targetTab == nil && self.tab != visible { self.repaint() }
                    }
                } catch {
                    DispatchQueue.main.async {
                        guard token === self.sampleFlag, paint === self.paintFlag else { return }
                        self.turning = false
                        self.changingFace = false
                        self.columnSelection = nil
                        self.enlarged = false
                        self.alert = error.localizedDescription
                    }
                }
            }
        }
    }

    func changeSetting() {
        #if !UI_TEST
        UserDefaults.standard.set(traditional, forKey: "traditional")
        UserDefaults.standard.set(smart, forKey: "smart")
        UserDefaults.standard.set(cover, forKey: "cover")
        #endif
        if pages?.file.existing == true { clearResults(); select(selection) }
        else { refreshLayout() }
    }

    func chooseFormat(_ value: OutputFormat) {
        guard !busy, value != format else { return }
        format = value
        clearResults()
    }

    func chooseFace(_ choice: BodyFace) {
        guard !busy, choice != face else { return }
        face = choice
        #if !UI_TEST
        UserDefaults.standard.set(choice.id, forKey: "bodyFace")
        #endif
        clearResults()
        if let pages, !pages.file.existing { repaint() }
    }

    func choosePunctuation(_ value: Punctuation) {
        guard !busy, value != punctuation else { return }
        punctuation = value
        #if !UI_TEST
        UserDefaults.standard.set(value == .vermilion,forKey: "vermilion")
        #endif
        refreshLayout()
    }

    func chooseHalfRail(_ value: Bool) {
        guard !busy, value != halfRail else { return }
        halfRail = value
        #if !UI_TEST
        UserDefaults.standard.set(value,forKey: "halfRail")
        #endif
        refreshLayout()
    }

    func chooseCopyright(_ value: Bool) {
        guard !busy, value != omitCopyright else { return }
        omitCopyright = value
        #if !UI_TEST
        UserDefaults.standard.set(value,forKey: "omitCopyright")
        #endif
        refreshLayout()
    }

    private func refreshLayout() {
        clearResults()
        guard pages?.file.existing != true else { return }
        if pages != nil { repaint() } else { select(selection) }
    }

    func chooseTab(_ index: Int) {
        tab = index
        if pages?.localAnchor != nil { repaint() }
    }

    func chooseColor(_ color: CoverColor) {
        guard cover, !busy else { return }
        tab = 0
        guard color != coverColor else { return }
        coverColor = color
        #if !UI_TEST
        color.save(.standard)
        #endif
        refreshSlip()
        if !status.isEmpty || jobs.contains(where: { $0.output != nil || $0.error != nil }) { clearResults() }
    }

    func editCover(_ field: WritableKeyPath<CoverEdits,String?>, _ text: String?, for id: UUID) {
        guard !busy, cover, id == selection, let i = jobs.firstIndex(where: { $0.id == id }) else { return }
        let previous = jobs[i].coverEdits[keyPath: field]?.trim
        let value = text?.trim.isEmpty == true ? (field == \.title ? nil : "") : text
        jobs[i].coverEdits[keyPath: field] = value
        if pages?.labels.first == "封面" { tab = 0 }
        guard previous != value?.trim else { return }
        jobs[i].output = nil
        jobs[i].error = nil
        status = ""
        refreshSlip()
    }

    private func refreshSlip() {
        slipFlag.stop()
        let token = StopFlag()
        slipFlag = token
        let theme = coverColor, edits = selected?.coverEdits ?? CoverEdits()
        guard cover, pages?.labels.first == "封面", let automatic = pages?.automaticSlip,
              !edits.isEmpty || pages?.localSlip != nil || theme != .pine else {
            customSlip = nil
            return
        }
        let slip = edits.applying(to: automatic)
        queue.async {
            do {
                try token.check()
                let proof = try slip.proof(theme)
                DispatchQueue.main.async {
                    if token === self.slipFlag { self.customSlip = proof }
                }
            } catch is CancellationError {
                return
            } catch {
                DispatchQueue.main.async {
                    if token === self.slipFlag { self.alert = error.localizedDescription }
                }
            }
        }
    }

    private func clearResults() {
        for i in jobs.indices { jobs[i].output = nil; jobs[i].error = nil }
        status = ""
    }

    func stop() {
        stopping = true
        batchFlag.stop()
    }

    func start() {
        guard !busy, !jobs.isEmpty else { return }
        columnSelection = nil
        if pending.isEmpty { for i in jobs.indices { jobs[i].output = nil } }
        let list = pending
        let outputFormat = format
        let token = StopFlag()
        batchFlag = token
        let settings = traditional, intelligent = smart, includeCover = cover, directory = folder
        let color = coverColor, typeface = face, marks = punctuation, folded = halfRail, omit = omitCopyright
        working = true
        stopping = false
        progress = 0
        status = "准备排版"
        queue.async {
            for (n,job) in list.enumerated() {
                do {
                    try token.check()
                    DispatchQueue.main.async {
                        self.current = job.id
                        if let i = self.jobs.firstIndex(where: { $0.id == job.id }) { self.jobs[i].error = nil }
                    }
                    let converter = Converter(traditional: settings, smart: intelligent, cover: includeCover, coverColor: color, coverEdits: job.coverEdits, face: typeface, style: marks, halfRail: folded, omitCopyright: omit, format: outputFormat, cachedBook: job.edited, check: token.check) { value,message in
                        DispatchQueue.main.async {
                            self.progress = (Double(n)+value)/Double(list.count)
                            self.status = "\(n+1)/\(list.count) · \(job.url.lastPathComponent) · \(message)"
                        }
                    }
                    let result = try autoreleasepool { try converter.convert(job.url, to: directory) }
                    DispatchQueue.main.async {
                        if let i = self.jobs.firstIndex(where: { $0.id == job.id }) { self.jobs[i].output = result }
                    }
                } catch is CancellationError {
                    break
                } catch {
                    DispatchQueue.main.async {
                        if let i = self.jobs.firstIndex(where: { $0.id == job.id }) { self.jobs[i].error = error.localizedDescription }
                    }
                }
            }
            DispatchQueue.main.async {
                self.current = nil
                self.working = false
                let done = self.jobs.filter { $0.output != nil }.count
                let errors = self.jobs.filter { $0.error != nil }.count
                self.status = (self.stopping ? "已停止 · " : "") + "已生成 \(done) 份 \(outputFormat.rawValue)" + (errors == 0 ? "" : " · \(errors) 份失败")
                self.stopping = false
            }
        }
    }
}
