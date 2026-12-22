import Foundation

private struct Reference {
    let name: String
    let level: Int
}

private let indexTitles: Set<String> = ["目录","目錄","总目录","總目錄","contents","tableofcontents"]
private func indexLabel(_ s: String) -> String { s.filter { !$0.isWhitespace }.lowercased() }

private func resolve(_ href: String, from path: String) -> String {
    let parts = href.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)
    let file = parts.first.map(String.init) ?? ""
    var base = href.hasPrefix("/") ? [] : path.split(separator: "/").map(String.init)
    if !file.isEmpty {
        if !base.isEmpty { base.removeLast() }
        for part in (file.removingPercentEncoding ?? file).split(separator: "/") {
            if part == ".." { if !base.isEmpty { base.removeLast() } }
            else if part != "." { base.append(String(part)) }
        }
    }
    let anchor = parts.count == 2 ? String(parts[1]) : ""
    return base.joined(separator: "/") + (anchor.isEmpty ? "" : "#"+(anchor.removingPercentEncoding ?? anchor))
}

private struct HTMLLine {
    var text: String
    let level: Int
    let anchors: [String]
    let link: String?
    let note: Bool
}

private struct Chapter {
    var rows = [HTMLLine]()
    var annotatedEdition = false
    var images = false
    var anchors = [String]()
    var buffer = ""
    var level = 0
    var link: String?
    var linkedText: String?
    var noteBlock = false
    var references = Set<String>()
    var previousReferences = Set<String>()
    var followingStyle: String?
    var advisoryNotes = false
    static let blocks: Set<String> = ["div","section","article","header","footer","aside","p","li","dt","dd","blockquote","pre","tr","td","br","hr","h1","h2","h3","h4","h5","h6"]
    mutating func flush() {
        let s = buffer.trim
        if !s.isEmpty {
            rows.append(HTMLLine(text: s, level: level, anchors: anchors, link: linkedText == s ? link : nil, note: noteBlock))
            previousReferences = references
            references.removeAll()
            anchors.removeAll()
        }
        buffer = ""
        link = nil
        linkedText = nil
    }

    mutating func walk(_ e: XMLElement) {
        let name = e.tag.lowercased()
        if ["style","script","head","noscript","rp"].contains(name) || e.attr("hidden") != nil { return }
        if ["svg","img","image","object"].contains(name) { images = true; return }
        if name == "nav", e.attr("type")?.split(separator: " ").contains("toc") == true || e.attr("role") == "doc-toc" {
            flush()
            if let last = rows.last, rows.count <= 4,
               ["目录","目錄","contents","tableofcontents"].contains(last.text.filter { !$0.isWhitespace }.lowercased()) {
                rows.removeLast()
            }
            return
        }
        let isBlock = Self.blocks.contains(name)
        let saved = level
        let savedNote = noteBlock
        if isBlock { flush() }
        let css = e.attr("class") ?? ""
        if name == "sup" || (name == "span" && css == "sup"), let mark = e.stringValue?.trim,
           mark.range(of: #"^(?:\[\d{1,3}\]|[①-⑳])$"#,options: .regularExpression) != nil {
            references.insert(mark)
        }
        if isBlock && (["footnote","endnote","note"].contains(css) ||
                       (annotatedEdition && name == "div" && ["ref","ref2"].contains(css)) ||
                       ["doc-footnote","doc-endnote"].contains(e.attr("role") ?? "") ||
                       ["footnote","endnote"].contains(e.attr("type") ?? "")) { noteBlock = true }
        if name == "p" {
            // Some editions restart the numbering after every paragraph and
            // use the same CSS classes for commentary and ordinary prose.
            let prefix = String((e.stringValue ?? "").trim.prefix(12))
            let matched = previousReferences.contains { prefix.hasPrefix($0) }
            let continued = followingStyle.map { css == $0+"-np" || css == $0+"-last-np" } ?? false
            if matched || continued || ["【集解】","【索隐】","【索隱】","【正义】","【正義】"].contains(where: prefix.hasPrefix) { noteBlock = true }
            if !continued || css.hasSuffix("-last-np") { followingStyle = nil }
            if matched && css.hasSuffix("-first-np") { followingStyle = String(css.dropLast("-first-np".count)) }
        } else if isBlock && name.hasPrefix("h") { followingStyle = nil }
        if let id = e.attr("id") ?? e.attr("name") { anchors.append(id) }
        if name == "a", let href = e.attr("href"), !href.contains("://") {
            link = href
            linkedText = e.stringValue?.trim
        }
        if name.hasPrefix("h"), name.count == 2, let n = name.last?.wholeNumberValue { level = n }
        if e.attr("role") == "heading" { level = Int(e.attr("aria-level") ?? "") ?? 1 }
        if name == "aside" || e.attr("type")?.contains("noteref") == true { advisoryNotes = true }
        let inlineReference = name == "span" && css == "text-1" && !noteBlock && level == 0 &&
            e.parent?.localName == "p" && !buffer.trim.isEmpty && e.elements.isEmpty &&
            (annotatedEdition || ["详《","詳《","见《","見《","旧注：","舊注：","按："].contains(where: (e.stringValue ?? "").trim.hasPrefix))
        let note = name == "rt" || inlineReference || (name == "span" && ["note","annotation","jiazhu","夹注","夾注"].contains(css))
        let wrap = note && !(e.stringValue?.trim.hasPrefix("【") ?? false)
        if wrap { buffer += "【" }
        for child in e.children ?? [] {
            if let element = child as? XMLElement { walk(element) }
            else if child.kind == .text, let s = child.stringValue {
                if name == "pre" {
                    for (i,part) in s.components(separatedBy: .newlines).enumerated() {
                        if i > 0 { flush() }
                        buffer += part
                    }
                } else if s.contains("\n") || s.contains("\t") {
                    buffer += s.split(whereSeparator: \.isWhitespace).joined(separator: " ")
                } else { buffer += s }
            }
        }
        if wrap { buffer += "】" }
        if isBlock { flush() }
        level = saved
        noteBlock = savedNote
    }
}

extension Book {
    mutating func epub(_ archive: Archive, kindle: Bool = false, check: () throws -> Void) throws {
        let container = try archive.xml("META-INF/container.xml")
        guard let file = try container.all("rootfile").first?.attr("full-path") else { throw Problem("EPUB 缺少 OPF 入口。") }
        let opf = try archive.xml(file)
        if let t = try opf.all("title").first?.stringValue?.trim, !t.isEmpty { title = t }
        let creators = try opf.all("creator").filter { ($0.attr("role") ?? "aut") == "aut" }
        if creators.count == 1, let name = creators[0].stringValue { author = credit(name) }
        var manifest = [String: String]()
        var toc = [String: Reference]()
        var roots = [String:String](), volumes = [String:String]()
        var pendingVolume: String?
        var navigation: String?, ncx: String?
        for item in try opf.all("item") {
            guard let id = item.attr("id"), let href = item.attr("href") else { continue }
            let path = resolve(href, from: file)
            manifest[id] = path
            if item.attr("properties")?.split(separator: " ").contains("nav") == true { navigation = path }
            if item.attr("media-type") == "application/x-dtbncx+xml" { ncx = path }
        }
        let spine = try opf.all("itemref").map { item -> String in
            guard let id = item.attr("idref"), let path = manifest[id] else { throw Problem("EPUB 阅读顺序指向不存在的章节。") }
            return path
        }
        guard !spine.isEmpty else { throw Problem("EPUB 没有阅读顺序。") }
        if archive.files["META-INF/encryption.xml"] != nil {
            let encrypted = try archive.xml("META-INF/encryption.xml").all("CipherReference").compactMap { $0.attr("URI") }
            if encrypted.contains(where: { spine.contains($0.removingPercentEncoding ?? $0) }) {
                throw Problem("EPUB 正文已加密，无法排版。")
            }
        }
        func depth(_ element: XMLElement, counting tag: String) -> Int {
            var d = 0, node: XMLNode? = element
            while let n = node {
                if n.localName == tag { d += 1 }
                node = n.parent
            }
            return max(1, d)
        }
        if let path = ncx {
            do {
                let root = try archive.xml(path)
                for e in try root.all("navPoint") {
                    if let src = e.elements.first(where: { $0.tag == "content" })?.attr("src"),
                       let label = e.elements.first(where: { $0.tag == "navLabel" })?.stringValue?.trim, !label.isEmpty {
                        let key = resolve(src, from: path), level = depth(e, counting: "navPoint")
                        if level == 1 && e.elements.contains(where: { $0.tag == "navPoint" }) { roots[key] = label }
                        toc[key] = Reference(name: label, level: level)
                    }
                }
            } catch { warnings.append("NCX 目录无法解析，将按正文标题识别。") }
        }
        if let path = navigation {
            do {
                let navs = try archive.xml(path, html: true).all("nav")
                if let list = navs.first(where: { $0.attr("type")?.contains("toc") == true }) ?? navs.first {
                    for a in try list.all("a") {
                        if let href = a.attr("href"), let label = a.stringValue?.trim, !label.isEmpty {
                            toc[resolve(href, from: path)] = Reference(name: label, level: depth(a, counting: "li"))
                        }
                    }
                }
            } catch { warnings.append("EPUB 导航文件无法解析，将按其他标题识别。") }
        }
        let spineFiles = Set(spine)
        let guideIndexes = Set(try opf.all("reference").compactMap { ref -> String? in
            guard ref.attr("type") == "toc", let href = ref.attr("href") else { return nil }
            return String(resolve(href,from: file).prefix { $0 != "#" })
        })
        var used = Set<String>(), notes = false
        var commentaryStyles = Set<String>()
        for path in spine {
            try check()
            if let volume = volumes[path] {
                pendingVolume = volume
                used.formUnion(roots.keys.filter { $0.prefix { $0 != "#" } == path })
            }
            try autoreleasepool {
                let root = try archive.xml(path, html: true)
                guard let body = try root.all("body").first else { throw Problem("EPUB 章节缺少正文：\(path)") }
                var chapter = Chapter()
                // Generic class names like text-1 can also denote heading text.
                // Only reuse their note meaning within the same stylesheet family.
                if body.elements.contains(where: { $0.tag.hasPrefix("h") && $0.attr("class")?.hasPrefix("heading-0") == true }) {
                    let styles = Set(try root.all("link").compactMap { link in
                        link.attr("rel") == "stylesheet" ? link.attr("href").map { resolve($0,from: path) } : nil
                    })
                    if body.elements.contains(where: { $0.tag == "div" && ["ref","ref2"].contains($0.attr("class") ?? "") }) {
                        commentaryStyles.formUnion(styles)
                    }
                    chapter.annotatedEdition = !styles.isDisjoint(with: commentaryStyles)
                }
                chapter.walk(body)
                chapter.flush()
                var rows = chapter.rows
                if kindle {
                    // MOBI7 may contain both the book and a trailing linked index in one HTML file.
                    let anchors = Set(rows.flatMap(\.anchors).map { path+"#"+$0 })
                    for i in rows.indices.reversed() where rows[i].text.utf8.count < 64 &&
                        ["目录","目錄","contents","tableofcontents"].contains(rows[i].text.filter { !$0.isWhitespace }.lowercased()) {
                        var j = i+1
                        var targets = [String]()
                        while j < rows.count, let href = rows[j].link {
                            let key = resolve(href,from: path)
                            let base = String(key.prefix { $0 != "#" })
                            guard base == path ? anchors.contains(key) : spineFiles.contains(base) else { break }
                            targets.append(key)
                            j += 1
                        }
                        guard Set(targets).count >= 2, j == rows.count || rows[j].link == nil else { continue }
                        for (key,row) in zip(targets,rows[(i+1)..<j]) where toc[key] == nil {
                            toc[key] = Reference(name: row.text,level: 1)
                        }
                        rows.removeSubrange(i..<j)
                    }
                    if rows.isEmpty { used.insert(path); return }
                }
                let pageTitle = root.elements.first { $0.tag == "head" }?.elements.first { $0.tag == "title" }?.stringValue
                let labels = [pageTitle,toc[path]?.name].compactMap { $0?.filter { !$0.isWhitespace }.lowercased() }
                // Bilingual headings can precede a block of whole-line links.
                // Keep any preface or prose sharing the same spine item.
                let first = rows.prefix(4).firstIndex { indexTitles.contains(indexLabel($0.text)) }
                if !kindle, first != nil || guideIndexes.contains(path) || labels.contains(where: indexTitles.contains) {
                    let begin = first ?? 0
                    var links = begin
                    while links < rows.count && indexTitles.contains(indexLabel(rows[links].text)) { links += 1 }
                    var end = links
                    var targets = [String]()
                    let anchors = Set(rows.flatMap(\.anchors).map { path+"#"+$0 })
                    while end < rows.count, let href = rows[end].link {
                        let key = resolve(href,from: path)
                        let file = String(key.prefix { $0 != "#" })
                        guard file == path ? anchors.contains(key) : spineFiles.contains(file) else { break }
                        targets.append(key)
                        end += 1
                    }
                    if Set(targets).count >= 2, first != nil || end == rows.count {
                        for (key,row) in zip(targets,rows[links..<end]) {
                            let file = String(key.prefix { $0 != "#" })
                            if ["总目录","總目錄"].contains(indexLabel(rows[begin].text)), roots[key] == row.text {
                                volumes[file] = row.text
                            }
                            if toc[key] == nil && toc[file] == nil { toc[key] = Reference(name: row.text, level: 1) }
                        }
                        for row in rows[begin..<end] { used.formUnion(row.anchors.map { path+"#"+$0 }) }
                        rows.removeSubrange(begin..<end)
                        if rows.isEmpty { used.insert(path); return }
                        if let ref = toc[path], indexTitles.contains(indexLabel(ref.name)) { used.insert(path) }
                    }
                }
                let cover = ["cover","titlepage"].contains { path.lowercased().contains($0) }
                if chapter.images, !rows.isEmpty || !cover { hasImages = true }
                notes = notes || chapter.advisoryNotes
                if !rows.isEmpty {
                    pageBreak(copyright: body.attr("type")?.split(separator: " ").contains("copyright-page") == true ||
                              body.attr("role") == "doc-copyright" || labels.contains(where: Self.copyrightTitles.contains))
                }
                // Carry the NCX parent across removed indexes and illustration-only covers.
                if !rows.isEmpty, let volume = pendingVolume {
                    if rows.first?.text != volume { append(volume, level: 1) }
                    pendingVolume = nil
                }
                // A file-level volume link may precede the actual heading by a few lines.
                let fileTarget = toc[path]?.name.volumeHeading == true
                    ? rows.indices.prefix(6).first { rows[$0].text.volumeHeading } ?? 0 : 0
                for (i,row) in rows.enumerated() {
                    var keys = row.anchors.map { path+"#"+$0 }
                    if i == fileTarget && !used.contains(path) { keys.append(path) }
                    let matches = keys.filter { toc[$0] != nil }
                    used.formUnion(matches)
                    if (cover || (path == spine.first && rows.first?.text == title)), i < 6,
                       row.level > 0, row.text.count <= 64,
                       row.text.range(of: #"^(?:作者|編者|编者|主編|主编)[：:]|(?:編纂|编纂|纂修|編著|编著|主編|主编|編選|编选|校注|選注|选注|撰|著|編|编)$"#,options: .regularExpression) != nil {
                        append(row.text)
                        continue
                    }
                    let start = lines.count
                    if let key = matches.first, let ref = toc[key] {
                        if row.level == 0 && row.text.count > max(48, ref.name.count+10) && !row.text.hasPrefix(ref.name) {
                            append(ref.name, level: ref.level)
                            append(row.text)
                        } else { append(row.text, level: ref.level) }
                    } else { append(row.text, level: row.level) }
                    if row.note {
                        for j in start..<lines.count where lines[j].level == 0 { lines[j].note = true }
                    }
                    if !volumes.isEmpty, lines.count > start, lines.last?.level == 1, row.text != volumes[path] {
                        lines[lines.count-1].level = 2
                    }
                }
            }
        }
        if notes { warnings.append("外链脚注按原书出现顺序保留，未自动合并。") }
        let unresolved = Set(toc.keys).subtracting(used)
        if !unresolved.isEmpty { warnings.append("有 \(unresolved.count) 个原目录目标未匹配，目录已按可识别的正文结构重建。") }
    }
}
