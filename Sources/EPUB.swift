import Foundation

private struct Reference {
    let name: String
    let level: Int
}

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
}

private struct Chapter {
    var rows = [HTMLLine]()
    var images = false
    var anchors = [String]()
    var buffer = ""
    var level = 0
    var link: String?
    var linkedText: String?
    var kindle = false
    var advisoryNotes = false
    static let blocks: Set<String> = ["div","section","article","header","footer","aside","p","li","dt","dd","blockquote","pre","tr","td","br","hr","h1","h2","h3","h4","h5","h6"]
    mutating func flush() {
        let s = buffer.trim
        if !s.isEmpty {
            rows.append(HTMLLine(text: s, level: level, anchors: anchors, link: !kindle || linkedText == s ? link : nil))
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
        if isBlock { flush() }
        if let id = e.attr("id") ?? e.attr("name") { anchors.append(id) }
        if name == "a", let href = e.attr("href"), !href.contains("://") {
            link = href
            if kindle { linkedText = e.stringValue?.trim }
        }
        if name.hasPrefix("h"), name.count == 2, let n = name.last?.wholeNumberValue { level = n }
        if e.attr("role") == "heading" { level = Int(e.attr("aria-level") ?? "") ?? 1 }
        if name == "aside" || e.attr("type")?.contains("noteref") == true { advisoryNotes = true }
        let note = name == "rt" || (name == "span" && ["note","annotation","jiazhu","夹注","夾注"].contains(e.attr("class") ?? ""))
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
                        toc[resolve(src, from: path)] = Reference(name: label, level: depth(e, counting: "navPoint"))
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
        for path in spine {
            try check()
            try autoreleasepool {
                let root = try archive.xml(path, html: true)
                guard let body = try root.all("body").first else { throw Problem("EPUB 章节缺少正文：\(path)") }
                var chapter = Chapter(kindle: kindle)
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
                // EPUB 2 often puts the contents label only in the guide, NCX or HTML head.
                // A chapter with links in prose (including note references) is not an index.
                if rows.count >= 2, guideIndexes.contains(path) || labels.contains(where: { ["目录","目錄","contents","tableofcontents"].contains($0) }),
                   rows.allSatisfy({ $0.link != nil }) {
                    let targets = rows.compactMap { $0.link.map { resolve($0,from: path) } }
                    let links = try body.all("a")
                    if Set(targets).count >= 2, links.count == rows.count,
                       zip(links,rows).allSatisfy({ $0.stringValue?.trim == $1.text }),
                       targets.allSatisfy({ key in
                           let base = String(key.prefix { $0 != "#" })
                           return base != path && spineFiles.contains(base)
                       }) {
                        for (key,row) in zip(targets,rows) where toc[key] == nil && toc[String(key.prefix { $0 != "#" })] == nil {
                            toc[key] = Reference(name: row.text, level: 1)
                        }
                        used.insert(path)
                        for row in rows { used.formUnion(row.anchors.map { path+"#"+$0 }) }
                        return
                    }
                }
                let cover = ["cover","titlepage"].contains { path.lowercased().contains($0) }
                if chapter.images, !rows.isEmpty || !cover { hasImages = true }
                notes = notes || chapter.advisoryNotes
                if !rows.isEmpty {
                    pageBreak(copyright: body.attr("type")?.split(separator: " ").contains("copyright-page") == true ||
                              body.attr("role") == "doc-copyright" || labels.contains(where: Self.copyrightTitles.contains))
                }
                var start = 0
                // Replace a front-of-book linked index only, not ordinary linked prose.
                if !kindle, let index = rows.prefix(4).firstIndex(where: { ["目录","目錄","Contents"].contains($0.text.replacingOccurrences(of: " ", with: "")) }) {
                    var end = index+1
                    while end < rows.count, let href = rows[end].link {
                        let key = resolve(href, from: path)
                        if toc[key] == nil {
                            let base = String(key.prefix { $0 != "#" })
                            // NCX may point at a whole spine item, while the printed index
                            // points at the first heading inside it. Retain the NCX depth.
                            if let item = toc[base], item.name == rows[end].text { toc[key] = item }
                            else { toc[key] = Reference(name: rows[end].text, level: 1) }
                        }
                        end += 1
                    }
                    if end-index > 2 {
                        for row in rows[..<index] where row.text != title { append(row.text, level: row.level) }
                        start = end
                    }
                }
                // A file-level volume link may precede the actual heading by a few lines.
                let fileTarget = toc[path]?.name.volumeHeading == true
                    ? rows.indices.dropFirst(start).prefix(6).first { rows[$0].text.volumeHeading } ?? start : start
                for (i,row) in rows.enumerated() where i >= start {
                    var keys = row.anchors.map { path+"#"+$0 }
                    if i == fileTarget { keys.append(path) }
                    let matches = keys.filter { toc[$0] != nil }
                    used.formUnion(matches)
                    if (cover || (path == spine.first && rows.first?.text == title)), i < 6,
                       row.level > 0, row.text.count <= 64,
                       row.text.range(of: #"^(?:作者|編者|编者|主編|主编)[：:]|(?:編纂|编纂|纂修|編著|编著|主編|主编|編選|编选|校注|選注|选注|撰|著|編|编)$"#,options: .regularExpression) != nil {
                        append(row.text)
                        continue
                    }
                    if let key = matches.first, let ref = toc[key] {
                        if row.level == 0 && row.text.count > max(48, ref.name.count+10) && !row.text.hasPrefix(ref.name) {
                            append(ref.name, level: ref.level)
                            append(row.text)
                        } else { append(row.text, level: ref.level) }
                    } else { append(row.text, level: row.level) }
                }
            }
        }
        if notes { warnings.append("外链脚注按原书出现顺序保留，未自动合并。") }
        let unresolved = Set(toc.keys).subtracting(used)
        if !unresolved.isEmpty { warnings.append("有 \(unresolved.count) 个原目录目标未匹配，目录已按可识别的正文结构重建。") }
    }
}
