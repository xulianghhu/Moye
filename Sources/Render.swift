import CoreText
import PDFKit

private let sealInk = CGColor(red: 0.59,green: 0.15,blue: 0.09,alpha: 1)
private let woodRed = CGColor(red: 0.722,green: 0.196,blue: 0.141,alpha: 1)
private let woodInk = CGColor(red: 0.149,green: 0.141,blue: 0.129,alpha: 1)
private let woodLight = CGColor(gray: 0.41,alpha: 1)

final class Typecase {
    private var fonts = [CTFont]()
    private var cache = [Character:(Int, CGGlyph)]()
    private var stops = [Character:CGGlyph]()
    private let face: BodyFace
    private var fallback = Set<Character>()
    var missing = Set<String>()
    init(_ face: BodyFace = .kai, style: Punctuation = .original) throws {
        self.face = face
        for name in face.resources + (style == .original ? [] : ["InkWood"]) {
            guard let url = Bundle.main.url(forResource: name, withExtension: "ttf"),
                  let data = CGDataProvider(url: url as CFURL), let font = CGFont(data)
            else { throw Problem("无法读取内置字库 \(name)，请重新解压完整应用。") }
            fonts.append(CTFontCreateWithGraphicsFont(font, 1, nil, nil))
        }
        if style != .original, let marks = fonts.last {
            let needed = quotationMarks.union(redStops).union("…—《》【】（）()〔〕")
            for c in needed {
                var code = c.utf16.first!, id = CGGlyph()
                guard CTFontGetGlyphsForCharacters(marks,&code,&id,1), id != 0 else {
                    throw Problem("\(style.title)字库不完整，请重新解压应用。")
                }
                stops[c] = id
            }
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
        if run.wood { ctx.setFillColor(woodInk) }
        if run.invisible { ctx.setTextDrawingMode(.invisible) }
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
        var bookStart: CGFloat?
        let waves = run.wood && !run.invisible && run.text.contains("《") && run.text.contains("》")
        func wave(from start: CGFloat, to end: CGFloat) {
            let steps = max(1,Int(((end-start)*4).rounded()))
            let step = (end-start)/CGFloat(steps)
            ctx.setLineWidth(0.021)
            ctx.setStrokeColor(woodLight)
            ctx.move(to: CGPoint(x: start,y: -0.554))
            for j in 0..<steps {
                ctx.addQuadCurve(to: CGPoint(x: start+CGFloat(j+1)*step,y: -0.554),
                                 control: CGPoint(x: start+(CGFloat(j)+0.5)*step,y: j%2==0 ? -0.49 : -0.618))
            }
            ctx.strokePath()
        }
        var previous: Character?
        for c in run.text {
            if !c.isWhitespace {
                if run.quote || (run.wood && !quotationMarks.contains(c) && useStop(c,after: previous)),
                   var mark = stops[c], let font = fonts.last {
                    send()
                    ctx.saveGState()
                    if redStops.contains(c) { ctx.setFillColor(woodRed) }
                    else {
                        ctx.setFillColor(woodLight)
                        if waves && c == "《" {
                            bookStart = cursor+advance(c,true)*1.035
                            ctx.setTextDrawingMode(.invisible)
                        } else if c == "》", let start = bookStart {
                            ctx.setTextDrawingMode(.invisible)
                            wave(from: start,to: cursor)
                            bookStart = nil
                        }
                    }
                    var point = CGPoint(x: cursor,y: 0)
                    CTFontDrawGlyphs(font,&mark,&point,1,ctx)
                    ctx.restoreGState()
                } else {
                    let (font,id) = glyph(c)
                    if font != index { send(); index = font }
                    ids.append(id)
                    points.append(CGPoint(x: cursor,y: 0))
                }
            }
            if !run.quote { cursor += advance(c,run.wood,after: previous)*1.035 }
            previous = c
        }
        send()
        if run.wave { wave(from: 0,to: cursor) }
    }
}

private func frame(_ ctx: CGContext, fold: CGFloat? = nil) {
    ctx.setStrokeColor(gray: 0.15, alpha: 1)
    ctx.setFillColor(gray: 0.15, alpha: 1)
    if let fold {
        // The media box cuts the rail on its axis. Reflect the rules only.
        ctx.saveGState()
        ctx.translateBy(x: fold,y: 0)
        if fold > 0 { ctx.scaleBy(x: -1,y: 1) }
        ctx.translateBy(x: -49.75,y: 0)
    }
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
    if fold != nil { ctx.restoreGState() }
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
    let slip: CoverSlip
    var indexSample = 0
    var plan: Layout?
    var raw: Book?
    var settings: PreviewSettings?
    var jump: ((Int,CGPoint,() throws -> Void) throws -> Int?)?
    let image: (Bool,Int,BodyFace) throws -> (NSImage,PreviewProgress)
}

struct PreviewSettings: Equatable {
    let smart: Bool
    let traditional: Bool
    let style: Punctuation
    let omit: Bool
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

enum OutputFormat: String {
    case pdf = "PDF"
    case epub = "EPUB"
}

struct Converter {
    static let creator = "墨叶 · 古籍排印 1.5.2"
    let traditional: Bool
    var smart = true
    var cover = true
    var coverColor = CoverColor.pine
    var coverEdits = CoverEdits()
    var face = BodyFace.kai
    var style = Punctuation.original
    var halfRail = false
    var omitCopyright = false
    var format = OutputFormat.pdf
    var cachedBook: Book?
    var cachedLayout: Layout?
    var bodyNumber: Int?
    var bodyAnchor: Int?
    var indexAnchor: Int?
    var delta = 0
    var localPosition: Int?
    var previewCheck: (() throws -> Void)?
    var check: () throws -> Void = {}
    var progress: (Double, String) -> Void = { _,_ in }

    func convert(_ url: URL, to directory: URL, preview: Bool = false) throws -> ResultFile {
        try check()
        progress(0.01,"读取文档")
        let temp = directory.appendingPathComponent(".\(UUID().uuidString).pdf")
        defer { if FileManager.default.fileExists(atPath: temp.path) { try? FileManager.default.removeItem(at: temp) } }
        if cachedBook == nil, url.pathExtension.lowercased()=="pdf", let result=try updateCover(url,temp: temp,preview: preview) {
            return result
        }
        let raw = try cachedBook ?? Book.read(url,inspectCopyright: preview || omitCopyright,check: check)
        let book = try raw.prepared(traditional: traditional,omitCopyright: omitCopyright,check: check)
        progress(0.15,"编排版面")
        let plan = try cachedLayout ?? Layout(book,smart: smart,preview: preview,style: style,halfRail: halfRail,check: check)
        let sample: Int
        if let bodyNumber {
            try plan.extendBody(through: bodyNumber,check: check)
            sample = min(bodyNumber,plan.readyBody-1)
        } else {
            sample = try bodyAnchor.map { try plan.bodyPage(near: $0,delta: delta,check: check) } ?? 0
        }
        let indexSample = try plan.indexPage(near: indexAnchor,check: check)
        var fonts = try Typecase(face,style: style)
        var activeFace = face
        let titleFonts = cover && (preview || face != .kai) ? try Typecase() : fonts
        var bounds = CGRect(x: 0,y: 0,width: 550,height: 778)
        let automatic = book.automaticSlip
        let runningTitle = automatic.title
        var slip = coverEdits.applying(to: automatic)
        var meta = [kCGPDFContextTitle as String: book.title, kCGPDFContextCreator as String: Self.creator]
        if let author = automatic.author { meta[kCGPDFContextAuthor as String] = author }
        guard let ctx = CGContext(temp as CFURL, mediaBox: &bounds, meta as CFDictionary) else {
            throw Problem("无法创建 PDF，请检查输出目录权限和磁盘空间。")
        }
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
        var indices = preview ? [plan.index.count+sample,indexSample] : Array(plan.index.indices)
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
            titleFonts.cover(slip.title, author: slip.author,theme: coverColor,preview: preview,in: ctx)
            if preview { slip.missing = titleFonts.missing }
            else { coverMissing = titleFonts.missing }
            if !preview { ctx.setDestination("p0" as CFString,for: bounds) }
            ctx.endPDFPage()
        }
        func drawLeaf(_ i: Int, in ctx: CGContext, body: Leaf? = nil) {
            let toc = i < plan.index.count
            let page = toc ? (preview ? plan.indexLeaf(i) : plan.index[i]) : (body ?? plan.content[i-plan.index.count])
            ctx.beginPDFPage(nil)
            if !preview { ctx.addDestination("p\(i)" as CFString, at: CGPoint(x: 0,y: 778)) }
            let fold = plan.halfRail ? plan.foldedRail(i) : nil
            let verso = localPosition.map { !$0.isMultiple(of: 2) } ?? (fold?.verso == true)
            let center: CGFloat = fold == nil ? 49.75 : (verso ? 550 : 0)
            let right = columnRight(halfRail: fold != nil,verso: verso)
            frame(ctx,fold: fold == nil ? nil : center)
            for (k,column) in page.columns.enumerated() {
                let x = right-CGFloat(k)*41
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
            func rail(_ source: String, _ y: CGFloat, _ size: CGFloat, _ space: CGFloat) {
                let s = style == .vermilion && source.contains("【") ? (Quotations(source,title: true)?.visible ?? source) : source
                let n = s.count
                let split = fold == nil && units(s)*10>space && n>1
                let parts = split ? [String(s.prefix((n+1)/2)),String(s.dropFirst((n+1)/2))] : [s]
                let scale = min(split ? 16 : size,space/(max(1,parts.map(units).max() ?? 1)*1.035))
                for (j,label) in parts.enumerated() {
                    fonts.draw(Run(text: label,y: y,size: scale),at: split ? (j==0 ? 59 : 40.5) : center,in: ctx)
                }
            }
            rail(runningTitle,198,21.5,135)
            rail(localPosition == nil ? (fold?.section ?? page.section) : page.section,350,14,105)
            if let kind = fold == nil ? page.railLayer : fold?.layer {
                fonts.draw(Run(text: kind.rawValue,y: 466,size: 13,accent: true),at: center,in: ctx)
            }
            if localPosition == nil { rail(number(fold?.folio ?? (toc ? i+1 : i-plan.index.count+1)),516,13,74) }
            if !preview {
                let x: CGFloat = fold == nil ? 27 : (verso ? 527.25 : 0)
                let width: CGFloat = fold == nil ? 45 : 22.75
                ctx.setDestination("p0" as CFString, for: CGRect(x: x,y: 440,width: width,height: 183))
                ctx.setDestination("p\(page.back)" as CFString,for: CGRect(x: x,y: 155,width: width,height: 285))
            }
            ctx.endPDFPage()
        }
        let total = preview ? indices.count : plan.count
        func write(_ n: Int, _ i: Int, _ body: Leaf? = nil) throws {
            try check()
            if n % max(1,total/100) == 0 {
                progress(0.25+(format == .epub ? 0.24 : 0.72)*Double(n)/Double(total),"写入 \(n+1) / \(total) 页")
            }
            autoreleasepool { drawLeaf(i,in: ctx,body: body) }
        }
        do {
            for (n,i) in indices.enumerated() { try write(n,i) }
            if !preview {
                try plan.writeBody(check: check) { i,page in
                    let position = plan.index.count+i
                    try write(position,position,page)
                }
                CGPDFContextSetOutline(ctx, outline(plan,cover: cover))
            }
        } catch { ctx.closePDF(); throw error }
        ctx.closePDF()
        try check()
        guard preview || (!duplicates && anchors.count==plan.pairs*2) else { throw Problem("注号与注释数量不符，请核对原文或关闭「智能排版」。") }
        guard let doc = CGPDFDocument(temp as CFURL), doc.numberOfPages == total+(cover ? 1 : 0) else {
            throw Problem("PDF 写入不完整，请检查剩余空间后重试。")
        }
        var result = try save(temp,source: url,preview: preview,pages: plan.count+(cover ? 1 : 0),
                        entries: plan.itemCount,warnings: report(),pairs: plan.pairs,labels: labels)
        if preview {
            // Retain the layout and typecase, not a bitmap or PDF for every leaf.
            result.source = PreviewSource(initial: snapshot(),sample: sample,slip: slip,indexSample: indexSample,
                                          plan: plan,raw: raw,
                                          settings: PreviewSettings(smart: smart,traditional: traditional,style: style,
                                                                    omit: omitCopyright && raw.skipped > 0),
                                          jump: plan.target) { toc,pageIndex,choice in
                let check = previewCheck ?? self.check
                try check()
                if toc {
                    if pageIndex >= plan.readyIndex { try plan.extendIndex(through: pageIndex+1,check: check) }
                } else { try plan.extendBody(through: pageIndex,check: check) }
                guard (0..<(toc ? plan.readyIndex : plan.readyBody)).contains(pageIndex) else {
                    throw Problem("预览页码超出范围。")
                }
                if activeFace != choice {
                    fonts = try Typecase(choice,style: style)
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
        let product = !preview && format == .epub ? temp.deletingPathExtension().appendingPathExtension("epub") : temp
        if product != temp { try Data().write(to: product,options: .withoutOverwriting) }
        defer {
            if product != temp && FileManager.default.fileExists(atPath: product.path) {
                try? FileManager.default.removeItem(at: product)
            }
        }
        if product != temp {
            try fixedEPUB(temp,to: product,pages: pages)
            try check()
        }
        for copy in 1...9999 {
            let name = stem+suffix+(copy == 1 ? "" : " (\(copy))")+"."+product.pathExtension
            let dest = directory.appendingPathComponent(name)
            if renamex_np(product.path,dest.path,UInt32(RENAME_EXCL)) == 0 {
                return ResultFile(url: dest,pages: pages,entries: entries,warnings: warnings,pairs: pairs,labels: labels,existing: existing)
            }
            if errno != EEXIST { throw Problem("无法保存：\(String(cString: strerror(errno)))。请换用可写的本地目录。") }
        }
        throw Problem("同名文件过多，请选择其他目录。")
    }
}
