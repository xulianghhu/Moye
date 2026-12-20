import Foundation

enum Genre {
    case ci, poetry, prose
    init?(_ heading: String) {
        switch heading {
        case "詞","词","詞選","词选","詞集","词集","宋詞","宋词": self = .ci
        case "詩","诗","詩選","诗选","詩集","诗集","唐詩","唐诗": self = .poetry
        case "文","散文","古文","文選","文选": self = .prose
        default: return nil
        }
    }
}

enum Layer: String {
    case plain = "", lyric = "詞作", verse = "詩作", original = "原文", subtitle = "小題"
    case prelude = "題序", summary = "段意", explanation = "說明", review = "集評", notes = "注釋", source = "出處"
    var poem: Bool { self == .lyric || self == .verse }
    var stamp: Bool {
        switch self {
        case .prelude,.summary,.explanation,.review,.notes: return true
        default: return false
        }
    }
}

struct Passage {
    var text: String
    var layer: Layer = .plain
}

struct Article {
    var title = ""
    var level = 0
    var genre: Genre?
    var volume = ""
    var body = [Passage]()
    var links = [String:Int]()
    var cleanTitle: String { removingNotes(title,links: links) }
    var isPoem: Bool { body.contains { $0.layer.poem } }
    var annotated: Bool { !links.isEmpty }
}

let notePattern = try! NSRegularExpression(pattern: #"\[[0-9]{1,3}\]|\([0-9]{1,3}\)|〔[0-9]{1,3}〕|［[0-9]{1,3}］|（[0-9]{1,3}）|【[0-9]{1,3}】"#)
func markers(_ text: String) -> [(String,Range<String.Index>)] {
    notePattern.matches(in: text,range: NSRange(text.startIndex...,in: text)).compactMap {
        guard let r = Range($0.range,in: text) else { return nil }
        return (String(text[r]),r)
    }
}
func removingNotes(_ text: String, links: [String:Int]) -> String {
    guard !links.isEmpty else { return text }
    var out = text
    for (name,range) in markers(text).reversed() where links[name] != nil {
        out.removeSubrange(range)
    }
    return out.trim
}

private struct Citation {
    let article: Int
    let paragraph: Int
    let offset: String.Index
    let canRefer: Bool
    let canDefine: Bool
}

private func attachNotes(_ articles: inout [Article], check: () throws -> Void) throws -> Int {
    var nextID = 0
    var global = [String:[Citation]]()
    var breaks = [Int:[Int:[String.Index]]]()
    func connect(_ name: String,_ hits: [Citation]) -> Bool {
        guard hits.count == 2, hits[0].canRefer, hits[1].canDefine,
              articles[hits[0].article].links[name] == nil, articles[hits[1].article].links[name] == nil else { return false }
        articles[hits[0].article].links[name] = nextID
        articles[hits[1].article].links[name] = nextID
        breaks[hits[1].article,default: [:]][hits[1].paragraph,default: []].append(hits[1].offset)
        nextID += 1
        return true
    }
    for i in articles.indices {
        try check()
        var local = [String:[Citation]]()
        for j in -1..<articles[i].body.count {
            let text = j<0 ? articles[i].title : articles[i].body[j].text
            for (name,r) in markers(text) {
                let preceding = text[..<r.lowerBound].last
                let after = text[r.upperBound...].first
                let canDefine = j>=0 && (preceding == nil || "。！？）”」』".contains(preceding!))
                    && after != nil && !"，。；？！、".contains(after!)
                let hit = Citation(article: i,paragraph: j,offset: r.lowerBound,
                                   canRefer: j<0 || preceding != nil,canDefine: canDefine)
                local[name,default: []].append(hit)
            }
        }
        for (name,hits) in local where !connect(name,hits) { global[name,default: []] += hits }
    }
    // An introduction split into subchapters can share one set of endnotes.
    for (name,hits) in global where hits.count==2 {
        let a=hits[0].article, b=hits[1].article
        guard b>a else { continue }
        let notesHeading = ["註釋","注釋","注释","尾注","註解","注解"].contains(articles[b].title)
        let family = articles[(a+1)...b].allSatisfy { $0.level>1 && $0.genre == nil }
        if notesHeading || family { _ = connect(name,hits) }
    }
    for (i,splits) in breaks {
        var passages = [Passage]()
        for (j,p) in articles[i].body.enumerated() {
            guard let offsets=splits[j]?.sorted() else { passages.append(p); continue }
            let bounds = offsets + [p.text.endIndex]
            if let start = offsets.first, start > p.text.startIndex {
                passages.append(Passage(text: String(p.text[..<start])))
            }
            for (left,right) in zip(bounds,bounds.dropFirst()) {
                passages.append(Passage(text: String(p.text[left..<right]),layer: .notes))
            }
        }
        articles[i].body = passages
    }
    return nextID
}

private func explicit(_ s: String) -> Layer? {
    if s.hasPrefix("——") || s.hasPrefix("原注：") { return .source }
    let stem = String(s.prefix(5)).trimmingCharacters(in: CharacterSet(charactersIn: "【〔"))
    for (kind,terms) in [(Layer.explanation,["說明","说明","賞析","赏析","解說","解说"]),
                         (.review,["集評","集评","評語","评语"]),(.prelude,["題序","题序","小序"]),
                         (.summary,["段意"]),(.notes,["注釋","註釋","注释"])] {
        if terms.contains(where: { word in stem == word || ["：",":","】","〕"].contains(where: { stem.hasPrefix(word+$0) }) }) {
            return kind
        }
    }
    return nil
}

private func classify(_ article: inout Article) {
    let genre = article.genre
    let annotated = article.annotated
    var previous = Layer.plain
    var workStarted = false
    let lastRef = article.body.lastIndex { p in
        p.layer != .notes && markers(p.text).contains { article.links[$0.0] != nil }
    }
    var afterWork = false
    var parts = [Passage]()
    for (j,p) in article.body.enumerated() {
        let s = p.text
        let plain = removingNotes(s,links: article.links)
        let hasRef = plain != s
        let first = String(plain.prefix(42))
        let citation = first.contains("《") && first.contains("》") && first.contains("：")
        let genrePoem = genre == .ci || genre == .poetry
        var kind = p.layer
        if kind == .notes { afterWork = true }
        else if let label = explicit(s) { kind = label }
        else if previous == .notes && annotated && !hasRef && !genrePoem {
            kind = .notes
        } else if genrePoem && !afterWork {
            if j==0 && plain.count<=18 && !plain.contains(where: { "，。！？；".contains($0) }) && article.body.count>1 {
                kind = .subtitle
            } else if j==0 && (article.cleanTitle.hasSuffix("序") ||
                                ["此詞。","此词。","此詩。","此诗。","時作。","时作。","為作。","为作。"].contains(where: plain.hasSuffix))
                        && article.body.count>1 {
                kind = .prelude
            } else if workStarted && (citation || (annotated && !hasRef && (plain.count>26 || plain.hasPrefix("這首") || plain.hasPrefix("这首")))) {
                kind = citation ? .review : .explanation
            } else if hasRef || plain.count<240 && plain.contains(where: { "，。！？；".contains($0) }) {
                kind = genre == .ci ? .lyric : .verse
                workStarted = true
            }
        } else if genre == .prose && annotated {
            if !hasRef && (first.hasPrefix("以上") || first.hasPrefix("此段") || first.hasPrefix("末記")
                           || first.hasPrefix("末记") || plain.hasSuffix("結束全篇。") || plain.hasSuffix("结束全篇。")) { kind = .summary }
            else if hasRef || j<(lastRef ?? 0) { kind = .original; workStarted = true }
            else if citation || previous == .review { kind = .review }
            else if workStarted && plain.count>50 { kind = .explanation }
        } else if afterWork && annotated {
            if citation || previous == .review { kind = .review }
            else if previous != .notes { kind = .explanation }
        }
        if kind == .plain && genre == nil && couplets(plain) != nil { kind = .verse }
        if [.source,.explanation,.review].contains(kind) { afterWork = true }
        if kind.poem, let r = s.range(of: "——") {
            parts.append(Passage(text: String(s[..<r.lowerBound]),layer: kind))
            parts.append(Passage(text: String(s[r.lowerBound...]),layer: .source))
            afterWork = true
        } else if kind == .lyric {
            for stanza in s.split(whereSeparator: \.isWhitespace) {
                parts.append(Passage(text: String(stanza),layer: .lyric))
            }
        } else { parts.append(Passage(text: s,layer: kind)) }
        previous = kind
    }
    article.body = parts
}

func articles(_ book: Book, smart: Bool, check: () throws -> Void) throws -> ([Article],Int) {
    var result = [Article]()
    for p in book.lines {
        if p.level > 0 {
            result.append(Article(title: p.text,level: p.level))
        } else {
            if result.isEmpty { result.append(Article()) }
            result[result.count-1].body.append(Passage(text: p.text))
        }
    }
    guard smart else { return (result,0) }
    var grouped = [Article]()
    var genre: Genre?
    var parentLevel: Int?
    var nested = false
    for var a in result {
        if let g=Genre(a.title) {
            genre=g
            parentLevel=a.level
            nested=false
        } else if let parent=parentLevel {
            if a.level<=parent && nested || ["序","前言","後記","后记","跋","索引"].contains(a.title)
                || a.title.hasPrefix("附錄") || a.title.hasPrefix("附录") {
                genre=nil
                parentLevel=nil
            } else if let prior=grouped.last, Genre(prior.title) != nil && a.level>parent {
                nested=true
            }
        }
        a.genre=genre
        if let prior=grouped.last, prior.body.isEmpty, a.level>0 {
            if Genre(prior.title) != nil && Genre(a.title)==nil {
                a.volume=prior.title
                grouped.removeLast()
            } else if markers(prior.title).first?.0 == prior.title {
                a.title=prior.title+a.title
                a.level=prior.level
                a.volume=prior.volume
                grouped.removeLast()
            } else if genre == .ci && a.level>1 && !markers(prior.title).isEmpty && a.title.count<=16 {
                a.body.insert(Passage(text: a.title),at: 0)
                a.title=prior.title
                a.level=prior.level
                a.volume=prior.volume
                grouped.removeLast()
            }
        }
        if let parent=parentLevel, genre != nil && Genre(a.title)==nil { a.level=max(parent+1,a.level) }
        grouped.append(a)
    }
    let pairs = try attachNotes(&grouped,check: check)
    for i in grouped.indices { try check(); classify(&grouped[i]) }
    return (grouped,pairs)
}
