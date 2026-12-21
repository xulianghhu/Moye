import SwiftUI
import PDFKit
import UniformTypeIdentifiers

struct Job: Identifiable {
    let id = UUID()
    let url: URL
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
            // Cache only the title slip. The color picker can update the background
            // continuously without reading or laying out the book again.
            guard let ref = page.pageRef,
                  let context = CGContext(data: nil, width: Int(size.width), height: Int(size.height),
                    bitsPerComponent: 8, bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                    bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw Problem("无法绘制题签。") }
            context.scaleBy(x: 2, y: 2)
            context.drawPDFPage(ref)
            guard let slip = context.makeImage() else { throw Problem("无法生成题签预览。") }
            return NSImage(cgImage: slip, size: size)
        }
        guard !images.isEmpty, let source = result.source, result.labels.count == images.count else {
            throw Problem("无法生成预览图。")
        }
        labels = result.labels
        state = source.initial
        for (i,label) in labels.enumerated() {
            if label == "目录" { positions[i] = 0 }
            if label == "正文" || label == "诗词" { positions[i] = source.sample }
        }
    }
}

final class Model: ObservableObject {
    @Published var over = false
    @Published var enlarged = false
    @Published var report = false
    @Published var jobs = [Job]()
    @Published var selection: UUID?
    @Published var folder: URL
    @Published var traditional = UserDefaults.standard.bool(forKey: "traditional")
    @Published var smart = UserDefaults.standard.object(forKey: "smart") as? Bool ?? true
    @Published var cover = UserDefaults.standard.object(forKey: "cover") as? Bool ?? true
    @Published private(set) var face = BodyFace.kai
    @Published private(set) var coverColor: CoverColor = {
        guard let rgb = UserDefaults.standard.object(forKey: "coverRGB") as? Int,
              (0...0xFFFFFF).contains(rgb) else { return .blue }
        return CoverColor(rgb: rgb)
    }()
    @Published var scanning = false
    @Published var working = false
    @Published var stopping = false
    @Published var current: UUID?
    @Published var progress = 0.0
    @Published var status = ""
    @Published var pages: Pages?
    @Published var tab = 0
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

    init() {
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
        panel.title = "选择 PDF 输出目录"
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
                    self.alert = result.files.isEmpty ? "未找到支持的文档。请选择 EPUB、TXT、DOCX 或文字版 PDF。" : "这些文档已在队列中。"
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
        selection = id
        sampleFlag.stop()
        let token = StopFlag()
        sampleFlag = token
        let settings = traditional, intelligent = smart, includeCover = cover, typeface = face
        tab = 0
        turning = false
        changingFace = false
        enlarged = false
        pages = nil
        previewError = ""
        guard let url = selected?.url ?? Bundle.main.url(forResource: "江南小記", withExtension: "txt") else { return }
        queue.async {
            autoreleasepool {
                do {
                    let c = Converter(traditional: settings, smart: intelligent, cover: includeCover, face: typeface, check: token.check)
                    let pages = try Pages(c.convert(url, to: FileManager.default.temporaryDirectory, preview: true))
                    DispatchQueue.main.async {
                        guard token === self.sampleFlag else { return }
                        self.pages = pages
                        if self.face != typeface && !pages.file.existing { self.repaint() }
                    }
                } catch is CancellationError {
                    return
                } catch {
                    DispatchQueue.main.async { if token === self.sampleFlag { self.previewError = error.localizedDescription } }
                }
            }
        }
    }

    func turn(_ delta: Int) {
        let target = tab
        guard !turning, !busy, let range = pages?.range(at: target) else { return }
        let page = range.page+delta
        guard page >= 0 && (page < range.total || (!range.done && page == range.total)) else { return }
        repaint(turn: (target,page))
    }

    private func repaint(turn: (Int,Int)? = nil) {
        guard let current = pages, let source = current.file.source else { return }
        paintFlag.stop()
        let paint = StopFlag(), choice = face, token = sampleFlag
        paintFlag = paint
        changingFace = turn == nil
        turning = true
        queue.async {
            autoreleasepool {
                do {
                    try token.check()
                    var updated = current
                    func draw(_ slot: Int, _ page: Int) throws {
                        try paint.check()
                        try token.check()
                        let (image,state) = try source.image(updated.labels[slot]=="目录",page,choice)
                        updated.images[slot] = image
                        updated.state = state
                    }
                    if let (target,page) = turn {
                        try draw(target,page)
                        updated.positions[target] = page
                        if updated.state.bodyCount != current.state.bodyCount,
                           let toc = current.labels.firstIndex(of: "目录") {
                            try draw(toc,current.positions[toc] ?? 0)
                        }
                    } else {
                        for (slot,page) in current.positions { try draw(slot,page) }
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
                    let result = updated
                    DispatchQueue.main.async {
                        guard token === self.sampleFlag, paint === self.paintFlag else { return }
                        self.pages = result
                        self.turning = false
                        self.changingFace = false
                    }
                } catch {
                    DispatchQueue.main.async {
                        guard token === self.sampleFlag, paint === self.paintFlag else { return }
                        self.turning = false
                        self.changingFace = false
                        if turn == nil { self.pages = nil; self.previewError = error.localizedDescription }
                        self.enlarged = false
                        self.alert = error.localizedDescription
                    }
                }
            }
        }
    }

    func changeSetting() {
        UserDefaults.standard.set(traditional, forKey: "traditional")
        UserDefaults.standard.set(smart, forKey: "smart")
        UserDefaults.standard.set(cover, forKey: "cover")
        clearResults()
        select(selection)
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

    func chooseColor(_ color: CoverColor) {
        guard cover, !busy else { return }
        tab = 0
        guard color != coverColor else { return }
        coverColor = color
        #if !UI_TEST
        UserDefaults.standard.set(color.rgb, forKey: "coverRGB")
        #endif
        if !status.isEmpty || jobs.contains(where: { $0.output != nil || $0.error != nil }) { clearResults() }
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
        if pending.isEmpty { for i in jobs.indices { jobs[i].output = nil } }
        let list = pending
        let token = StopFlag()
        batchFlag = token
        let settings = traditional, intelligent = smart, includeCover = cover, directory = folder
        let color = coverColor, typeface = face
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
                    let converter = Converter(traditional: settings, smart: intelligent, cover: includeCover, coverColor: color, face: typeface, check: token.check) { value,message in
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
                self.status = (self.stopping ? "已停止 · " : "") + "已生成 \(done) 份 PDF" + (errors == 0 ? "" : " · \(errors) 份失败")
                self.stopping = false
            }
        }
    }
}
