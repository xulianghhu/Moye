import Foundation

struct BodyColumn: Comparable {
    let page: Int
    let slot: Int
    var label: String { "第\(page+1)页第\(slot+1)列" }
    static func < (lhs: Self, rhs: Self) -> Bool { (lhs.page,lhs.slot) < (rhs.page,rhs.slot) }
}

struct ColumnSelection: Equatable {
    var first: BodyColumn?
    var last: BodyColumn?

    mutating func pick(_ hit: BodyColumn) {
        if first == nil || last != nil { first = hit; last = nil }
        else { last = hit }
    }

    var range: ClosedRange<BodyColumn>? {
        guard let first, let last else { return nil }
        return min(first,last)...max(first,last)
    }

    var label: String {
        guard let first else { return "点选起始列，可翻页选择结束列" }
        guard let range else { return "\(first.label) 起 · 请点结束列" }
        if range.lowerBound == range.upperBound { return first.label }
        return "\(range.lowerBound.label) 至 \(range.upperBound.label)"
    }
}

extension Layout {
    func bodyColumns(_ page: Int) -> [(column: BodyColumn, rect: CGRect)] {
        guard (0..<readyBody).contains(page) else { return [] }
        let right = columnRight(halfRail: halfRail,verso: !position(page).isMultiple(of: 2))
        return content[page].columns.enumerated().compactMap { i, col in
            guard col.runs.contains(where: { !$0.invisible && !$0.text.trim.isEmpty }) else { return nil }
            return (BodyColumn(page: page,slot: i), CGRect(x: right-CGFloat(i)*41-20.5,y: 56,width: 41,height: 666))
        }
    }
}

struct BodyPages {
    let numbers: IndexSet
    let columns: ClosedRange<BodyColumn>?
    var label: String {
        numbers.rangeView.map { $0.count == 1 ? "\($0.lowerBound)" : "\($0.lowerBound)-\($0.upperBound-1)" }.joined(separator: ", ")
    }

    init(_ input: String) throws {
        columns = nil
        let invalid = Problem("请输入正文页码，例如 1,3,5-8。页码从 1 开始，范围须从小到大。")
        var pages = IndexSet()
        for field in input.replacingOccurrences(of: "，",with: ",").components(separatedBy: ",") {
            let pair = field.components(separatedBy: "-").map(\.trim)
            guard pair.count <= 2, pair.allSatisfy({ !$0.isEmpty && $0.allSatisfy { $0.isASCII && $0.isNumber } }),
                  let a = Int(pair[0]), let b = Int(pair.last!), a > 0, b >= a, b <= 1_000_000 else { throw invalid }
            pages.insert(integersIn: a...b)
        }
        numbers = pages
    }

    init(columns: ClosedRange<BodyColumn>) {
        self.columns = columns
        numbers = IndexSet(integersIn: (columns.lowerBound.page+1)...(columns.upperBound.page+1))
    }
}

extension Book {
    // Match the actual runs in reading order, including invisible punctuation.
    // Leaf.origin is a navigation estimate, not a safe editing boundary.
    func removing(_ pages: BodyPages, from plan: Layout, settings: PreviewSettings,
                  check: () throws -> Void) throws -> Book {
        let last = pages.numbers.last!
        if let columns = pages.columns {
            for endpoint in [columns.lowerBound,columns.upperBound] {
                guard plan.bodyColumns(endpoint.page).contains(where: { $0.column == endpoint }) else {
                    throw Problem("选区已失效，未删除。请重新选择正文列。")
                }
            }
        }
        try plan.extendBody(through: last-1,check: check)
        guard last <= plan.readyBody else { throw Problem("页码超出范围，正文共 \(plan.readyBody) 页。未删除任何内容。") }
        let visible = try prepared(traditional: settings.traditional,omitCopyright: settings.omit,check: check)
        let mismatch = Problem("该页排版与原文不能精确对应，未删除。请切回原有样式或关闭简转繁后重试。")
        var ranges = IndexSet(), row = 0, offset = 0, checkedRow = -1
        var start: Int?
        var characters = visible.lines[0].text.makeIterator()
        var current = characters.next()
        for page in 1...last {
            try check()
            for (slot,column) in plan.content[page-1].columns.enumerated() {
                let position = BodyColumn(page: page-1,slot: slot)
                if let columns = pages.columns, position > columns.upperBound { break }
                let remove = pages.columns?.contains(position) ?? pages.numbers.contains(page)
                if !remove { start = nil }
                for run in column.runs {
                    for c in run.text where !c.isWhitespace {
                        while current == nil || current!.isWhitespace {
                            if current == nil {
                                row += 1
                                guard row < visible.lines.count else { throw mismatch }
                                characters = visible.lines[row].text.makeIterator()
                                offset = 0
                            } else { offset += 1 }
                            current = characters.next()
                        }
                        guard current == c else { throw mismatch }
                        if remove {
                            let origin = visible.lines[row].origin
                            if checkedRow != row {
                                let source = lines[self.row(at: origin)]
                                guard source.text.count == visible.lines[row].text.count else { throw mismatch }
                                checkedRow = row
                                start = nil
                            }
                            ranges.insert(integersIn: (start ?? (origin+offset))...origin+offset)
                            start = origin+offset+1
                        }
                        current = characters.next()
                        offset += 1
                    }
                }
            }
        }
        guard !ranges.isEmpty else { throw mismatch }
        var result = self
        result.lines = []
        result.excluded = []
        var position = 0
        for (i,var line) in lines.enumerated() {
            if i % 256 == 0 { try check() }
            let span = line.origin..<(line.origin+line.text.count)
            if ranges.intersects(integersIn: span) {
                let text = String(line.text.enumerated().compactMap { ranges.contains(line.origin+$0.offset) ? nil : $0.element }).trim
                if text.isEmpty { continue }
                line.text = text
            }
            if excluded.contains(i) { result.excluded.insert(result.lines.count) }
            line.origin = position
            position += line.text.count
            result.lines.append(line)
        }
        guard !result.lines.isEmpty, !settings.omit || result.excluded.count < result.lines.count else {
            throw Problem("不能删除全部正文，至少保留一页内容。")
        }
        if result.excluded.isEmpty { result.skipped = 0 }
        return result
    }
}
