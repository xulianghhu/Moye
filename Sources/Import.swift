import Foundation
import PDFKit

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Paragraph {
    var text: String
    var level: Int = 0
    var origin = 0
    var note = false
}

extension String {
    var numberedWork: Bool {
        hasPrefix("卷") && range(of: #"^卷\s*[〇零一二三四五六七八九十百千兩两0-9０-９]+\s*[_＿－-]\s*[〇零一二三四五六七八九十百千兩两0-9０-９]+\s*【"#,options: .regularExpression) != nil
    }
    var volumeHeading: Bool {
        (hasPrefix("卷") || hasPrefix("第")) && range(of: #"^(?:第\s*[〇零一二三四五六七八九十百千兩两0-9０-９]+\s*卷|卷[之第]?\s*[〇零一二三四五六七八九十百千兩两上中下0-9０-９]+)(?:$|[\s：:·　]+[^。！？；]{1,40}$)"#,options: .regularExpression) != nil
    }
}

struct Book {
    var title: String
    var author: String?
    var lines = [Paragraph]()
    var warnings = [String]()
    var hasImages = false
    var omitCopyright = false
    var boundaries = [0]
    var copyrightStarts = Set<Int>()
    var excluded = IndexSet()
    var skipped = 0
    var copyrightNotice: String { "已跳过 \(skipped) 个独立版权页或章节，原文件未修改。" }
    var initialVolume = false
    var initialGenre: Genre?

    func row(at origin: Int) -> Int {
        var low = 0, high = lines.count
        while low < high {
            let mid = (low+high)/2
            if lines[mid].origin <= origin { low = mid+1 } else { high = mid }
        }
        return max(0,low-1)
    }

    func retained(_ origin: Int, omit: Bool) throws -> Int {
        let start = row(at: origin)
        guard omit, excluded.contains(start) else { return origin }
        let kept = (start..<lines.count).first { !excluded.contains($0) } ??
            lines.indices.last { !excluded.contains($0) }
        guard let kept else { throw Problem("移除版权页后没有可排版的文字，请取消勾选。") }
        return lines[kept].origin
    }

    // A temporary proof starts at the reading anchor, not at the book's first leaf.
    func excerpt(at anchor: Int, omit: Bool) -> Book {
        var draft = Book(title: title,author: author)
        var start = row(at: anchor)
        while start > 0 && lines[start].level == 0 && anchor-lines[start-1].origin < 160 &&
                !(omit && excluded.contains(start-1)) { start -= 1 }
        if start > 0, let parent = lines[..<start].last(where: { $0.level == 1 }) {
            draft.initialVolume = parent.text.volumeHeading
            draft.initialGenre = Genre(parent.text)
        }
        var budget = 1200
        for i in start..<lines.count {
            if omit && excluded.contains(i) { continue }
            var line = lines[i]
            if i == start && line.level == 0 && anchor-line.origin >= 160 {
                line.text = String(line.text.dropFirst(anchor-line.origin).prefix(budget))
                line.origin = anchor
            } else { line.text = String(line.text.prefix(budget)) }
            if !line.text.isEmpty { draft.lines.append(line) }
            budget -= line.text.count
            if budget == 0 || draft.lines.count == 80 { break }
        }
        return draft
    }

    // Some books print a second, unlinked contents list before the chapters.
    // Only replace it when the complete list recurs as real headings in order.
    mutating func removePrintedIndex() {
        guard let i = lines.prefix(24).firstIndex(where: {
            ["目录","目錄","contents","tableofcontents"].contains($0.text.filter { !$0.isWhitespace }.lowercased())
        }), i+3 < lines.count else { return }
        var names = [String]()
        for j in (i+1)..<min(lines.count,i+4098) {
            let line = lines[j]
            if line.level > 0 && line.text == names.first && names.count >= 2 {
                var k = 0
                for p in lines[j...] where p.level > 0 {
                    if p.text == names[k] { k += 1 }
                    if k == names.count {
                        func shifted(_ n: Int) -> Int { n <= i ? n : max(i,n-(j-i)) }
                        boundaries = Array(Set(boundaries.map(shifted))).sorted()
                        copyrightStarts = Set(copyrightStarts.filter { !(i..<j).contains($0) }.map(shifted))
                        lines.removeSubrange(i..<j)
                        return
                    }
                }
                return
            }
            guard line.text.utf8.count <= 300, !line.text.contains(where: { "。！？；".contains($0) }) else { return }
            names.append(line.text.replacingOccurrences(of: #"(?:[.…·]{2,}|\s{2,})\s*[0-9０-９]+$"#,with: "",options: .regularExpression).trim)
        }
    }

    mutating func pageBreak(copyright: Bool = false) {
        guard omitCopyright else { return }
        if boundaries.last != lines.count { boundaries.append(lines.count) }
        if copyright { copyrightStarts.insert(lines.count) }
    }

    mutating func pagedText(_ text: String, level: Int = 0) {
        guard omitCopyright, text.contains("\u{c}") else { append(text,level: level); return }
        for (i,part) in text.components(separatedBy: "\u{c}").enumerated() {
            if i > 0 { pageBreak() }
            append(part,level: level)
        }
    }

    static let copyrightTitles: Set<String> = ["版权","版權","版权页","版權頁","版权信息","版權信息","版權資訊","版权声明","版權聲明","copyright","copyrightpage","copyrightinformation"]

    // Require a bounded unit and account for every line. A notice in ordinary
    // prose, a filename or a navigation label alone is not evidence to delete it.
    private mutating func identifyCopyright(pdf: Bool, check: () throws -> Void) throws {
        func compact(_ s: String) -> String { s.filter { !$0.isWhitespace }.lowercased() }
        func titled(_ p: Paragraph) -> Bool { p.text.utf8.count < 100 && Self.copyrightTitles.contains(compact(p.text)) }
        func rights(_ slice: ArraySlice<Paragraph>) -> Bool {
            guard let first = slice.first, slice.count <= 48, first.text.utf8.count <= 480 else { return false }
            let named = titled(first) || copyrightStarts.contains(slice.startIndex)
            let cip = named && compact(first.text).range(of: #"^图书在版编目[（(]cip[）)]数据$"#,options: .regularExpression) != nil
            let translation = named && slice.contains {
                $0.text.utf8.count < 240 && compact($0.text).range(of: #"^著作权合同登记号[:：]?图字[:：]?[0-9-]+号$"#, options: .regularExpression) != nil
            }
            var legal = false, isbn = false, fields = 0
            var registration = false
            for i in slice.indices {
                let p = slice[i]
                guard p.text.utf8.count <= 480 else { return false }
                if i == slice.startIndex && (titled(p) || cip) { continue }
                let s = compact(p.text)
                if cip && s.range(of: #"^中国版本图书馆cip数据核字[（(]\d{4}[）)]第\d+号$"#,options: .regularExpression) != nil {
                    registration = true
                } else if cip && s.range(of: #"^(?:[^。！？]{1,100}出版社[，,]\d{4}(?:[.年]\d{1,2}月?)?|[（(][^。！？]{1,64}[）)]|ⅰ[.．、].*ⅱ[.．、].*ⅲ[.．、].*|如有印装质量问题[，,][^。！？]{1,50}调换。?(?:电话[:：][0-9-]+)?)$"#, options: .regularExpression) != nil {
                    continue
                } else if cip && p.text.trim.range(of: #"^(?:责任编辑|装帧设计|责任印制|出版发行|社\s*址|邮政编码|网\s*址|印\s*刷|经\s*销|字\s*数|开\s*本|印\s*张|印\s*数|版\s*次|印\s*次|书\s*号|定\s*价)[\s:：]+[^。！？!?]{1,80}$"#,options: .regularExpression) != nil {
                    fields += 1
                } else if s.range(of: #"^(?:版权所有|版權所有|侵[权權]必究|保留所有[权權]利|allrightsreserved)[，,。.!！、；;·©]*(?:侵[权權]必究|翻印必究|不得翻印|保留所有[权權]利)?[。.!！]*$|^(?:copyright[:：]?©?|©)(?:[12][0-9]{3}|by)[^。！？]{0,96}[。.]?$|^(?:未经|未經)(?:作者|出版者|出版社|本社|版[权權]人)?(?:许可|許可|授权|授權|同意)[,，]?(?:不得|禁止|严禁|嚴禁)[^。！？]{1,70}。?$"#,options: .regularExpression) != nil {
                    legal = true
                } else if s.range(of: #"^isbn(?:-1[03])?[:：]?[0-9][0-9x-]{8,21}$"#,options: .regularExpression) != nil {
                    isbn = true
                } else if s.range(of: #"^(?:书名|書名|作者|著者|译者|譯者|编者|編者|出版(?:社|者|日期|时间|時間|发行|發行)?|发行|發行|印刷|印次|版次|定价|定價|开本|開本|字数|字數|责任编辑|責任編輯|版[权權](?:所有者|方|人|所有)|publisher|author|publishedby)[:：][^。！？!?]{1,80}$"#,options: .regularExpression) != nil {
                    fields += 1
                } else if translation && p.text.range(of: #"^(?:书\s*名|作\s*者|译\s*者|责任编辑|出版发行)\s+[^。！？!?]{1,80}$"#,options: .regularExpression) != nil {
                    fields += 1
                } else if translation && (s.range(of: #"^(?:著作权合同登记号[:：]?图字[:：]?[0-9-]+号|(?:关注我们的微[博信]|意见反馈微信)[:：]@?[\p{Han}\w.-]{1,50}|(?:(?:simplified|traditional)chineseeditioncopyright©?\d{4}by|thiseditionarrangedwith|through)[a-z&.,'’-]{2,140})$"#,options: .regularExpression) != nil ||
                    (i == slice.startIndex+1 && p.text.range(of: #"(?i)^[a-z][a-z0-9 ,:.'’&-]{1,100} by [a-z .’'-]+$"#,options: .regularExpression) != nil)) {
                    continue
                } else if s != compact(title) && s.range(of: #"^[0-9]{1,4}$"#,options: .regularExpression) == nil {
                    return false
                }
            }
            if cip { return registration && isbn && fields >= 2 }
            if translation { return legal && isbn && fields >= 2 }
            return named ? legal || isbn || fields >= 2 : legal && (isbn || fields >= 2)
        }
        pageBreak()
        for (a,b) in zip(boundaries,boundaries.dropFirst()) {
            try check()
            if rights(lines[a..<b]) {
                excluded.insert(integersIn: a..<b)
                skipped += 1
            } else if !pdf {
                var start: Int? = titled(lines[a]) || copyrightStarts.contains(a) ? a : nil
                for i in (a+1)...b where i == b || lines[i].level > 0 {
                    if let j = start, rights(lines[j..<i]) {
                        excluded.insert(integersIn: j..<i)
                        skipped += 1
                    }
                    start = i < b && (titled(lines[i]) || copyrightStarts.contains(i)) ? i : nil
                }
            }
        }
    }

    mutating func append(_ raw: String, level: Int = 0) {
        for part in raw.split(whereSeparator: \.isNewline) {
            var s = String(part).trim
            guard !s.isEmpty else { continue }
            var rank = level
            if s == "【有序】", let previous = lines.last, previous.level > 0 || previous.text.count <= 30 {
                lines[lines.count-1].text += s
                if previous.level == 0 { lines[lines.count-1].level = max(1,level) }
                continue
            }
            if rank == 0 && s.utf8.count < 240 {
                let hashes = s.prefix(while: { $0 == "#" }).count
                if (1...6).contains(hashes), s.dropFirst(hashes).first == " " {
                    rank = hashes
                    s = String(s.dropFirst(hashes)).trim
                }
            }
            if s.numberedWork { rank = 2 }
            else if s.volumeHeading { rank = 1 }
            else if rank == 0 && s.utf8.count < 240,
                    s.range(of: #"^(第[〇零一二三四五六七八九十百千两兩0-9]+[卷章回部篇節节]|卷[之第]?[〇零一二三四五六七八九十百千上下中0-9]+|序言$|前言$|後記$|后记$|附錄$|附录$|.{1,32}【有序】$)[^。！？；]*$"#, options: .regularExpression) != nil {
                rank = 1
            }
            if !s.isEmpty { lines.append(Paragraph(text: s, level: rank)) }
        }
    }

    static func read(_ url: URL, inspectCopyright: Bool, check: () throws -> Void) throws -> Book {
        var book = Book(title: url.deletingPathExtension().lastPathComponent,omitCopyright: inspectCopyright)
        switch url.pathExtension.lowercased() {
        case "epub": try book.epub(Archive(url, check: check), check: check)
        case "mobi","azw","azw3": try book.epub(Archive(kindle: url, check: check), kindle: true, check: check)
        case "docx": try book.word(Archive(url, check: check), check: check)
        case "txt":
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count <= 32*1024*1024 else { throw Problem("TXT 超过 32 MiB，请分卷处理。") }
            if data.starts(with: [255,254]) || data.starts(with: [254,255]) {
                guard let s = String(data: data, encoding: .utf16) else { throw Problem("UTF-16 文本损坏。") }
                book.pagedText(s)
            } else if let s = String(data: data, encoding: .utf8), !s.contains("\0") {
                book.pagedText(s)
            } else {
                throw Problem("无法确定文本编码，请先另存为 UTF-8 或带 BOM 的 UTF-16。")
            }
        case "pdf": try book.pdf(url, check: check)
        default: throw Problem("只支持 EPUB、无 DRM 的 MOBI / AZW / AZW3、TXT、DOCX 和文字版 PDF。")
        }
        guard !book.lines.isEmpty else { throw Problem("未找到可排版的文字。纯图片、扫描件需要先做 OCR。") }
        guard book.lines.count < 300_000, book.lines.reduce(0, { $0 + $1.text.utf8.count }) < 32*1024*1024
        else { throw Problem("文字过多，请拆分为较小的卷册。") }
        book.removePrintedIndex()
        if book.omitCopyright { try book.identifyCopyright(pdf: url.pathExtension.lowercased()=="pdf",check: check) }
        var offset = 0
        for i in book.lines.indices {
            book.lines[i].origin = offset
            offset += book.lines[i].text.count
        }
        return book
    }

    func prepared(traditional: Bool, omitCopyright: Bool, check: () throws -> Void) throws -> Book {
        var book = self
        if omitCopyright && skipped > 0 {
            book.lines = lines.indices.compactMap { excluded.contains($0) ? nil : lines[$0] }
            guard !book.lines.isEmpty else { throw Problem("移除版权页后没有可排版的文字，请取消勾选。") }
            book.warnings.append(copyrightNotice)
        }
        if book.hasImages { book.warnings.append("检测到插图或嵌入对象，仅提取文字，图片中的字未识别。") }
        if book.lines.contains(where: { $0.text.contains("□") }) {
            book.warnings.append("原文已有 □ 占位符，已照录，未补字。")
        }
        if traditional {
            let transform = StringTransform("Simplified-Traditional")
            func convert(_ s: String) throws -> String {
                guard let result = s.applyingTransform(transform, reverse: false) else {
                    throw Problem("系统简繁转换不可用，请关闭「简转繁」后重试。")
                }
                return result
            }
            book.title = try convert(book.title)
            if let author = book.author { book.author = try convert(author) }
            for i in book.lines.indices {
                if i % 100 == 0 { try check() }
                book.lines[i].text = try convert(book.lines[i].text)
            }
        }
        if !book.lines.contains(where: { $0.level > 0 }) {
            book.warnings.append("未识别到章节，目录仅列书名。可用「# 标题」标记 TXT 章节。")
        }
        return book
    }

    mutating func pdf(_ url: URL, check: () throws -> Void) throws {
        guard let pdf = PDFDocument(url: url) else { throw Problem("无法打开 PDF，可能已损坏或受保护。") }
        guard !pdf.isLocked && pdf.allowsCopying else { throw Problem("PDF 已加密或禁止复制，无法提取文字。") }
        if let t = pdf.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String, !t.trim.isEmpty { title = t.trim }
        var headings = [Int: [(String, Int)]]()
        func visit(_ node: PDFOutline, _ depth: Int) {
            guard depth <= 12 else { return }
            if let page = (node.destination ?? (node.action as? PDFActionGoTo)?.destination)?.page,
               let name = node.label?.trim, !name.isEmpty {
                headings[pdf.index(for: page), default: []].append((name, depth))
            }
            for i in 0..<node.numberOfChildren {
                if let child = node.child(at: i) { visit(child, depth+1) }
            }
        }
        if let root = pdf.outlineRoot { visit(root, 0) }
        if pdf.documentAttributes?[PDFDocumentAttribute.creatorAttribute] as? String == "墨叶 · 古籍排印",
           headings[0]?.first?.0 == "目錄" {
            omitCopyright = false
            try legacy(pdf,headings: headings,check: check)
            return
        }
        var blank = [String]()
        for i in 0..<pdf.pageCount {
            try check()
            try autoreleasepool {
                guard let page = pdf.page(at: i) else { throw Problem("PDF 第 \(i+1) 页损坏。") }
                let s = page.string?.trim ?? ""
                guard !s.isEmpty else { blank.append(String(i+1)); return }
                var parts = s.split(whereSeparator: \.isNewline).map { Paragraph(text: String($0).trim) }
                var offset = 0
                for (name, level) in headings[i] ?? [] {
                    if let j = parts.indices.first(where: { $0 >= offset && parts[$0].text == name }) {
                        parts[j].level = level
                        offset = j+1
                    } else {
                        parts.insert(Paragraph(text: name, level: level), at: offset)
                        offset += 1
                    }
                }
                pageBreak()
                for part in parts { append(part.text, level: part.level) }
            }
        }
        if lines.isEmpty { throw Problem("PDF 没有可提取的文字。扫描件请先做 OCR。") }
        if !blank.isEmpty { warnings.append("有 \(blank.count) 页无文字，已跳过（页码：\(blank.prefix(8).joined(separator: "、"))）。") }
        warnings.append("按 PDF 文字层重排，请核对分栏、换行、页眉和书签位置。")
    }
}

extension String {
    var trim: String { trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "\u{feff}\u{200b}"))) }
}

// Read only text members; no entry from the archive is ever written to disk.
struct Archive {
    var files = [String: Data]()
    init(_ url: URL, check: () throws -> Void) throws {
        let bad = Problem("文档压缩包损坏或受密码保护，无法读取。")
        guard let reader = archive_read_new() else { throw bad }
        defer { archive_read_free(reader) }
        guard archive_read_support_format_zip(reader) == 0,
              archive_read_open_filename(reader, url.path, 65536) == 0 else { throw bad }
        var entry: OpaquePointer?
        var buffer = [UInt8](repeating: 0, count: 65536)
        var total = 0, count = 0
        while true {
            try check()
            let status = archive_read_next_header(reader, &entry)
            if status == 1 { break }
            guard status == 0, let entry, let path = archive_entry_pathname_utf8(entry) else { throw bad }
            count += 1
            guard count <= 50000 else { throw Problem("压缩包条目过多，请分卷处理。") }
            let name = String(cString: path).precomposedStringWithCanonicalMapping
            guard ["xml","html","xhtml","htm","opf","ncx","xht"].contains((name as NSString).pathExtension.lowercased()) else { continue }
            guard archive_entry_is_encrypted(entry) == 0 else { throw Problem("文档已加密，无法提取正文。") }
            var value = Data()
            while true {
                let n = buffer.withUnsafeMutableBytes { archive_read_data(reader, $0.baseAddress, $0.count) }
                guard n >= 0 else { throw bad }
                if n == 0 { break }
                total += Int(n)
                guard total <= 128*1024*1024, value.count < 48*1024*1024 else {
                    throw Problem("解压后的文本过大，请分卷处理。")
                }
                value.append(buffer, count: Int(n))
            }
            files[name] = value
        }
    }
    func xml(_ name: String, html: Bool = false) throws -> XMLElement {
        guard let data = files[name] else { throw Problem("文档缺少内容：\(name)") }
        if data.range(of: Data("<!ENTITY".utf8)) != nil {
            throw Problem("不支持自定义 XML 实体：\(name)")
        }
        let doc: XMLDocument
        do {
            doc = try XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever])
        } catch {
            guard html else { throw Problem("XML 无法解析：\(name)") }
            doc = try XMLDocument(data: data, options: [.documentTidyHTML, .nodeLoadExternalEntitiesNever])
        }
        guard let root = doc.rootElement() else { throw Problem("文档内容为空：\(name)") }
        return root
    }
}

extension XMLElement {
    var tag: String { localName ?? "" }
    var elements: [XMLElement] { children?.compactMap { $0 as? XMLElement } ?? [] }
    func attr(_ name: String) -> String? { attributes?.first { $0.localName == name }?.stringValue }
    func all(_ name: String) throws -> [XMLElement] {
        try nodes(forXPath: ".//*[local-name()='\(name)']").compactMap { $0 as? XMLElement }
    }
}

extension Book {
    mutating func word(_ archive: Archive, check: () throws -> Void) throws {
        let root = try archive.xml("word/document.xml")
        var styles = [String: Int]()
        func outline(_ e: XMLElement) -> Int? {
            guard let v = e.elements.first(where: { $0.tag == "pPr" })?.elements.first(where: { $0.tag == "outlineLvl" })?.attr("val"), let n = Int(v), (0...8).contains(n) else { return nil }
            return n+1
        }
        func heading(_ name: String) -> Int? {
            let s = name.lowercased().replacingOccurrences(of: " ", with: "")
            if s == "title" || s == "标题" { return 1 }
            if s.hasPrefix("heading") || s.hasPrefix("标题") || s.hasPrefix("標題") { return s.last?.wholeNumberValue }
            return nil
        }
        if archive.files["word/styles.xml"] != nil {
            for style in try archive.xml("word/styles.xml").all("style") {
                if let id = style.attr("styleId") {
                    styles[id] = outline(style) ?? heading(style.elements.first { $0.tag == "name" }?.attr("val") ?? id)
                }
            }
        }
        var notes = [String: String]()
        for type in ["footnote", "endnote"] {
            let file = "word/\(type)s.xml"
            guard archive.files[file] != nil else { continue }
            for note in try archive.xml(file).all(type) {
                if let id = note.attr("id") {
                    notes[type+"Reference"+id] = try note.all("t").compactMap(\.stringValue).joined()
                }
            }
        }
        hasImages = try !root.all("drawing").isEmpty
        var missing = 0
        for (i,p) in try root.all("p").enumerated() {
            if i % 100 == 0 { try check() }
            let style = p.elements.first { $0.tag == "pPr" }?.elements.first { $0.tag == "pStyle" }?.attr("val") ?? ""
            let level = outline(p) ?? styles[style] ?? heading(style) ?? 0
            if omitCopyright, let br = p.elements.first(where: { $0.tag == "pPr" })?.elements.first(where: { $0.tag == "pageBreakBefore" }),
               !["false","0","off"].contains(br.attr("val") ?? "") { pageBreak() }
            var s = ""
            func collect(_ node: XMLElement) {
                switch node.tag {
                case "t": s += node.stringValue ?? ""
                case "tab": s += " "
                case "br","cr": s += node.attr("type") == "page" ? "\u{c}" : "\n"
                case "footnoteReference","endnoteReference":
                    if let note = notes[node.tag+(node.attr("id") ?? "")] { s += "【"+note+"】" }
                    else { missing += 1 }
                case "del","p","pPr","drawing","pict": break
                default: node.elements.forEach(collect)
                }
            }
            p.elements.forEach(collect)
            pagedText(s, level: level)
        }
        if missing > 0 { warnings.append("有 \(missing) 条脚注或尾注无法定位。") }
    }
}
