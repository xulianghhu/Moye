import Foundation

struct Run {
    let text: String
    let y: CGFloat
    let size: CGFloat
    var offset: CGFloat = 0
    var link: Int?
    var definition = false
    var accent = false
    var pitch: CGFloat { size * 1.035 }
    var end: CGFloat { y + (link == nil ? units(text)*pitch : markerHeight(size)) }
}

struct Column {
    var runs: [Run] = []
    var target: Int?
    var indexTarget: Int?
    var layer = Layer.plain
    var stamp = false
}

struct Leaf {
    var section: String
    var columns = [Column]()
    var back = 0
}

struct Entry {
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

private func heading(_ text: String, level: Int, index: Bool, limit: CGFloat = bottom) -> [Column] {
    let y: CGFloat = level == 1 ? top : (index ? 157 : 96)
    let size: CGFloat = level == 1 ? 30 : (index ? 26 : 28)
    let parts = tokens(text)
    let total = parts.reduce(CGFloat(0)) { $0 + units($1.0)*($1.1 ? 0.55 : 1) }
    let scale = min(size, (limit-y)/(max(1,total)*1.035))
    var rows = [Column()]
    var cursor = y
    for (part, note) in parts {
        let font = max(18,scale) * (note ? 0.55 : 1)
        let length = units(part)*font*1.035
        if note && length <= limit-y && cursor+length > limit+0.01 {
            rows.append(Column())
            cursor = y
        }
        var line = ""
        var start = cursor
        for c in part {
            if cursor+font*1.035*width(c) > limit+0.01 {
                if !line.isEmpty { rows[rows.count-1].runs.append(Run(text: line, y: start, size: font)) }
                rows.append(Column())
                cursor = y
                start = y
                line = ""
            }
            line.append(c)
            cursor += font*1.035*width(c)
        }
        if !line.isEmpty { rows[rows.count-1].runs.append(Run(text: line, y: start, size: font)) }
    }
    return rows
}

private func prose(_ text: String, continued: Bool = false) -> [Column] {
    if !continued, let pairs = couplets(text) { return pairs.flatMap { prose($0) } }
    let size: CGFloat = 29.5, pitch = size*1.035
    let small: CGFloat = 14, step = small*1.035
    let verse = text.count <= 24 && !text.contains("【") && !text.contains("（")
    var cursor = top + (continued || verse ? 0 : pitch)
    var rows = [Column](), row = Column()
    func flush() {
        if !row.runs.isEmpty { rows.append(row) }
        row = Column()
        cursor = top
    }
    for (part, note) in tokens(text) {
        let chars = Array(part)
        var i = 0
        while i < chars.count {
            if note {
                var capacity = Int((bottom-cursor)/step)
                let full = Int((bottom-top)/step)
                if capacity < 2 || (chars.count-i > capacity*2 && chars.count-i <= full*2) {
                    flush()
                    capacity = full
                }
                var end = min(chars.count, i+capacity*2)
                if chars.count-end == 1 { end -= 2 }
                let mid = i+(end-i+1)/2
                let a = Run(text: String(chars[i..<mid]), y: cursor, size: small, offset: 8.1)
                let b = Run(text: String(chars[mid..<end]), y: cursor, size: small, offset: -8.1)
                row.runs += [a,b]
                cursor = max(a.end,b.end)+1
                i = end
            } else {
                var j = i, used: CGFloat = 0
                while j < chars.count && cursor+used+width(chars[j])*pitch <= bottom {
                    used += width(chars[j])*pitch
                    j += 1
                }
                if j == i { flush(); continue }
                if j < chars.count {
                    while j > i+1 && (noStart.contains(chars[j]) || noEnd.contains(chars[j-1])) { j -= 1 }
                    if j == i+1 && !row.runs.isEmpty && (noEnd.contains(chars[i]) || noStart.contains(chars[j])) {
                        flush()
                        continue
                    }
                }
                let run = Run(text: String(chars[i..<j]), y: cursor, size: size)
                row.runs.append(run)
                cursor = run.end
                i = j
            }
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
    var first: Character { text.first! }
    func height(_ size: CGFloat) -> CGFloat {
        link == nil ? width(first)*size*1.035 : markerHeight(size)
    }
}

private func atoms(_ s: String, links: [String:Int]) -> [Atom] {
    var result = [Atom]()
    var start = s.startIndex
    func add(_ text: Substring) {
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
                  normal: CGFloat = top, stamp: Bool = false) -> [Column] {
    let n = a.count
    guard n>0 else { return [] }
    let strong = Set("。！？；"), weak = Set("，、：")
    var cut = [Int](repeating: 0,count: n)
    var score = [CGFloat](repeating: 0,count: n+1)
    // Optimise the whole stanza, rather than stranding a short phrase at its end.
    for i in (0..<n).reversed() {
        let space = bottom-(i==0 ? first : normal)
        var height: CGFloat = 0, best = CGFloat.infinity
        for j in i..<n {
            height += a[j].height(size)
            if height>space+0.01 { break }
            let end = j+1
            let c = a[j].first
            if end<n && (a[end].link != nil || noStart.contains(a[end].first) || noEnd.contains(c)) { continue }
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
            if a[begin].link == nil {
                while i<end && a[i].link == nil { i+=1 }
            }
            let text = a[begin..<i].map(\.text).joined()
            let run = Run(text: text,y: y,size: size,link: a[begin].link,
                          definition: layer == .notes && begin==0)
            row.runs.append(run)
            y=run.end
        }
        rows.append(row)
    }
    return rows
}

private func typeset(_ article: Article, smart: Bool, check: () throws -> Void,
                     previousLayer: Layer = .plain, carry: Column? = nil) throws -> [Column] {
    var cols = carry.map { [$0] } ?? []
    let enhanced = smart && (article.annotated || article.genre != nil || article.body.contains { $0.layer != .plain })
    if !article.title.isEmpty {
        let tagged = article.title.hasSuffix("【有序】")
        if enhanced && (article.genre != nil || article.cleanTitle != article.title) {
            let title = atoms(tagged ? String(article.title.dropLast(4)) : article.title,links: article.links)
            let start: CGFloat = article.volume.isEmpty ? 92 : max(128,top+units(article.volume)*24+16)
            var size: CGFloat = 31
            while size>18 && title.reduce(CGFloat(0),{ $0+$1.height(size) }) > bottom-start-(tagged ? 66 : 0) { size-=0.5 }
            cols = flow(title,layer: .plain,size: size,first: start)
            if tagged {
                let label = Run(text: "【有序】",y: cols.last?.runs.last?.end ?? start,size: 16.5)
                if !cols.isEmpty && label.end<=bottom { cols[cols.count-1].runs.append(label) }
                else { cols.append(Column(runs: [Run(text: label.text,y: start,size: label.size)])) }
            }
            if !article.volume.isEmpty {
                cols[0].runs.insert(Run(text: article.volume,y: top,size: 23,accent: true),at: 0)
            }
        } else {
            cols = heading(article.title,level: article.level,index: false)
            if !article.volume.isEmpty {
                cols.insert(Column(runs: [Run(text: article.volume,y: top,size: 26,accent: true)]),at: 0)
            }
        }
    }
    var previous = previousLayer
    for (j,p) in article.body.enumerated() {
        if j%50==0 { try check() }
        let kind=p.layer
        let stamp=kind.stamp && kind != previous
        previous=kind
        if kind == .plain && (!article.annotated || !markers(p.text).contains(where: { article.links[$0.0] != nil })) {
            cols += prose(p.text)
            continue
        }
        let a=atoms(p.text,links: article.links)
        if kind == .subtitle, let y=cols.last?.runs.last?.end, y+24+a.reduce(CGFloat(0),{ $0+$1.height(20) })<=bottom {
            let sub = flow(a,layer: kind,size: 20,first: y+24)
            if let row=sub.first { cols[cols.count-1].runs += row.runs }
            continue
        }
        if kind == .verse {
            var start=0
            for k in a.indices where "。！？".contains(a[k].first) || k==a.count-1 {
                let end=k+1
                cols += flow(Array(a[start..<end]),layer: kind,size: 28,first: top)
                start=end
            }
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
        var rows=flow(a,layer: kind,size: size,first: first,normal: y,stamp: stamp)
        if join && !rows.isEmpty { cols[cols.count-1].runs += rows.removeFirst().runs }
        cols += rows
    }
    if let end=cols.lastIndex(where: { $0.layer == .lyric }), end>=11,
       let begin=cols.firstIndex(where: { $0.layer == .lyric }), begin<6 {
        for size in [27.0,26.0,25.0,24.0] {
            let rows=article.body.filter { $0.layer == .lyric }.flatMap {
                flow(atoms($0.text,links: article.links),layer: .lyric,size: size,first: top+11+size,normal: top+11)
            }
            if begin+rows.count<=11 && cols[begin...end].allSatisfy({ $0.layer == .lyric }) {
                cols.replaceSubrange(begin...end,with: rows)
                break
            }
        }
    }
    return cols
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
    private var menuCursor = 0
    private var pending = ArraySlice<Column>()
    private var approximateFrom: Int?
    var provisional: Bool { approximateFrom != nil }
    private let smart: Bool
    var bodyDone: Bool { part == remaining.count }
    var indexDone: Bool { menuCursor == menu.count && pending.isEmpty }
    var readyBody: Int { content.count - (bodyDone ? 0 : 1) }
    var itemCount: Int { menu.isEmpty ? entries.filter { !$0.bookmarkOnly }.count : menu.count }
    var count: Int { index.count+content.count }
    var sample: Int {
        index.count + (poemPage ?? content.prefix(12).firstIndex { $0.columns.count >= 4 } ?? 0)
    }

    init(_ book: Book, smart: Bool = true, preview: Bool = false, check: () throws -> Void) throws {
        title = book.title
        self.smart = smart
        let (parts,links) = try articles(book,smart: smart,check: check)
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
                    let scale = min(28,420/(max(1,units(e.title))*1.035))
                    index[0].columns.append(Column(runs: [Run(text: e.title,y: 114,size: scale)],target: e.page))
                }
            }
            try extendIndex(through: 1,check: check)
            try extendBody(through: 7,check: check)
            return
        }
        for p in parts {
            try check()
            let rows = try typeset(p,smart: smart,check: check)
            try append(p,rows: rows,first: true)
        }
        makeIndex()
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
            result.append(Entry(title: label,level: p.level,page: page,sub: removingNotes(sub,links: p.links)))
        }
        return result
    }

    private func append(_ p: Article, rows: [Column], first: Bool) throws {
        if first {
            let major = p.level == 1 || !p.volume.isEmpty
            let enhanced = p.genre != nil || p.annotated
            let label = p.cleanTitle.isEmpty ? p.title : p.cleanTitle
            if major || enhanced { section = label }
            let used = content.last?.columns.count ?? 0
            let keep = rows.lastIndex(where: { $0.layer.poem }).map { $0+1 } ?? 0
            let titleRows = rows.prefix { $0.layer == .plain }.prefix(1).count
            if content.isEmpty || used >= 11 || (major && sections) || (enhanced && p.level>0 && rows.count>11)
                || (keep>0 && keep<=11 && 11-used<keep) || (p.level>0 && 11-used<=titleRows) {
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
            if dualPage == nil && row.runs.contains(where: { $0.offset != 0 }) { dualPage=content.count-1 }
            if row.layer == .notes && notesPage==nil && poemPage != nil { notesPage=content.count-1 }
            if row.stamp && p.level>0 && bookmarked.insert(row.layer).inserted {
                entries.append(Entry(title: row.layer.rawValue,level: p.level+1,page: content.count-1,bookmarkOnly: true))
            }
            content[content.count-1].columns.append(row)
        }
        if content.count > 40000 || entries.count > 80000 { throw Problem("页数或目录条目过多，请分卷处理。") }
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
                    if !piece.body.isEmpty { break }
                    var s = String(p.text[start..<end])
                    if end != p.text.endIndex, p.layer == .verse, let stop = s.lastIndex(where: { "。！？".contains($0) }) {
                        s = String(s[...stop])
                    } else if end != p.text.endIndex && p.layer == .plain && !original.annotated {
                        // Leave lookahead for punctuation and paired marginalia at the boundary.
                        let rows = prose(s,continued: continued)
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
                rows = prose(p.text,continued: true)
            } else {
                rows = try typeset(piece,smart: smart,check: check,previousLayer: previous,carry: carry)
            }
            try append(original,rows: rows,first: first)
            if passage == original.body.count { part += 1; passage = 0 }
        }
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
                var rows = heading(e.title,level: e.level,index: true,limit: numbered ? (e.sub.isEmpty ? 580 : 420) : bottom)
                if numbered {
                    if !e.sub.isEmpty {
                        rows[rows.count-1].runs.append(Run(text: e.sub,y: 438,size: min(17,144/(max(1,units(e.sub))*1.035))))
                    }
                    rows[rows.count-1].target = e.page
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
                guard let target = leaf.columns[j].target else { continue }
                let page = target > (approximateFrom ?? Int.max) ? "待排" : starts[target].map { number($0+1) } ?? "待排"
                leaf.columns[j].runs.append(Run(text: page,y: 611,size: 16,accent: true))
            }
        }
        return leaf
    }

    private func makeIndex() {
        if entries.isEmpty { entries.append(Entry(title: title, level: 1, page: 0)) }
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
                let scale=min(28,420/(max(1,units(entry.title))*1.035))
                let item=Column(runs: [Run(text: entry.title,y: 114,size: scale),
                                       Run(text: number(entry.page+1),y: 611,size: 16,accent: true)],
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
            let rows=heading(entry.title,level: entry.level,index: true,limit: numbered ? (entry.sub.isEmpty ? 580 : 420) : bottom)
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
                        row.runs.append(Run(text: entry.sub,y: 438,size: min(17,144/(max(1,units(entry.sub))*1.035))))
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
