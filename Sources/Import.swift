import Foundation
import PDFKit

struct Problem: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}

struct Paragraph {
    var text: String
    var level: Int = 0
}

struct Book {
    var title: String
    var author: String?
    var lines = [Paragraph]()
    var warnings = [String]()
    var hasImages = false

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
                } else if s.range(of: #"^(第[〇零一二三四五六七八九十百千两兩0-9]+[卷章回部篇節节]|卷[之第]?[〇零一二三四五六七八九十百千上下中0-9]+|序言$|前言$|後記$|后记$|附錄$|附录$|.{1,32}【有序】$)[^。！？；]*$"#, options: .regularExpression) != nil {
                    rank = 1
                }
            }
            if !s.isEmpty { lines.append(Paragraph(text: s, level: rank)) }
        }
    }

    static func read(_ url: URL, traditional: Bool, check: () throws -> Void) throws -> Book {
        var book = Book(title: url.deletingPathExtension().lastPathComponent)
        switch url.pathExtension.lowercased() {
        case "epub": try book.epub(Archive(url, check: check), check: check)
        case "docx": try book.word(Archive(url, check: check), check: check)
        case "txt":
            let data = try Data(contentsOf: url, options: .mappedIfSafe)
            guard data.count <= 32*1024*1024 else { throw Problem("TXT 超过 32 MiB，请分卷处理。") }
            if data.starts(with: [255,254]) || data.starts(with: [254,255]) {
                guard let s = String(data: data, encoding: .utf16) else { throw Problem("UTF-16 文本损坏。") }
                book.append(s)
            } else if let s = String(data: data, encoding: .utf8), !s.contains("\0") {
                book.append(s)
            } else {
                throw Problem("无法确定文本编码，请先另存为 UTF-8 或带 BOM 的 UTF-16。")
            }
        case "pdf": try book.pdf(url, check: check)
        default: throw Problem("只支持 EPUB、TXT、DOCX 和文字版 PDF。")
        }
        guard !book.lines.isEmpty else { throw Problem("未找到可排版的文字。纯图片、扫描件需要先做 OCR。") }
        guard book.lines.count < 300_000, book.lines.reduce(0, { $0 + $1.text.utf8.count }) < 32*1024*1024
        else { throw Problem("文字过多，请拆分为较小的卷册。") }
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
            var s = ""
            func collect(_ node: XMLElement) {
                switch node.tag {
                case "t": s += node.stringValue ?? ""
                case "tab": s += " "
                case "br","cr": s += "\n"
                case "footnoteReference","endnoteReference":
                    if let note = notes[node.tag+(node.attr("id") ?? "")] { s += "【"+note+"】" }
                    else { missing += 1 }
                case "del","p","pPr","drawing","pict": break
                default: node.elements.forEach(collect)
                }
            }
            p.elements.forEach(collect)
            append(s, level: level)
        }
        if missing > 0 { warnings.append("有 \(missing) 条脚注或尾注无法定位。") }
    }
}
