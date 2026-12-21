import CoreText
import PDFKit

private let sealInk = CGColor(red: 0.59,green: 0.15,blue: 0.09,alpha: 1)

final class Typecase {
    private var fonts = [CTFont]()
    private var cache = [Character:(Int, CGGlyph)]()
    private let face: BodyFace
    private var fallback = Set<Character>()
    var missing = Set<String>()
    init(_ face: BodyFace = .kai) throws {
        self.face = face
        for name in face.resources {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf"),
                  let data = CGDataProvider(url: url as CFURL), let font = CGFont(data)
            else { throw Problem("无法读取内置字库 \(name)，请重新解压完整应用。") }
            fonts.append(CTFontCreateWithGraphicsFont(font, 1, nil, nil))
        }
    }
    var fallbackReport: String? {
        guard !fallback.isEmpty else { return nil }
        return "\(face.title) 缺少 \(fallback.count) 种汉字，已用全字齊楷补排：\(String(fallback.sorted().prefix(12)))。"
    }
    private func glyph(_ c: Character) -> (Int, CGGlyph) {
        if let found = cache[c] { return found }
        let chars = Array(String(c).utf16)
        var ids = [CGGlyph](repeating: 0, count: chars.count)
        if c.unicodeScalars.count == 1 && c != "\u{FFFD}" {
            // Vertical punctuation has custom advances in the original typecase.
            let useFace = face != .kai && c.unicodeScalars.first?.properties.isIdeographic == true
            for (i,f) in fonts.enumerated() {
                if i == 0 && face != .kai && !useFace { continue }
                if CTFontGetGlyphsForCharacters(f, chars, &ids, chars.count), ids[0] != 0 {
                    if useFace && i > 0 { fallback.insert(c) }
                    cache[c] = (i, ids[0])
                    return (i, ids[0])
                }
            }
        }
        missing.insert(c.unicodeScalars.map { String(format: "U+%04X", $0.value) }.joined(separator: "+"))
        let mark = c == "□" ? (0,CGGlyph(0)) : glyph("□")
        cache[c] = mark
        return mark
    }
    func stamp(_ label: String, at x: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        ctx.setStrokeColor(sealInk)
        ctx.stroke(CGRect(x: x-11,y: 669,width: 22,height: 44),width: 0.8)
        ctx.setFillColor(sealInk)
        ctx.translateBy(x: x,y: 707)
        ctx.rotate(by: -.pi/2)
        ctx.scaleBy(x: 15.5,y: 15.5)
        // Editorial labels are ornaments, not extra words in the source text.
        for c in label {
            let (font,id)=glyph(c)
            if let path=CTFontCreatePathForGlyph(fonts[font],id,nil) { ctx.addPath(path); ctx.fillPath() }
            ctx.translateBy(x: 1.035,y: 0)
        }
    }
    func draw(_ run: Run, at x: CGFloat, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if run.link != nil {
            let attr = NSAttributedString(string: run.text,attributes: [
                .font: NSFont.monospacedDigitSystemFont(ofSize: 14,weight: .medium),
                .foregroundColor: NSColor(cgColor: sealInk) ?? NSColor.systemRed
            ])
            let line = CTLineCreateWithAttributedString(attr)
            let box = CTLineGetBoundsWithOptions(line,.useGlyphPathBounds)
            let scale = min(1,33/max(1,box.width))
            ctx.translateBy(x: x,y: 778-(run.y+run.end)/2)
            ctx.scaleBy(x: scale,y: scale)
            ctx.textMatrix = .identity
            ctx.textPosition = CGPoint(x: -box.midX,y: -box.midY)
            CTLineDraw(line,ctx)
            return
        }
        if run.accent { ctx.setFillColor(sealInk) }
        ctx.translateBy(x: x+run.offset, y: 778-run.y)
        ctx.rotate(by: -.pi/2)
        ctx.scaleBy(x: run.size, y: run.size)
        ctx.textMatrix = .identity
        var cursor: CGFloat = 0
        var index = 0
        var ids = [CGGlyph](), points = [CGPoint]()
        func send() {
            if !ids.isEmpty { CTFontDrawGlyphs(fonts[index], ids, points, ids.count, ctx) }
            ids.removeAll(keepingCapacity: true)
            points.removeAll(keepingCapacity: true)
        }
        for c in run.text {
            if !c.isWhitespace {
                let (font,id) = glyph(c)
                if font != index { send(); index = font }
                ids.append(id)
                points.append(CGPoint(x: cursor,y: 0))
            }
            cursor += width(c)*1.035
        }
        send()
    }
}

private func frame(_ ctx: CGContext) {
    ctx.setStrokeColor(gray: 0.15, alpha: 1)
    ctx.setFillColor(gray: 0.15, alpha: 1)
    ctx.stroke(CGRect(x: 21.5, y: 51, width: 507, height: 676), width: 3)
    ctx.stroke(CGRect(x: 26.5, y: 56, width: 497, height: 666), width: 1)
    ctx.setLineWidth(0.45)
    for col in 0..<11 {
        let x = CGFloat(col)*41+72.5
        ctx.move(to: CGPoint(x: x,y: 56))
        ctx.addLine(to: CGPoint(x: x,y: 722))
    }
    ctx.strokePath()
    for (y,sign) in [(622.5,-1.0),(155.5,1.0)] {
        ctx.move(to: CGPoint(x: 27,y: y))
        ctx.addLine(to: CGPoint(x: 72.5,y: y))
        ctx.addLine(to: CGPoint(x: 72.5,y: y+9*sign))
        ctx.addLine(to: CGPoint(x: 49.75,y: y+24*sign))
        ctx.addLine(to: CGPoint(x: 27,y: y+9*sign))
        ctx.closePath()
        ctx.fillPath()
    }
}

private func outline(_ plan: Layout, cover: Bool) -> CFDictionary {
    let children = kCGPDFOutlineChildren as String
    func item(_ name: String, _ page: Int) -> NSMutableDictionary {
        [kCGPDFOutlineTitle as String: name, kCGPDFOutlineDestination as String: page+1]
    }
    let offset = cover ? 1 : 0
    let roots = NSMutableArray()
    if cover { roots.add(item("封面",0)) }
    roots.add(item("目錄",offset))
    var ancestors = [(Int, NSMutableDictionary)]()
    for e in plan.entries {
        let node = item(e.title+(e.sub.isEmpty ? "" : "·"+e.sub), offset+plan.index.count+e.page)
        while let last = ancestors.last, last.0 >= e.level { ancestors.removeLast() }
        if let parent = ancestors.last?.1 {
            if let list = parent[children] as? NSMutableArray { list.add(node) }
            else { parent[children] = NSMutableArray(object: node) }
        } else { roots.add(node) }
        ancestors.append((e.level,node))
    }
    return [children:roots] as CFDictionary
}

struct PreviewProgress {
    let indexCount: Int
    let bodyCount: Int
    var indexDone = true
    var bodyDone = true
    var complete: Bool { indexDone && bodyDone }
    var extra: (String,Int)?
    var warnings: [String]?
}

struct PreviewSource {
    let initial: PreviewProgress
    let sample: Int
    let image: (Bool,Int,BodyFace) throws -> (NSImage,PreviewProgress)
}

struct ResultFile {
    let url: URL
    let pages: Int
    let entries: Int
    let warnings: [String]
    let pairs: Int
    let labels: [String]
    let existing: Bool
    var source: PreviewSource?
}

struct Converter {
    static let creator = "墨叶 · 古籍排印 1.5"
    let traditional: Bool
    var smart = true
    var cover = true
    var coverColor = CoverColor.blue
    var face = BodyFace.kai
    var check: () throws -> Void = {}
    var progress: (Double, String) -> Void = { _,_ in }

    func convert(_ url: URL, to directory: URL, preview: Bool = false) throws -> ResultFile {
        try check()
        progress(0.01,"读取文档")
        let temp = directory.appendingPathComponent(".\(UUID().uuidString).pdf")
        defer { if FileManager.default.fileExists(atPath: temp.path) { try? FileManager.default.removeItem(at: temp) } }
        if url.pathExtension.lowercased()=="pdf", let result=try updateCover(url,temp: temp,preview: preview) {
            return result
        }
        let book = try Book.read(url, traditional: traditional, check: check)
        progress(0.15,"编排版面")
        let plan = try Layout(book,smart: smart,preview: preview,check: check)
        var fonts = try Typecase(face)
        var activeFace = face
        let titleFonts = cover && face != .kai ? try Typecase() : fonts
        var bounds = CGRect(x: 0,y: 0,width: 550,height: 778)
        let runningTitle = displayTitle(plan.title)
        let author = printedCredit(book.lines.prefix(20).map(\.text)) ?? book.author
        var meta = [kCGPDFContextTitle as String: book.title, kCGPDFContextCreator as String: Self.creator]
        if let author { meta[kCGPDFContextAuthor as String] = author }
        guard let ctx = CGContext(temp as CFURL, mediaBox: &bounds, meta as CFDictionary) else {
            throw Problem("无法创建 PDF，请检查输出目录权限和磁盘空间。")
        }
        let sample = preview ? min(plan.sample-plan.index.count,plan.readyBody-1) : 0
        let importWarnings = book.warnings
        var coverMissing = Set<String>()
        func report() -> [String] {
            var warnings = importWarnings
            if plan.provisional { warnings.append("超长段落已分段预览，断行和页码请以完整导出为准。") }
            if let report = fonts.fallbackReport { warnings.append(report) }
            let missing = fonts.missing.union(coverMissing)
            if !missing.isEmpty {
                let codes = missing.sorted().prefix(16).joined(separator: "、")
                warnings.append("可用字库缺少 \(missing.count) 种字形，已标为 □，未猜补：\(codes)。")
            }
            return warnings
        }
        func snapshot() -> PreviewProgress {
            var state = PreviewProgress(indexCount: plan.readyIndex,bodyCount: plan.readyBody,
                                        indexDone: plan.indexDone,bodyDone: plan.bodyDone)
            if let j = plan.notesPage, j < state.bodyCount, j != sample { state.extra = ("注释",j) }
            else if let j = plan.dualPage, j < state.bodyCount, j != sample { state.extra = ("夹注",j) }
            state.warnings = report()
            return state
        }
        var indices = preview ? [plan.index.count+sample,0] : Array(0..<plan.count)
        var labels = [plan.poemPage.map { $0 < plan.readyBody } == true ? "诗词" : "正文","目录"]
        if preview, let (label,j) = snapshot().extra {
            indices.append(j+plan.index.count)
            labels.append(label)
        }
        var anchors = Set<String>()
        var duplicates = false
        if cover {
            labels.insert("封面",at: 0)
            ctx.beginPDFPage(nil)
            titleFonts.cover(runningTitle, author: author, background: preview ? nil : coverColor, in: ctx)
            coverMissing = titleFonts.missing
            if !preview { ctx.setDestination("p0" as CFString,for: bounds) }
            ctx.endPDFPage()
        }
        func drawLeaf(_ i: Int, in ctx: CGContext) {
            let toc = i < plan.index.count
            let page = toc ? (preview ? plan.indexLeaf(i) : plan.index[i]) : plan.content[i-plan.index.count]
            ctx.beginPDFPage(nil)
            if !preview { ctx.addDestination("p\(i)" as CFString, at: CGPoint(x: 0,y: 778)) }
            frame(ctx)
            for (k,column) in page.columns.enumerated() {
                let x = 503-CGFloat(k)*41
                if column.stamp { fonts.stamp(column.layer.rawValue,at: x,in: ctx) }
                for r in column.runs {
                    fonts.draw(r, at: x, in: ctx)
                    if let id=r.link, !preview {
                        let here=(r.definition ? "n" : "r")+String(id)
                        let there=(r.definition ? "r" : "n")+String(id)
                        if !anchors.insert(here).inserted { duplicates=true }
                        ctx.addDestination(here as CFString,at: CGPoint(x: 0,y: 778))
                        ctx.setDestination(there as CFString,for: CGRect(x: x-18,y: 778-r.end,width: 36,height: r.end-r.y))
                    }
                }
                if let target = column.target, !preview {
                    if let sub=column.indexTarget {
                        ctx.setDestination("p\(sub)" as CFString,for: CGRect(x: x-20,y: 192,width: 40,height: 530))
                        ctx.setDestination("p\(target+plan.index.count)" as CFString,for: CGRect(x: x-20,y: 56,width: 40,height: 136))
                    } else {
                        ctx.setDestination("p\(target+plan.index.count)" as CFString, for: CGRect(x: x-20,y: 56,width: 40,height: 666))
                    }
                }
            }
            func rail(_ s: String, _ y: CGFloat, _ size: CGFloat, _ space: CGFloat) {
                let n = s.count
                let split = units(s)*10>space && n>1
                let parts = split ? [String(s.prefix((n+1)/2)),String(s.dropFirst((n+1)/2))] : [s]
                let scale = min(split ? 16 : size,space/(max(1,parts.map(units).max() ?? 1)*1.035))
                for (j,label) in parts.enumerated() {
                    fonts.draw(Run(text: label,y: y,size: scale),at: split ? (j==0 ? 59 : 40.5) : 49.75,in: ctx)
                }
            }
            rail(runningTitle,198,21.5,135)
            rail(page.section,350,14,105)
            if let kind=page.columns.first(where: { $0.layer != .plain })?.layer {
                fonts.draw(Run(text: kind.rawValue,y: 466,size: 13,accent: true),at: 49.75,in: ctx)
            }
            rail(number(toc ? i+1 : i-plan.index.count+1),516,13,74)
            if !preview {
                ctx.setDestination("p0" as CFString, for: CGRect(x: 27,y: 440,width: 45,height: 183))
                ctx.setDestination("p\(page.back)" as CFString,for: CGRect(x: 27,y: 155,width: 45,height: 285))
            }
            ctx.endPDFPage()
        }
        do {
            for (n,i) in indices.enumerated() {
                try check()
                if n % max(1,indices.count/100) == 0 {
                    progress(0.25+0.72*Double(n)/Double(indices.count),"写入 \(n+1) / \(indices.count) 页")
                }
                autoreleasepool { drawLeaf(i,in: ctx) }
            }
            if !preview { CGPDFContextSetOutline(ctx, outline(plan,cover: cover)) }
        } catch { ctx.closePDF(); throw error }
        ctx.closePDF()
        try check()
        guard preview || (!duplicates && anchors.count==plan.pairs*2) else { throw Problem("注号与注释数量不符，请核对原文或关闭「智能排版」。") }
        guard let doc = CGPDFDocument(temp as CFURL), doc.numberOfPages == indices.count+(cover ? 1 : 0) else {
            throw Problem("PDF 写入不完整，请检查剩余空间后重试。")
        }
        var result = try save(temp,source: url,preview: preview,pages: plan.count+(cover ? 1 : 0),
                        entries: plan.itemCount,warnings: report(),pairs: plan.pairs,labels: labels)
        if preview {
            // Retain the layout and typecase, not a bitmap or PDF for every leaf.
            result.source = PreviewSource(initial: snapshot(),sample: sample) { toc,pageIndex,choice in
                try check()
                if toc {
                    if pageIndex >= plan.readyIndex { try plan.extendIndex(through: pageIndex+1,check: check) }
                } else { try plan.extendBody(through: pageIndex,check: check) }
                guard (0..<(toc ? plan.readyIndex : plan.readyBody)).contains(pageIndex) else {
                    throw Problem("预览页码超出范围。")
                }
                if activeFace != choice {
                    fonts = try Typecase(choice)
                    activeFace = choice
                }
                let i = toc ? pageIndex : plan.index.count+pageIndex
                var box = CGRect(x: 0,y: 0,width: 550,height: 778)
                let data = NSMutableData()
                guard (0..<plan.count).contains(i), let consumer = CGDataConsumer(data: data),
                      let context = CGContext(consumer: consumer,mediaBox: &box,nil)
                else { throw Problem("无法创建翻页预览。") }
                drawLeaf(i,in: context)
                context.closePDF()
                guard let pdf = PDFDocument(data: data as Data), let page = pdf.page(at: 0) else {
                    throw Problem("无法读取翻页预览。")
                }
                return (page.thumbnail(of: NSSize(width: 1100,height: 1556),for: .mediaBox),snapshot())
            }
        }
        return result
    }

    func save(_ temp: URL,source url: URL,preview: Bool,pages: Int,entries: Int,warnings: [String],
              pairs: Int,labels: [String],existing: Bool = false) throws -> ResultFile {
        let directory = temp.deletingLastPathComponent()
        let suffix = existing ? (cover ? "・題簽版" : "・無封面") : (traditional ? "・繁體豎排" : "・豎排")
        var stem = url.deletingPathExtension().lastPathComponent
        while stem.utf8.count > 212 { stem.removeLast() }
        if preview { stem = UUID().uuidString }
        for copy in 1...9999 {
            let name = stem+suffix+(copy == 1 ? "" : " (\(copy))")+".pdf"
            let dest = directory.appendingPathComponent(name)
            if renamex_np(temp.path,dest.path,UInt32(RENAME_EXCL)) == 0 {
                return ResultFile(url: dest,pages: pages,entries: entries,warnings: warnings,pairs: pairs,labels: labels,existing: existing)
            }
            if errno != EEXIST { throw Problem("无法保存：\(String(cString: strerror(errno)))。请换用可写的本地目录。") }
        }
        throw Problem("同名文件过多，请选择其他目录。")
    }
}
