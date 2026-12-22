import PDFKit

struct CoverColor: Equatable {
    let rgb: Int
    static let blue = CoverColor(rgb: 0x2F74BA)
    static let palette: [(name: String, color: CoverColor)] = [
        ("湖蓝", blue), ("朱砂", CoverColor(rgb: 0xB83232)),
        ("松绿", CoverColor(rgb: 0x276555)), ("黛青", CoverColor(rgb: 0x263F59)),
        ("绛紫", CoverColor(rgb: 0x70425D)), ("赭石", CoverColor(rgb: 0x98552D))
    ]

    var name: String { Self.palette.first { $0.color == self }?.name ?? String(format: "#%06X", rgb) }
    var red: CGFloat { self == .blue ? 0.183 : CGFloat(rgb >> 16) / 255 }
    var green: CGFloat { self == .blue ? 0.454 : CGFloat((rgb >> 8) & 255) / 255 }
    var blueComponent: CGFloat { self == .blue ? 0.730 : CGFloat(rgb & 255) / 255 }
    var color: NSColor { NSColor(srgbRed: red, green: green, blue: blueComponent, alpha: 1) }

    init(rgb: Int) { self.rgb = rgb }
    init?(color: NSColor) {
        guard let c = color.usingColorSpace(.sRGB) else { return nil }
        func byte(_ value: CGFloat) -> Int { Int((min(1, max(0, value)) * 255).rounded()) }
        rgb = byte(c.redComponent) << 16 | byte(c.greenComponent) << 8 | byte(c.blueComponent)
    }

    func matches(_ page: PDFPage?) throws -> Bool {
        guard let ref = page?.pageRef, let space = CGColorSpace(name: CGColorSpace.sRGB),
              let context = CGContext(data: nil, width: 1, height: 1, bitsPerComponent: 8, bytesPerRow: 4,
                space: space, bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue),
              let data = context.data else { throw Problem("无法读取原封面底色。") }
        context.translateBy(x: -300, y: -300)
        context.drawPDFPage(ref)
        let pixel = data.assumingMemoryBound(to: UInt8.self)
        return pixel[3] == 255 && (Int(pixel[0]) << 16 | Int(pixel[1]) << 8 | Int(pixel[2])) == rgb
    }
}

func displayTitle(_ source: String) -> String {
    var title = source.trim
    for pattern in [
        #"(?i)^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}-"#,
        #"(?i)(?:\s*[・·_-](?:繁體豎排|繁体竖排|豎排|竖排|書籤目錄版|书签目录版|題簽版|题签版|無封面|无封面)(?:\s*\(\d+\))?)+$"#,
        #"(?i)\s*[\[【](?:校訂版|校订版|精校版|電子版|电子版|掃描版|扫描版|EPUB|PDF|TXT|DOCX|z-lib[^\]】]*)[\]】]$"#,
    ] {
        title = title.replacingOccurrences(of: pattern, with: "", options: .regularExpression).trim
    }
    if title.isEmpty { return source }
    var openers = [Character]()
    var end = title.endIndex
    for i in title.indices.reversed() {
        switch title[i] {
        case "）": openers.append("（")
        case ")": openers.append("(")
        case "（", "(":
            guard openers.popLast() == title[i] else { return title }
            if openers.isEmpty { end = i }
        default:
            if openers.isEmpty && !title[i].isWhitespace {
                let main = String(title[..<end]).trim
                if main.hasPrefix("《") && main.hasSuffix("》") && main.count > 2 {
                    return String(main.dropFirst().dropLast()).trim
                }
                return main
            }
        }
    }
    return title
}

func credit(_ text: String) -> String? {
    let value = text.filter { !$0.isWhitespace }
    guard
        value.range(
            of: #"^\p{Han}{2,8}(?:選注|选注|編著|编著|編選|编选|校注|譯注|译注|著|撰|編|编)?$"#,
            options: .regularExpression) != nil,
        !["未知", "作者不詳", "作者不详", "佚名", "不詳", "不详", "無名氏", "无名氏", "匿名", "作者"].contains(value)
    else { return nil }
    return value
}

func printedCredit(_ lines: [String]) -> String? {
    var names = Set<String>()
    for (index,line) in lines.enumerated() {
        let s = line.trim
        if let r = s.range(of: #"^作者\s*[:：]\s*"#, options: .regularExpression) {
            var value = String(s[r.upperBound...])
            if index+1 < lines.count, ["選注","选注","編著","编著","編選","编选","校注","譯注","译注"].contains(lines[index+1].trim) {
                value += lines[index+1].trim
            }
            guard let name = credit(value) else { return nil }
            names.insert(name)
        }
    }
    return names.count == 1 ? names.first : nil
}

extension Typecase {
    func cover(_ title: String, author: String?, background: CoverColor?, in ctx: CGContext) {
        ctx.saveGState()
        defer { ctx.restoreGState() }
        if let background {
            ctx.setFillColor(background.color.cgColor)
            ctx.fill(CGRect(x: 0, y: 0, width: 550, height: 778))
        }
        let short = title.count <= 3 && author == nil
        let width: CGFloat = short ? 76 : 95
        let height: CGFloat = short ? 294 : 472
        let rect = CGRect(x: 54, y: 778 - 56 - height, width: width, height: height)
        let ink = CGColor(red: 0.137, green: 0.122, blue: 0.125, alpha: 1)
        ctx.setFillColor(gray: 1, alpha: 1)
        ctx.fill(rect)
        ctx.setStrokeColor(ink)
        ctx.stroke(rect, width: 1.8)
        ctx.setFillColor(ink)
        let top: CGFloat = short ? 94 : 79
        var limit = 56 + height - 24
        if let author {
            let size = min(25, 120 / (1.035 * units(author)))
            let y = limit - size * 1.035 * units(author)
            draw(Run(text: author, y: y, size: size), at: rect.midX, in: ctx)
            limit = y - 34
        }
        let available = limit - top
        let count = min(4, max(1, Int(ceil(units(title) * 21 / available))))
        let length = (title.count + count - 1) / count
        let slot = (width - 12) / CGFloat(count)
        let size = min(55, slot * 0.9, available / (CGFloat(max(1, length)) * 1.035))
        var rest = title[...]
        for j in 0..<count where !rest.isEmpty {
            let part = String(rest.prefix(length))
            rest = rest.dropFirst(length)
            let x = rect.maxX - 6 - (CGFloat(j) + 0.5) * slot
            if short {
                let step = min(74, available / CGFloat(length))
                for (i, c) in part.enumerated() {
                    draw(Run(text: String(c), y: top + CGFloat(i) * step, size: size), at: x, in: ctx)
                }
            } else {
                draw(Run(text: part, y: top, size: size), at: x, in: ctx)
            }
        }
    }
}

extension Converter {
    // Existing editions already have named links and editorial labels. Change
    // only their front matter rather than importing running heads as paragraphs.
    func updateCover(_ url: URL, temp: URL, preview: Bool) throws -> ResultFile? {
        guard let doc = PDFDocument(url: url), !doc.isLocked, doc.allowsCopying,
            let attrs = doc.documentAttributes,
            let creator = attrs[PDFDocumentAttribute.creatorAttribute] as? String,
            ["墨叶 · 古籍排印 1.1", "墨叶 · 古籍排印 1.1.1", "墨叶 · 古籍排印 1.2", "墨叶 · 古籍排印 1.3", "墨叶 · 古籍排印 1.4", "墨叶 · 古籍排印 1.5", Self.creator, "墨叶 · 古籍排印 1.6"].contains(creator),
            let root = doc.outlineRoot, root.numberOfChildren >= 2
        else { return nil }
        let hadCover = root.child(at: 0)?.label == "封面"
        let index = hadCover ? 1 : 0
        guard root.numberOfChildren > index + 1, root.child(at: index)?.label == "目錄",
            root.child(at: index)?.destination?.page === doc.page(at: index),
            let first = root.child(at: index + 1)?.destination?.page,
            let title = attrs[PDFDocumentAttribute.titleAttribute] as? String, !title.trim.isEmpty
        else {
            throw Problem("无法确认墨叶成书的目录或书名，请改用原始电子书。")
        }
        var start = doc.index(for: first)
        let count = doc.pageCount - index + (cover ? 1 : 0)
        guard start > index, start < doc.pageCount else { throw Problem("墨叶成书的正文起始页无效。") }
        // Unbookmarked front matter belongs to the body, not the clickable index.
        if preview {
            while start > index+1, let page = doc.page(at: start-1),
                  !page.annotations.contains(where: { $0.type == "Link" && $0.bounds.width >= 35 && $0.bounds.height > 500 }) {
                try check()
                start -= 1
            }
        }
        // A long heading can span several clickable columns; count its bookmark once.
        func entryCount(_ node: PDFOutline, depth: Int) -> Int {
            guard depth <= 12 else { return 0 }
            var total = 0
            for i in 0..<node.numberOfChildren {
                guard let child = node.child(at:i) else { continue }
                if depth > 0, let layer = Layer(rawValue: child.label ?? ""), layer.stamp { continue }
                total += 1 + entryCount(child,depth:depth+1)
            }
            return total
        }
        let entries = entryCount(root,depth:0) - index - 1
        var ends = 0
        for i in start..<doc.pageCount {
            try check()
            guard let p = doc.page(at: i) else { throw Problem("PDF 第 \(i+1) 页损坏。") }
            ends += p.annotations.filter { $0.type == "Link" && $0.bounds.width >= 30 && $0.bounds.height < 150 }.count
        }
        var warnings = ["已识别墨叶成书，仅调整封面。正文、目录和字体沿用原版；如需换字体或标点、重排或简转繁，请选原始文档。"]
        var labels = [String]()
        var bounds = CGRect(x: 0, y: 0, width: 550, height: 778)
        let changeColor = try !preview && hadCover && cover && !coverColor.matches(doc.page(at: 0))
        let changeCover = hadCover != cover || changeColor
        func drawCover(in ctx: CGContext) throws {
            let fonts = try Typecase()
            let lines = (first.string ?? "").components(separatedBy: .newlines)
            let author = (attrs[PDFDocumentAttribute.authorAttribute] as? String).flatMap(credit)
                ?? printedCredit(lines)
            ctx.beginPDFPage(nil)
            fonts.cover(displayTitle(title), author: author, background: preview ? nil : coverColor, in: ctx)
            ctx.endPDFPage()
            if !fonts.missing.isEmpty {
                warnings.append("封面缺字，已标为 □：\(fonts.missing.sorted().joined(separator:"、"))。")
            }
        }
        if !preview && changeCover {
            guard doc.allowsDocumentAssembly else { throw Problem("此 PDF 不允许增删页面，无法更改封面。") }
            progress(0.45, "调整封面")
            if hadCover {
                root.child(at: 0)?.removeFromParent()
                doc.removePage(at: 0)
            }
            if cover {
                let data = NSMutableData()
                guard let consumer = CGDataConsumer(data: data),
                    let ctx = CGContext(consumer: consumer, mediaBox: &bounds, nil)
                else {
                    throw Problem("无法创建题签页。")
                }
                try drawCover(in: ctx)
                ctx.closePDF()
                guard let page = PDFDocument(data: data as Data)?.page(at: 0), let toc = doc.page(at: 0) else {
                    throw Problem("题签页无法读取。")
                }
                let link = PDFAnnotation(bounds: bounds, forType: .link, withProperties: nil)
                link.destination = PDFDestination(page: toc, at: CGPoint(x: 0, y: 778))
                let border = PDFBorder()
                border.lineWidth = 0
                link.border = border
                page.addAnnotation(link)
                doc.insert(page, at: 0)
                let bookmark = PDFOutline()
                bookmark.label = "封面"
                bookmark.destination = PDFDestination(page: page, at: CGPoint(x: 0, y: 778))
                root.insertChild(bookmark, at: 0)
            }
            doc.documentAttributes?[PDFDocumentAttribute.creatorAttribute] = Self.creator
        }
        try check()
        if preview {
            guard let ctx = CGContext(temp as CFURL, mediaBox: &bounds, nil) else { throw Problem("无法创建预览。") }
            defer { ctx.closePDF() }
            if cover { try drawCover(in: ctx) }
            labels = cover ? ["封面", "目录", "正文"] : ["目录", "正文"]
            for sample in [index, start] {
                guard let page = doc.page(at: sample)?.pageRef else { throw Problem("预览页面损坏。") }
                ctx.beginPDFPage(nil)
                ctx.drawPDFPage(page)
                ctx.endPDFPage()
            }
        } else if !changeCover {
            try FileManager.default.copyItem(at: url.resolvingSymlinksInPath(), to: temp)
        } else {
            guard doc.write(to: temp), let saved = PDFDocument(url: temp), saved.pageCount == count,
                saved.outlineRoot?.child(at: cover ? 1 : 0)?.destination?.page === saved.page(at: cover ? 1 : 0)
            else {
                throw Problem("封面或目录写入失败，未保存成品。")
            }
        }
        try check()
        var result = try save(
            temp, source: url, preview: preview, pages: count, entries: entries,
            warnings: warnings, pairs: ends / 2, labels: labels, existing: true)
        if preview {
            let state = PreviewProgress(indexCount: start-index,bodyCount: doc.pageCount-start)
            result.source = PreviewSource(initial: state,sample: 0,jump: { i,point,_ in
                guard (0..<state.indexCount).contains(i), let page = doc.page(at: index+i) else { return nil }
                let hit = CGPoint(x: point.x,y: 778-point.y)
                let links = page.annotations.filter { $0.type == "Link" && $0.bounds.width >= 35 }
                guard let link = links.first(where: { $0.bounds.contains(hit) }) else { return nil }
                for item in [link] + links.filter({ abs($0.bounds.midX-link.bounds.midX)<1 }) {
                    if let dest = item.destination ?? (item.action as? PDFActionGoTo)?.destination,
                       let p = dest.page, (start..<doc.pageCount).contains(doc.index(for: p)) {
                        return doc.index(for: p)-start
                    }
                }
                return nil
            }) { toc,i,_ in
                guard let page = doc.page(at: (toc ? index : start)+i) else { throw Problem("预览页面损坏。") }
                return (page.thumbnail(of: NSSize(width: 1100,height: 1556),for: .mediaBox),state)
            }
        }
        return result
    }
}
