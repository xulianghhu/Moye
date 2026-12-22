import Foundation

enum Punctuation: Int, CaseIterable {
    case original, vermilion
    var title: String {
        switch self {
        case .original: return "原有样式"
        case .vermilion: return "朱色句读"
        }
    }
}

struct Run {
    var text: String
    var y: CGFloat
    let size: CGFloat
    var offset: CGFloat = 0
    var link: Int?
    var definition = false
    var accent = false
    var wood = false
    var invisible = false
    var quote = false
    var wave = false
    var pitch: CGFloat { size * 1.035 }
    var end: CGFloat { quote ? y : y + (link == nil ? measure(text,wood)*pitch : markerHeight(size)) }
}

func columnRight(halfRail: Bool, verso: Bool) -> CGFloat {
    halfRail ? (verso ? 506.75 : 453.25) : 503
}

struct Column {
    var runs: [Run] = []
    var target: Int?
    var indexTarget: Int?
    var layer = Layer.plain
    var stamp = false
    var pageLabel = false
}

struct Leaf {
    var section: String
    var columns = [Column]()
    var back = 0
    var savedLayer: Layer?
    var origin = 0
    var railLayer: Layer? { savedLayer ?? columns.first(where: { $0.layer != .plain })?.layer }
}

struct Entry: Equatable {
    let title: String
    let level: Int
    let page: Int
    var sub = ""
    var bookmarkOnly = false
}

func width(_ c: Character) -> CGFloat {
    switch c {
    case "，","。","、": return 320/1024
    case "【","】","（","）","(",")","《","》","〈","〉","「","」","『","』","“","”","‘","’","〔","〕","〖","〗","：",",",".",":",";","·","．": return 730/1024
    default: return 1
    }
}
func units(_ s: String) -> CGFloat { s.reduce(0) { $0 + width($1) } }

// Separate codepoints in InkWood preserve the original punctuation on copy.
let redStops = Set("。｡．﹒︒.！﹗︕!？﹖︖?，﹐︐,、､﹑︑：﹕︓:；﹔︔;")
func useStop(_ c: Character, after previous: Character?) -> Bool {
    // Leave decimals, times and Latin text in the original typecase.
    if c.isASCII && ".,:;!?".contains(c), let p = previous, p.isASCII && (p.isLetter || p.isNumber) { return false }
    return true
}

// Same advances as InkWood.ttf, in the rotated font's 1024-unit em.
func advance(_ c: Character, _ wood: Bool, after previous: Character? = nil) -> CGFloat {
    guard wood else { return width(c) }
    if !useStop(c,after: previous) { return width(c) }
    switch c {
    case "。","｡","．","﹒","︒",".","！","﹗","︕","!","？","﹖","︖","?": return 176/1024
    case "，","﹐","︐",",": return 200/1024
    case "、","､","﹑","︑": return 168/1024
    case "：","﹕","︓",":","；","﹔","︔",";": return 232/1024
    case "…","—": return 528/1024
    case "《","》": return 288/1024
    case "【","】","（","）","(",")","〔","〕": return 352/1024
    default: return width(c)
    }
}
private func measure(_ s: String,_ wood: Bool) -> CGFloat {
    guard wood else { return units(s) }
    var previous: Character?, sum: CGFloat = 0
    for c in s {
        sum += advance(c,true,after: previous)
        previous = c
    }
    return sum
}

let quotationMarks = Set("「」『』“”‘’﹁﹂﹃﹄〝〞〟«»‹›\"'＂＇")

private func titleNote(_ part: String) -> Bool {
    part.first == "【" && !part.dropFirst().dropLast().allSatisfy { $0.isASCII && $0.isNumber }
}

// Break only visible text, then put each original mark back at its reading
// position as zero-advance PDF text. A quote cannot force a new line.
struct Quotations {
    var visible = ""
    var marks = [Int:String]()
    init?(_ text: String, title: Bool = false) {
        let brackets = title && text.contains("【") && !text.numberedWork
        guard brackets || text.contains(where: quotationMarks.contains) else { return nil }
        let chars = Array(text)
        var hidden = Set<Int>(), pending = [Character:Int]()
        if brackets {
            var start = 0
            for (part,note) in tokens(text) {
                let end = start + part.count
                if note && titleNote(part) {
                    hidden.insert(start)
                    hidden.insert(end-1)
                }
                start = end
            }
        }
        func word(_ i: Int) -> Bool {
            chars.indices.contains(i) && (chars[i].isNumber ||
                (chars[i].isLetter && chars[i].unicodeScalars.first?.properties.isIdeographic != true))
        }
        for (i,c) in chars.enumerated() where quotationMarks.contains(c) {
            if "'’＇".contains(c) && word(i-1) && word(i+1) { continue }
            if "\"'＂＇".contains(c) {
                if let start = pending.removeValue(forKey: c) {
                    hidden.insert(start)
                    hidden.insert(i)
                } else if !word(i-1) { pending[c] = i }
            } else if c == "’" && word(i-1) && pending["‘"] == nil {
                continue
            } else {
                if c == "‘" { pending[c] = i }
                if c == "’" { pending["‘"] = nil }
                hidden.insert(i)
            }
        }
        guard !hidden.isEmpty else { return nil }
        var pos = 0
        for (i,c) in chars.enumerated() {
            if hidden.contains(i) { marks[pos,default: ""].append(c) }
            else { visible.append(c); pos += 1 }
        }
    }

    func restore(_ rows: [Column]) -> [Column] {
        var result = rows, offset = 0
        var pending = marks.keys.sorted().makeIterator()
        var next = pending.next()
        for i in result.indices {
            var runs = [Run]()
            for run in result[i].runs {
                let stop = offset + run.text.count
                var rest = run
                while let at = next, at <= stop {
                    if at > offset {
                        var head = rest
                        head.text = String(rest.text.prefix(at-offset))
                        runs.append(head)
                        rest.text.removeFirst(at-offset)
                        rest.y = head.end
                        offset = at
                    }
                    runs.append(Run(text: marks[at]!,y: rest.y,size: run.size,offset: run.offset,invisible: true,quote: true))
                    next = pending.next()
                }
                if !rest.text.isEmpty { runs.append(rest) }
                offset = stop
            }
            result[i].runs = runs
        }
        return result
    }
}

func number(_ n: Int) -> String {
    let digits = Array("〇一二三四五六七八九")
    if n < 10 { return String(digits[n]) }
    if n >= 100 { return String(String(n).compactMap { $0.wholeNumberValue.map { digits[$0] } }) }
    return (n < 20 ? "" : String(digits[n/10])) + "十" + (n%10 == 0 ? "" : String(digits[n%10]))
}

private func tokens(_ text: String) -> [(String, Bool)] {
    var result = [(String, Bool)]()
    var start = text.startIndex
    let pairs: [Character:Character] = ["【":"】","（":"）","(":")","〔":"〕"]
    var stack = [Character]()
    var left = start
    for i in text.indices {
        let c = text[i]
        if let end = pairs[c] {
            if stack.isEmpty { left = i }
            stack.append(end)
        } else if stack.last == c {
            stack.removeLast()
            if stack.isEmpty {
                if left > start { result.append((String(text[start..<left]), false)) }
                result.append((String(text[left...i]),true))
                start = text.index(after: i)
            }
        }
    }
    if start < text.endIndex { result.append((String(text[start...]),false)) }
    return result
}

private let top: CGFloat = 65, bottom: CGFloat = 713
private let noStart = Set("，。！？；：、）】》”’〕〉〗」』,.;:?!")
private let woodNoStart = noStart.union(redStops)
private let noEnd = Set("（【《“‘〔〈〖「『")

func couplets(_ text: String) -> [String]? {
    guard text.count >= 24, !text.contains("【"), !text.contains("（") else { return nil }
    var lines = [String](), line = ""
    var length = 0
    for c in text {
        if "，。！？；".contains(c) {
            if length == 0 { length = line.count }
            guard (length == 5 || length == 7), line.count == length else { return nil }
            lines.append(line+String(c))
            line = ""
        } else {
            line.append(c)
            if line.count > 7 { return nil }
        }
    }
    guard line.isEmpty, lines.count >= 4, lines.count.isMultiple(of: 2) else { return nil }
    return stride(from: 0,to: lines.count,by: 2).map { lines[$0]+lines[$0+1] }
}

private func heading(_ source: String, level: Int, index: Bool, limit: CGFloat = bottom, wood: Bool = false) -> [Column] {
    let quotes = wood ? Quotations(source) : nil
    let text = quotes?.visible ?? source
    if let quotes, text.isEmpty { return quotes.restore([Column(runs: [Run(text: "",y: top,size: 28)])]) }
    let y: CGFloat = level == 1 ? top : (index ? 157 : 96)
    let size: CGFloat = level == 1 ? 30 : (index ? 26 : 28)
    // The bracketed name in a numbered work is the title, not a small annotation.
    let parts = (text.numberedWork ? [(text,false)] : tokens(text)).map { part,note in
        let bare = wood && note && titleNote(part)
        return (bare ? String(part.dropFirst().dropLast()) : part,note,bare)
    }
    let total = parts.reduce(CGFloat(0)) { $0 + measure($1.0,wood && $1.1)*($1.1 ? 0.55 : 1) }
    let scale = min(size, (limit-y)/(max(1,total)*1.035))
    var rows = [Column()]
    var cursor = y
    for (part, note, bare) in parts {
        let font = max(18,scale) * (note ? 0.55 : 1)
        let marks = wood && note
        let length = measure(part,marks)*font*1.035
        if note && length <= limit-y && cursor+length > limit+0.01 {
            rows.append(Column())
            cursor = y
        }
        if bare { rows[rows.count-1].runs.append(Run(text: "【",y: cursor,size: font,invisible: true,quote: true)) }
        var line = ""
        var start = cursor
        for c in part {
            let step = font*1.035*advance(c,marks,after: line.last)
            if cursor+step > limit+0.01 {
                if !line.isEmpty { rows[rows.count-1].runs.append(Run(text: line, y: start, size: font,wood: marks)) }
                rows.append(Column())
                cursor = y
                start = y
                line = ""
            }
            line.append(c)
            cursor += step
        }
        if !line.isEmpty { rows[rows.count-1].runs.append(Run(text: line, y: start, size: font,wood: marks)) }
        if bare { rows[rows.count-1].runs.append(Run(text: "】",y: cursor,size: font,invisible: true,quote: true)) }
    }
    return quotes?.restore(rows) ?? rows
}

private func indexLabel(_ text: String, subtitle: Bool, wood: Bool) -> [Run] {
    let quotes = wood ? Quotations(text,title: true) : nil
    let visible = quotes?.visible ?? text
    let size = min(subtitle ? 17 : 28,(subtitle ? 144 : 420)/(max(1,measure(visible,wood))*1.035))
    let run = Run(text: visible,y: subtitle ? 438 : 114,size: size,wood: wood)
    return quotes?.restore([Column(runs: [run])])[0].runs ?? [run]
}

private func prose(_ text: String, continued: Bool = false, runningVerse: Bool = false,
                   style: Punctuation = .original, filtered: Bool = false) -> [Column] {
    let wood = style == .vermilion
    if wood && !filtered, let quotes = Quotations(text) {
        let rows = quotes.visible.isEmpty ? [Column(runs: [Run(text: "",y: top,size: 28)])] :
            prose(quotes.visible,continued: continued,runningVerse: runningVerse,style: style,filtered: true)
        return quotes.restore(rows)
    }
    if !continued && !runningVerse, let pairs = couplets(text) { return pairs.flatMap { prose($0,style: style,filtered: filtered) } }
    let size: CGFloat = runningVerse ? 28 : 29.5, pitch = size*1.035
    let parts = tokens(text)
    let count = parts.reduce(0) { sum, part in
        sum + (wood && part.1 ? part.0.lazy.filter { !$0.isPunctuation }.count : part.0.count)
    }
    let verse = count <= 24 && !text.contains("【") && !text.contains("（")
    var cursor = top + (continued || verse || runningVerse ? 0 : pitch)
    let empty = Column(layer: runningVerse ? .verse : .plain)
    var rows = [Column](), row = empty
    func flush() {
        if !row.runs.isEmpty { rows.append(row) }
        row = empty
        cursor = top
    }
    let forbiddenStart = wood ? woodNoStart : noStart
    for (index,pair) in parts.enumerated() {
        let (part,note) = pair
        if note {
            let following = index+1 < parts.count ? parts[index+1].0.prefix(while: forbiddenStart.contains) : ""
            let groups = glossAtoms(part,wood: wood)
            for (j,atom) in groups.enumerated() {
                let reserve = j+1 == groups.count ? measure(String(following),wood)*pitch : 0
                let height = atom.height(size,wood)
                if cursor+height+reserve > bottom { flush() }
                row.runs += atom.glossRuns(at: cursor)
                cursor += height
            }
            continue
        }
        let chars = Array(part)
        var i = 0
        while i < chars.count {
            var j = i, used: CGFloat = 0
            while j < chars.count {
                let step = advance(chars[j],wood,after: j > i ? chars[j-1] : nil)*pitch
                if cursor+used+step > bottom { break }
                used += step
                j += 1
            }
            if j == i { flush(); continue }
            if j < chars.count {
                func forbidden(_ pos: Int) -> Bool {
                    forbiddenStart.contains(chars[pos]) || noEnd.contains(chars[pos-1]) ||
                    (wood && "…—".contains(chars[pos]) && chars[pos] == chars[pos-1])
                }
                while j > i+1 && forbidden(j) { j -= 1 }
                if j == i+1 && !row.runs.isEmpty && forbidden(j) {
                    flush()
                    continue
                }
            }
            let run = Run(text: String(chars[i..<j]), y: cursor, size: size,wood: wood)
            row.runs.append(run)
            cursor = run.end
            i = j
            if i < chars.count { flush() }
        }
    }
    flush()
    return rows
}

private func markerHeight(_ size: CGFloat) -> CGFloat { max(17,size*0.68) }

private struct Atom {
    let text: String
    let link: Int?
    var gloss: [Run]?
    func glossRuns(at y: CGFloat) -> [Run] {
        (gloss ?? []).map { run in
            var shifted = run
            shifted.y += y
            return shifted
        }
    }
    var first: Character { text.first! }
    func height(_ size: CGFloat,_ wood: Bool = false, after previous: Character? = nil) -> CGFloat {
        if let gloss {
            let end = gloss.map(\.end).max() ?? 0
            return end == 0 ? 0 : end + (wood ? 2 : 1)
        }
        return link == nil ? advance(first,wood,after: previous)*size*1.035 : markerHeight(size)
    }
}

// Keep a gloss and its following stop in the same line-breaking pass as the
// base text. A pair is short enough to fit even beside an editorial stamp.
private func glossAtoms(_ text: String,wood: Bool) -> [Atom] {
    let chars = Array(text)
    // Balance visible characters, but keep source ranges for PDF reading order.
    let visible = chars.indices.filter { !wood || !chars[$0].isPunctuation }
    if visible.isEmpty {
        return [Atom(text: text,link: nil,gloss: [Run(text: text,y: 0,size: 14,invisible: true,quote: true)])]
    }
    var titles = IndexSet()
    if wood {
        var start: Int?
        for (j,c) in chars.enumerated() {
            if c == "《" { start = j+1 }
            if c == "》", let begin = start { titles.insert(integersIn: begin..<j); start = nil }
        }
    }
    func boundary(_ n: Int) -> Int { n == 0 ? 0 : n == visible.count ? chars.count : visible[n] }
    func line(_ range: Range<Int>, _ x: CGFloat) -> [Run] {
        var runs = [Run](), start = range.lowerBound, y: CGFloat = 0
        while start < range.upperBound {
            let hidden = wood && chars[start].isPunctuation
            let wave = titles.contains(start)
            var end = start+1
            while end < range.upperBound && (wood && chars[end].isPunctuation) == hidden && titles.contains(end) == wave { end+=1 }
            let run = Run(text: String(chars[start..<end]),y: y,size: 14,offset: x,wood: wood,
                          invisible: hidden,quote: hidden,wave: wave && !hidden)
            runs.append(run)
            y = run.end
            start = end
        }
        return runs
    }
    var result = [Atom](), i = 0
    func legal(_ j: Int) -> Bool {
        wood || j == chars.count || (!noStart.contains(chars[j]) && chars[j] != ")" &&
            !noEnd.contains(chars[j-1]) && chars[j-1] != "(")
    }
    while i < visible.count {
        var end = min(visible.count,i+60)
        while end>i+2 && !legal(end) { end -= 1 }
        let middle = (i+end+1)/2
        let split = (max(i+1,end-36)..<min(end,i+37)).filter(legal).min { abs($0-middle)<abs($1-middle) } ?? (end-i <= 36 ? end : middle)
        let lo = boundary(i), mid = boundary(split), hi = boundary(end)
        let runs = line(lo..<mid,mid == hi ? 0 : 8.1) + line(mid..<hi,-8.1)
        result.append(Atom(text: String(chars[lo..<hi]),link: nil,gloss: runs))
        i = end
    }
    return result
}

private func atoms(_ s: String, links: [String:Int], glosses: Bool = false, wood: Bool = false) -> [Atom] {
    var result = [Atom]()
    var start = s.startIndex
    func add(_ text: Substring) {
        if glosses {
            for (part,note) in tokens(String(text)) {
                if note { result += glossAtoms(part,wood: wood) }
                else { for c in part { result.append(Atom(text: String(c),link: nil)) } }
            }
            return
        }
        for c in text { result.append(Atom(text: String(c),link: nil)) }
    }
    for (name,r) in markers(s) {
        guard let id = links[name] else { continue }
        add(s[start..<r.lowerBound])
        result.append(Atom(text: name,link: id))
        start = r.upperBound
    }
    add(s[start...])
    return result
}

private func flow(_ a: [Atom], layer: Layer, size: CGFloat, first: CGFloat,
                  normal: CGFloat = top, stamp: Bool = false, wood: Bool = false, filtered: Bool = false) -> [Column] {
    if wood && !filtered, let quotes = Quotations(a.map(\.text).joined(),title: layer == .subtitle) {
        var links = [String:Int]()
        for atom in a { if let id = atom.link { links[atom.text] = id } }
        let visible = atoms(quotes.visible,links: links,glosses: a.contains { $0.gloss != nil },wood: true)
        let rows = visible.isEmpty ? [Column(runs: [Run(text: "",y: first,size: size)],layer: layer)] :
            flow(visible,layer: layer,size: size,first: first,normal: normal,stamp: stamp,wood: true,filtered: true)
        return quotes.restore(rows)
    }
    let n = a.count
    guard n>0 else { return [] }
    let strong = Set("。！？；"), weak = Set("，、：")
    let heights = a.indices.map { a[$0].height(size,wood,after: $0 > 0 ? a[$0-1].text.last : nil) }
    let forbiddenStart = wood ? woodNoStart : noStart
    var cut = [Int](repeating: 0,count: n)
    var score = [CGFloat](repeating: 0,count: n+1)
    // Optimise the whole stanza, rather than stranding a short phrase at its end.
    for i in (0..<n).reversed() {
        let space = bottom-(i==0 ? first : normal)
        var height: CGFloat = 0, best = CGFloat.infinity
        for j in i..<n {
            height += heights[j]
            if height>space+0.01 { break }
            let end = j+1
            let c = a[j].first
            if end<n && (a[end].link != nil || forbiddenStart.contains(a[end].first) || (a[j].gloss == nil && noEnd.contains(c))) { continue }
            if wood && end<n && "…—".contains(c) && a[end].first == c { continue }
            let penalty: CGFloat
            if layer.poem {
                penalty = end==n || strong.contains(c) ? 0 : weak.contains(c) ? 1 : 25
            } else {
                penalty = end==n || strong.contains(c) ? 0 : weak.contains(c) ? 0.32 : 0.85
            }
            let blank = (space-height)/size
            let ragged = layer.poem ? pow((height-480)/225,2) : (end==n ? (height<size*3 && i>0 ? 3 : 0) : 0.09*blank*blank)
            let cost = score[end] + penalty + ragged + (layer.poem ? 1.65 : 4)
            if cost < best { best=cost; cut[i]=end }
        }
        if cut[i]==0 { cut[i]=i+1; best=score[i+1]+100 }
        score[i]=best
    }
    var rows = [Column](), i=0
    while i<n {
        var row=Column(layer: layer,stamp: i==0 && stamp)
        var y = i==0 ? first : normal
        let end=cut[i]
        while i<end {
            let begin=i
            i+=1
            if a[begin].gloss != nil {
                row.runs += a[begin].glossRuns(at: y)
                y += heights[begin]
                continue
            }
            if a[begin].link == nil {
                while i<end && a[i].link == nil && a[i].gloss == nil { i+=1 }
            }
            let text = a[begin..<i].map(\.text).joined()
            let run = Run(text: text,y: y,size: size,link: a[begin].link,
                          definition: layer == .notes && begin==0,wood: wood)
            row.runs.append(run)
            y=run.end
        }
        rows.append(row)
    }
    return rows
}

private func typeset(_ article: Article, smart: Bool, style: Punctuation, check: () throws -> Void,
                     previousLayer: Layer = .plain, carry: Column? = nil) throws -> [Column] {
    let wood = style == .vermilion
    var cols = carry.map { [$0] } ?? []
    let enhanced = smart && (article.annotated || article.genre != nil || article.body.contains { $0.layer != .plain })
    let author = article.title.isEmpty ? "" : article.byline
    let authorSize: CGFloat = 17
    let limit = bottom - (author.isEmpty ? 0 : 30 + units(author)*authorSize*1.035)
    if !article.title.isEmpty {
        let tagged = article.title.hasSuffix("【有序】")
        if let edition = article.imprint {
            cols = heading(edition.title,level: article.level,index: false,limit: limit-10,wood: true)
            // Keep the original identifier and delimiters in PDF reading order.
            let small = min(8,30/(units(edition.prefix)*1.035))
            cols[0].runs.insert(Run(text: edition.prefix,y: 96-units(edition.prefix)*small*1.035,size: small,invisible: true),at: 0)
            let end = cols.last!.runs.last!.end
            cols[cols.count-1].runs.append(Run(text: "】",y: end,size: 8,invisible: true))
        } else if enhanced && (article.genre != nil || article.cleanTitle != article.title) {
            let raw = tagged ? String(article.title.dropLast(4)) : article.title
            let marks = wood ? Quotations(raw,title: true) : nil
            let title = atoms(marks?.visible ?? raw,links: article.links)
            let start: CGFloat = article.volume.isEmpty ? 92 : max(128,top+units(article.volume)*24+16)
            var size: CGFloat = 31
            let hidden = wood && tagged ? Quotations("【有序】",title: true) : nil
            var tag = Run(text: hidden?.visible ?? "【有序】",y: 0,size: 16.5,wood: wood)
            let reserve: CGFloat = tagged ? (wood ? tag.end : 66) : 0
            while size>18 && title.reduce(CGFloat(0),{ $0+$1.height(size) }) > limit-start-reserve { size-=0.5 }
            cols = flow(title,layer: .plain,size: size,first: start,wood: wood,filtered: wood)
            if let marks {
                if cols.isEmpty { cols = [Column(runs: [Run(text: "",y: start,size: size)])] }
                cols = marks.restore(cols)
            }
            if tagged {
                tag.y = cols.last?.runs.last?.end ?? start
                if cols.isEmpty || tag.end > bottom { cols.append(Column()); tag.y = start }
                cols[cols.count-1].runs += hidden?.restore([Column(runs: [tag])])[0].runs ?? [tag]
            }
            if !article.volume.isEmpty {
                cols[0].runs.insert(Run(text: article.volume,y: top,size: 23,accent: true),at: 0)
            }
        } else {
            let title = article.inlineAuthor ? String(article.title.dropLast(author.count)) : article.title
            cols = heading(title,level: article.level,index: false,limit: limit,wood: wood)
            if !article.volume.isEmpty {
                cols.insert(Column(runs: [Run(text: article.volume,y: top,size: 26,accent: true)]),at: 0)
            }
        }
        if !author.isEmpty, let last = cols.last?.runs.last {
            if last.end > limit, last.link == nil, last.text.count > 2 {
                var tail = last
                tail.text = String(last.text.suffix(2))
                tail.y = 96
                let j = cols[cols.count-1].runs.count-1
                cols[cols.count-1].runs[j].text.removeLast(2)
                cols.append(Column(runs: [tail]))
            }
            let y = cols.last!.runs.last!.end
            let run = Run(text: author,y: y <= limit ? y+24 : 96,size: authorSize)
            if y <= limit { cols[cols.count-1].runs.append(run) }
            else { cols.append(Column(runs: [run])) }
        }
    }
    var previous = previousLayer
    for (j,p) in article.body.enumerated() {
        if j%50==0 { try check() }
        let kind=p.layer
        let stamp=kind.stamp && kind != previous
        previous=kind
        if j == 0 && !author.isEmpty && !article.inlineAuthor { continue }
        if kind == .runningVerse || (kind == .plain && (!article.annotated || !markers(p.text).contains(where: { article.links[$0.0] != nil }))) {
            cols += prose(p.text,runningVerse: kind == .runningVerse,style: style)
            continue
        }
        if style != .original, kind == .plain || kind == .verse || kind == .lyric || kind == .original,
           p.text.contains(where: { "【（(〔".contains($0) }) {
            let mixed = atoms(p.text,links: article.links,glosses: true,wood: wood)
            if mixed.contains(where: { $0.gloss != nil }) {
                let size: CGFloat = kind.poem ? 28 : 29.5
                let y = top + (kind == .lyric ? 11 : 0)
                cols += flow(mixed,layer: kind,size: size,first: y+(kind == .verse ? 0 : size),normal: y,wood: wood)
                continue
            }
        }
        // A paired straight quote can span more than one verse line.
        let verseQuotes = wood && kind == .verse ? Quotations(p.text) : nil
        let a=atoms(verseQuotes?.visible ?? p.text,links: article.links)
        if kind == .subtitle, let y=cols.last?.runs.last?.end, y+24+a.reduce(CGFloat(0),{ $0+$1.height(20) })<=bottom {
            let sub = flow(a,layer: kind,size: 20,first: y+24,wood: wood)
            if let row=sub.first { cols[cols.count-1].runs += row.runs }
            continue
        }
        if kind == .verse {
            var lines = [Column]()
            var start=0
            var end=0
            while end<a.count {
                end+=1
                if end<a.count && !"。！？".contains(a[end-1].first) { continue }
                if style != .original {
                    while end<a.count && (a[end].link != nil || noStart.contains(a[end].first)) { end+=1 }
                }
                lines += flow(Array(a[start..<end]),layer: kind,size: 28,first: top,wood: wood,filtered: wood)
                start=end
            }
            if lines.isEmpty, verseQuotes != nil { lines = [Column(runs: [Run(text: "",y: top,size: 28)],layer: kind)] }
            cols += verseQuotes?.restore(lines) ?? lines
            continue
        }
        let size: CGFloat
        switch kind {
        case .lyric: size=28
        case .notes: size=22
        case .source,.subtitle: size=20
        case .summary: size=21
        case .review,.prelude: size=22.7
        case .explanation: size=23.8
        default: size=26.5
        }
        let y = top + (kind == .lyric ? 11 : kind == .summary ? 20 : 0)
        var first = y + (stamp ? 58 : kind == .notes ? 0 : kind == .source ? 48 : size)
        var join = false
        if kind == .notes && !stamp, let end=cols.last?.runs.last?.end {
            let candidate=end+size*1.1
            let length=a.reduce(CGFloat(0),{ $0+$1.height(size) })
            if candidate+length<=bottom || (candidate<bottom-12*size && length>bottom-top) {
                first=candidate
                join=true
            }
        }
        var rows=flow(a,layer: kind,size: size,first: first,normal: y,stamp: stamp,wood: wood)
        if join && !rows.isEmpty { cols[cols.count-1].runs += rows.removeFirst().runs }
        cols += rows
    }
    if let end=cols.lastIndex(where: { $0.layer == .lyric }), end>=11,
       let begin=cols.firstIndex(where: { $0.layer == .lyric }), begin<6,
       !cols[begin...end].contains(where: { $0.runs.contains { $0.size == 14 } }) {
        for size in [27.0,26.0,25.0,24.0] {
            let rows=article.body.filter { $0.layer == .lyric }.flatMap {
                flow(atoms($0.text,links: article.links),layer: .lyric,size: size,first: top+11+size,normal: top+11,wood: wood)
            }
            if begin+rows.count<=11 && cols[begin...end].allSatisfy({ $0.layer == .lyric }) {
                cols.replaceSubrange(begin...end,with: rows)
                break
            }
        }
    }
    return cols
}

// Count the rendered opening, including wrapped titles and separate bylines.
// Keep one- and two-column poems intact; longer works can start with one column.
private func openingColumns(_ rows: [Column]) -> Int {
    var titleEnd: Int?
    for (i,row) in rows.prefix(11).enumerated() {
        let text = row.runs.map(\.text).joined()
        guard let end = titleEnd else {
            if text.contains("】") { titleEnd = i }
            continue
        }
        if row.layer.poem || (row.layer == .plain && (i > end+1 || text.contains(where: { "，。！？；".contains($0) }))) {
            return rows.count-i <= 2 ? rows.count : i+1
        }
    }
    return min(11,rows.count)
}

final class Layout {
    var content = [Leaf]()
    var index = [Leaf]()
    var entries = [Entry]()
    var pairs = 0
    var poemPage: Int?
    var notesPage: Int?
    var dualPage: Int?
    let title: String
    private var remaining = [Article]()
    private var part = 0
    private var passage = 0
    private var offset: String.Index?
    private var section = "正文"
    private var sections = false
    private var names = [String:Int]()
    private var bookmarked = Set<Layer>()
    private var starts = [Int:Int]()
    private var menu = [Entry]()
    private var numbered = false
    private var overview = false
    private var indexSpan: (pages: Int, last: String)?
    private var menuCursor = 0
    private var pending = ArraySlice<Column>()
    private var approximateFrom: Int?
    var provisional: Bool { approximateFrom != nil }
    private let smart: Bool
    private let style: Punctuation
    private(set) var halfRail: Bool
    private var sourceOffset = 0
    private var exportParts = [Article]()
    private var compositionCost = 0
    var bodyDone: Bool { part == remaining.count }
    var indexDone: Bool { menuCursor == menu.count && pending.isEmpty }
    var readyBody: Int { content.count - (bodyDone ? 0 : 1) }
    var itemCount: Int { menu.isEmpty ? entries.filter { !$0.bookmarkOnly }.count : menu.count }
    var count: Int { index.count+content.count }
    var sample: Int { index.count }

    init(_ book: Book, smart: Bool = true, preview: Bool = false, style: Punctuation = .original,
         halfRail: Bool = false, check: () throws -> Void) throws {
        title = book.title
        self.smart = smart
        self.style = style
        self.halfRail = halfRail
        let (parts,links) = try articles(book,smart: smart,wood: style == .vermilion,check: check)
        pairs = links
        sections = parts.contains { $0.level > 1 }
        names = Dictionary(grouping: parts,by: \.cleanTitle).mapValues(\.count)
        if preview {
            remaining = parts
            numbered = smart && (pairs>0 || parts.contains(where: \.isPoem))
            for (i,p) in parts.enumerated() {
                try check()
                menu += headings(p,page: i)
            }
            if menu.isEmpty { menu = [Entry(title: title,level: 1,page: 0)] }
            let roots = menu.filter { $0.level == 1 }
            overview = numbered && menu.count>22 && (2...10).contains(roots.count) && menu.first?.level==1
            index = [Leaf(section: "目錄",columns: [Column(runs: [Run(text: "目錄",y: 96,size: 31)])])]
            if overview {
                for e in roots {
                    let runs = indexLabel(e.title,subtitle: false,wood: style == .vermilion)
                    index[0].columns.append(Column(runs: runs,target: e.page,pageLabel: true))
                }
            }
            try extendIndex(through: 1,check: check)
            if halfRail && !indexDone { indexSpan = try measureIndex(check: check) }
            try extendBody(through: 7,check: check)
            return
        }
        try compose(parts,check: check)
        if content.count > 64 { exportParts = parts }
        makeIndex()
    }

    private init(replaying plan: Layout) {
        title = plan.title
        smart = plan.smart
        style = plan.style
        halfRail = plan.halfRail
        sections = plan.sections
        names = plan.names
        pairs = plan.pairs
    }

    // Keep page/outline coordinates during preflight, not all the glyph runs.
    // A final partial leaf must stay mutable until the next article has started.
    private func compose(_ parts: [Article], check: () throws -> Void,
                         emit: ((Int,Leaf) throws -> Void)? = nil) throws {
        var flushed = 0
        func flush(_ end: Int) throws {
            while flushed < end {
                try emit?(flushed,content[flushed])
                if halfRail { content[flushed].savedLayer = content[flushed].railLayer }
                content[flushed].columns = []
                flushed += 1
            }
        }
        for p in parts {
            try check()
            let rows = try typeset(p,smart: smart,style: style,check: check)
            try append(p,rows: rows,first: true)
            if content.count - flushed > 64 { try flush(content.count-1) }
        }
        if flushed > 0 || emit != nil { try flush(content.count) }
        if entries.isEmpty { entries.append(Entry(title: title, level: 1, page: 0)) }
    }

    func writeBody(check: () throws -> Void, draw: @escaping (Int,Leaf) throws -> Void) throws {
        if exportParts.isEmpty {
            for (i,page) in content.enumerated() { try draw(i,page) }
            return
        }
        let writer = Layout(replaying: self)
        try writer.compose(exportParts,check: check) { i,leaf in
            guard i < self.content.count else { throw Problem("两次排版页数不一致。") }
            var page = leaf
            page.back = self.content[i].back
            try draw(i,page)
        }
        guard writer.content.count == content.count, writer.entries == entries else {
            throw Problem("两次排版的页数或目录不一致。")
        }
    }

    private func headings(_ p: Article, page: Int) -> [Entry] {
        var result = [Entry]()
        let label = p.cleanTitle.isEmpty ? p.title : p.cleanTitle
        if !p.volume.isEmpty { result.append(Entry(title: p.volume,level: max(1,p.level-1),page: page)) }
        if p.level > 0 {
            var sub = p.body.first(where: { $0.layer == .subtitle })?.text ?? ""
            if sub.isEmpty && names[label,default: 0]>1, let poem=p.body.first(where: { $0.layer.poem }) {
                sub=String(removingNotes(poem.text,links: p.links).prefix(while: { !"，。！？；、".contains($0) }).prefix(9))
            }
            result.append(Entry(title: p.imprint?.label ?? label,level: p.level,page: page,sub: removingNotes(sub,links: p.links)))
        }
        return result
    }

    private func append(_ p: Article, rows: [Column], first: Bool) throws {
        if first {
            sourceOffset = p.origin
            let major = p.level == 1 || !p.volume.isEmpty
            let enhanced = p.genre != nil || p.annotated
            let label = p.cleanTitle.isEmpty ? p.title : p.cleanTitle
            if major || (enhanced && p.imprint == nil) { section = label }
            let used = content.last?.columns.count ?? 0
            let work = p.title.numberedWork
            let keep: Int
            if p.volumeWork {
                keep = openingColumns(rows)
            } else if work {
                keep = rows.count <= 11 ? rows.count : min(11,heading(p.title,level: p.level,index: false).count+2)
            } else {
                keep = rows.lastIndex(where: { $0.layer.poem }).map { $0+1 } ?? 0
            }
            if content.isEmpty || used >= 11 || (major && (sections || p.title.volumeHeading))
                || (!work && enhanced && p.level>0 && rows.count>11)
                || (keep<=11 && 11-used<keep) || (!work && p.level>0 && used==10 && rows.first?.layer == .plain) {
                content.append(Leaf(section: section))
            }
            if remaining.isEmpty { entries += headings(p,page: content.count-1) }
            else { starts[part] = content.count-1 }
            bookmarked.removeAll()
        }
        for (k,row) in rows.enumerated() {
            let filled=content[content.count-1].columns.count
            if filled==11 || (filled==10 && row.stamp && k+1<rows.count && rows[k+1].layer == row.layer) {
                content.append(Leaf(section: section))
            }
            if row.layer.poem && poemPage==nil { poemPage=content.count-1 }
            if dualPage == nil && row.runs.contains(where: { $0.size == 14 }) { dualPage=content.count-1 }
            if row.layer == .notes && notesPage==nil && poemPage != nil { notesPage=content.count-1 }
            if row.stamp && p.level>0 && bookmarked.insert(row.layer).inserted {
                entries.append(Entry(title: row.layer.rawValue,level: p.level+1,page: content.count-1,bookmarkOnly: true))
            }
            if !remaining.isEmpty {
                if content[content.count-1].columns.isEmpty { content[content.count-1].origin = sourceOffset }
                for run in row.runs { sourceOffset += run.text.count }
            }
            content[content.count-1].columns.append(row)
        }
        // Estimate aggregate PDF and layout work, including dense notes and sparse pages.
        compositionCost += rows.reduce(0) { $0 + 256 + 128 * $1.runs.count }
        let navigationCost = (entries.count + menu.count + pairs) * 2048
        guard compositionCost + navigationCost + content.count * 8192 <= 1024 * 1024 * 1024 else {
            throw Problem("版面、目录和注释的综合资源估算超过安全预算，请分卷处理。")
        }
    }

    // A partial last leaf can still accept text, including a joined footnote.
    // Keep it private until a subsequent column fixes the page boundary.
    func extendBody(through requested: Int, check: () throws -> Void) throws {
        guard requested >= readyBody else { return }
        let goal = max(requested+1,readyBody+8)
        while !bodyDone && readyBody < goal {
            try check()
            let original = remaining[part]
            let first = passage == 0 && offset == nil
            let previous = offset != nil ? original.body[passage].layer : passage>0 ? original.body[passage-1].layer : .plain
            var piece = original
            if !first { piece.title = ""; piece.volume = "" }
            piece.body = []
            var budget = 1024
            let continued = offset != nil
            while passage < original.body.count && budget > 0 && piece.body.count < 32 {
                let p = original.body[passage]
                let start = offset ?? p.text.startIndex
                let end = p.text.index(start,offsetBy: 1536,limitedBy: p.text.endIndex) ?? p.text.endIndex
                if end != p.text.endIndex || offset != nil {
                    if !piece.body.isEmpty && p.layer != .runningVerse &&
                        !(first && original.volumeWork && p.layer == .plain && !original.annotated) { break }
                    var s = String(p.text[start..<end])
                    if end != p.text.endIndex, p.layer == .verse, let stop = s.lastIndex(where: { "。！？".contains($0) }) {
                        let tail = s[s.index(after:stop)...].prefix(while: noStart.contains)
                        s = String(s[...stop]) + (style != .original ? String(tail) : "")
                    } else if end != p.text.endIndex && (p.layer == .runningVerse || (p.layer == .plain && !original.annotated)) {
                        // Leave lookahead for punctuation and paired marginalia at the boundary.
                        let rows = prose(s,continued: continued,runningVerse: p.layer == .runningVerse,style: style)
                        var length = 0, safe = 0, depth = 0
                        for row in rows.dropLast(2) {
                            for run in row.runs {
                                for c in run.text {
                                    if "【（(〔".contains(c) { depth += 1 }
                                    if "】）)〕".contains(c) { depth = max(0,depth-1) }
                                    length += 1
                                }
                            }
                            if depth == 0 { safe = length }
                        }
                        if safe > 0 { s = String(s.prefix(safe)) }
                        else if approximateFrom == nil { approximateFrom = part }
                    } else if end != p.text.endIndex {
                        if approximateFrom == nil { approximateFrom = part }
                    }
                    piece.body.append(Passage(text: s,layer: p.layer))
                    let next = p.text.index(start,offsetBy: s.count)
                    offset = next == p.text.endIndex ? nil : next
                    if offset == nil { passage += 1 }
                    break
                }
                piece.body.append(p)
                budget -= p.text.count
                passage += 1
            }
            let join = previous == .notes && piece.body.first?.layer == .notes && !continued
            let carry = join ? content[content.count-1].columns.removeLast() : nil
            let rows: [Column]
            if continued, let p = piece.body.first, p.layer == .plain && !original.annotated {
                rows = prose(p.text,continued: true,style: style)
            } else {
                rows = try typeset(piece,smart: smart,style: style,check: check,previousLayer: previous,carry: carry)
            }
            try append(original,rows: rows,first: first)
            if passage == original.body.count { part += 1; passage = 0 }
        }
    }

    // Count slots, not laid-out pages. Only unusually long entries can wrap at
    // the 18 pt minimum. Body parity must not depend on how far the user browsed.
    private func measureIndex(check: () throws -> Void) throws -> (Int,String) {
        var pages = 1, used = 1, last = "目錄"
        for (i,e) in menu.enumerated() {
            try check()
            if overview && e.level == 1 {
                guard i+1 < menu.count && menu[i+1].level > 1 else { continue }
                pages += 1
                used = 0
                last = e.title
            }
            let limit: CGFloat = numbered ? (e.sub.isEmpty ? 580 : 420) : bottom
            let capacity = Int((limit - (e.level == 1 ? top : 157))/(18*1.035))
            used += e.title.count <= capacity ? 1 :
                heading(e.title,level: e.level,index: true,limit: limit,wood: style == .vermilion).count
            pages += (used-1)/11
            used = (used-1)%11+1
        }
        return (pages,last)
    }

    // The cover is independent. A leaf keeps its recto's inscription even
    // when a volume or the body starts on its verso.
    func foldedRail(_ i: Int) -> (verso: Bool, section: String, layer: Layer?, folio: Int) {
        let body = i - index.count
        let position = body < 0 ? i : (indexSpan?.pages ?? index.count) + body
        let verso = !position.isMultiple(of: 2)
        let recto = body - (verso ? 1 : 0)
        let leaf: Leaf
        if body < 0 { leaf = index[i - (verso ? 1 : 0)] }
        else if recto < 0 { leaf = Leaf(section: indexSpan?.last ?? index[index.count-1].section) }
        else { leaf = content[recto] }
        return (verso,leaf.section,leaf.railLayer,position/2+1)
    }

    func setRail(_ half: Bool, check: () throws -> Void) throws {
        if half && indexSpan == nil && !indexDone { indexSpan = try measureIndex(check: check) }
        halfRail = half
    }

    func position(_ body: Int) -> Int { (indexSpan?.pages ?? index.count) + body }

    func indexOrigin(_ page: Int) -> Int? {
        guard page > 0, index.indices.contains(page),
              let n = index[page].columns.compactMap(\.target).first, remaining.indices.contains(n) else { return nil }
        return remaining[n].origin
    }

    func indexPage(near origin: Int?, check: () throws -> Void) throws -> Int {
        guard let origin else { return 0 }
        var i = overview ? 1 : 0
        while true {
            try extendIndex(through: i,check: check)
            if i >= readyIndex { return max(0,readyIndex-1) }
            if index[i].columns.contains(where: { col in
                guard let n = col.target, remaining.indices.contains(n) else { return false }
                return remaining[n].origin >= origin
            }) { return i }
            i += 1
        }
    }

    func bodyPage(near origin: Int, delta: Int, check: () throws -> Void) throws -> Int {
        while !bodyDone && content.last!.origin <= origin {
            try extendBody(through: readyBody,check: check)
        }
        let page = (content.prefix(readyBody).lastIndex(where: { $0.origin <= origin }) ?? 0) + delta
        try extendBody(through: page,check: check)
        return max(0,min(page,readyBody-1))
    }

    func target(_ page: Int, at point: CGPoint, check: () throws -> Void) throws -> Int? {
        guard (0..<readyIndex).contains(page), (56...722).contains(point.y) else { return nil }
        let right = columnRight(halfRail: halfRail,verso: !page.isMultiple(of: 2))
        let slot = Int(((right-point.x)/41).rounded())
        guard index[page].columns.indices.contains(slot), abs(point.x-(right-CGFloat(slot)*41)) <= 20,
              let ordinal = index[page].columns[slot].target else { return nil }
        while starts[ordinal] == nil && !bodyDone {
            try check()
            try extendBody(through: readyBody,check: check)
        }
        guard let target = starts[ordinal] else { throw Problem("目录条目无法定位到正文。") }
        try extendBody(through: target,check: check)
        return target
    }

    // Preview targets are article ordinals. Page numbers become known independently
    // as the user requests body pages, so opening the index never lays out the body.
    func extendIndex(through requested: Int, check: () throws -> Void) throws {
        while !indexDone && index.count <= requested+1 {
            try check()
            if pending.isEmpty {
                let e = menu[menuCursor]
                menuCursor += 1
                if overview && e.level == 1 {
                    guard menuCursor < menu.count, menu[menuCursor].level > 1 else { continue }
                    index.append(Leaf(section: e.title))
                }
                var rows = heading(e.title,level: e.level,index: true,limit: numbered ? (e.sub.isEmpty ? 580 : 420) : bottom,wood: style == .vermilion)
                for j in rows.indices { rows[j].target = e.page }
                if numbered {
                    if !e.sub.isEmpty {
                        rows[rows.count-1].runs += indexLabel(e.sub,subtitle: true,wood: style == .vermilion)
                    }
                    rows[rows.count-1].pageLabel = true
                }
                pending = rows[...]
            }
            if index[index.count-1].columns.count == 11 {
                index.append(Leaf(section: index[index.count-1].section))
            }
            index[index.count-1].columns.append(pending.removeFirst())
        }
    }

    var readyIndex: Int { index.count - (indexDone ? 0 : 1) }

    func indexLeaf(_ i: Int) -> Leaf {
        var leaf = index[i]
        if numbered {
            for j in leaf.columns.indices {
                guard leaf.columns[j].pageLabel, let target = leaf.columns[j].target else { continue }
                let page = target > (approximateFrom ?? Int.max) ? "待排" : starts[target].map { number($0+1) } ?? "待排"
                leaf.columns[j].runs.append(Run(text: page,y: 611,size: 16,accent: true))
            }
        }
        return leaf
    }

    private func makeIndex() {
        index = [Leaf(section: "目錄", columns: [Column(runs: [Run(text: "目錄", y: 96, size: 31)])])]
        let numbered = smart && (pairs>0 || poemPage != nil)
        let menu=entries.filter { !$0.bookmarkOnly }
        let groups=menu.filter { $0.level==1 }.count
        let overview=numbered && menu.count>22 && (2...10).contains(groups) && menu.first?.level==1
        var back=0
        for (position,entry) in menu.enumerated() {
            if overview && entry.level==1 {
                let children=position+1<menu.count && menu[position+1].level>1
                let jump=children ? index.count : nil
                let runs = indexLabel(entry.title,subtitle: false,wood: style == .vermilion)
                let item=Column(runs: runs + [Run(text: number(entry.page+1),y: 611,size: 16,accent: true)],
                                target: entry.page,indexTarget: jump)
                index[0].columns.append(item)
                if children {
                    index.append(Leaf(section: entry.title))
                } else {
                    while back<entry.page { content[back].back=content[max(0,back-1)].back; back+=1 }
                    content[entry.page].back=0
                    back=entry.page+1
                    continue
                }
            }
            let rows=heading(entry.title,level: entry.level,index: true,limit: numbered ? (entry.sub.isEmpty ? 580 : 420) : bottom,wood: style == .vermilion)
            for (j,var row) in rows.enumerated() {
                if index[index.count-1].columns.count == 11 {
                    index.append(Leaf(section: overview ? index[index.count-1].section : "目錄"))
                }
                if j==0 {
                    while back<entry.page { content[back].back=content[max(0,back-1)].back; back+=1 }
                    content[entry.page].back=index.count-1
                    back=entry.page+1
                }
                if numbered && j==rows.count-1 {
                    if !entry.sub.isEmpty {
                        row.runs += indexLabel(entry.sub,subtitle: true,wood: style == .vermilion)
                    }
                    row.runs.append(Run(text: number(entry.page+1),y: 611,size: 16,accent: true))
                }
                row.target = entry.page
                index[index.count-1].columns.append(row)
            }
        }
        while back<content.count { content[back].back=content[max(0,back-1)].back; back+=1 }
    }
}
