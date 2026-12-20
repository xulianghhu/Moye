import PDFKit

// PDFKit sorts the rotated glyphs by their bounding boxes, sometimes moving
// punctuation ahead of an entire column. InkLeaf 1.0 wrote them in reading order.
private final class LegacyReader {
    struct Lane {
        var index: Int
        var y: CGFloat
        var bottom: CGFloat
        var text = ""
    }
    var lanes = [Lane]()
    var error: String?
    var x: CGFloat = 0, y: CGFloat = 0, size: CGFloat = 0
    var maps = [CGPDFStreamRef:[UInt8:String]]()
    var active = [UInt8:String]()
    private let operators = CGPDFOperatorTableCreate()!
    private let mapping = try! NSRegularExpression(pattern: #"<([\dA-Fa-f]{2})>\s*<([\dA-Fa-f]{2})>\s*<([\dA-Fa-f]{4}(?:[\dA-Fa-f]{4})?)>"#)

    init() {
        CGPDFOperatorTableSetCallback(operators,"cm") { scanner,info in
            let r = LegacyReader.reader(info)
            var matrix = [CGFloat](repeating: 0,count: 6)
            for i in (0..<6).reversed() {
                guard CGPDFScannerPopNumber(scanner,&matrix[i]) else { r.error = "文字位置无效"; return }
            }
            r.x = matrix[4]; r.y = 778-matrix[5]; r.size = matrix[2]
        }
        CGPDFOperatorTableSetCallback(operators,"Tf") { scanner,info in
            let r = LegacyReader.reader(info)
            var name: UnsafePointer<CChar>?
            var point: CGFloat = 0
            guard CGPDFScannerPopNumber(scanner,&point), CGPDFScannerPopName(scanner,&name), let name,
                  let obj = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner),"Font",name),
                  let map = r.cmap(obj) else { r.error = "缺少可识别的楷体字符表"; return }
            r.active = map
        }
        CGPDFOperatorTableSetCallback(operators,"Tj") { scanner,info in
            let r = LegacyReader.reader(info)
            var s: CGPDFStringRef?
            guard CGPDFScannerPopString(scanner,&s),let s else { r.error = "文字指令无效"; return }
            r.read(s)
        }
        CGPDFOperatorTableSetCallback(operators,"TJ") { scanner,info in
            let r = LegacyReader.reader(info)
            var array: CGPDFArrayRef?
            guard CGPDFScannerPopArray(scanner,&array),let array else { r.error = "文字数组无效"; return }
            for i in 0..<CGPDFArrayGetCount(array) {
                var s: CGPDFStringRef?
                var space: CGFloat = 0
                if CGPDFArrayGetString(array,i,&s),let s { r.read(s) }
                else if CGPDFArrayGetNumber(array,i,&space) {
                    if space < -650 { r.append(" ") }
                } else { r.error = "文字数组包含未知指令" }
            }
        }
    }
    deinit { CGPDFOperatorTableRelease(operators) }
    static func reader(_ p: UnsafeMutableRawPointer?) -> LegacyReader {
        Unmanaged<LegacyReader>.fromOpaque(p!).takeUnretainedValue()
    }
    private func cmap(_ obj: CGPDFObjectRef) -> [UInt8:String]? {
        var font: CGPDFDictionaryRef?, stream: CGPDFStreamRef?
        guard CGPDFObjectGetValue(obj,.dictionary,&font), let font,
              CGPDFDictionaryGetStream(font,"ToUnicode",&stream),let stream else { return nil }
        if let map = maps[stream] { return map }
        var format = CGPDFDataFormat.raw
        guard let data = CGPDFStreamCopyData(stream,&format) as Data?, data.count < 1_000_000,
              let text = String(data: data,encoding: .ascii) else { return nil }
        var result = [UInt8:String]()
        let string = text as NSString
        for m in mapping.matches(in: text,range: NSRange(location: 0,length: string.length)) {
            let hex = string.substring(with: m.range(at: 3))
            guard let a = UInt8(string.substring(with: m.range(at: 1)),radix: 16),
                  let b = UInt8(string.substring(with: m.range(at: 2)),radix: 16), a <= b,
                  let base = UInt32(hex,radix: 16) else { return nil }
            for i in a...b {
                let (cp,overflow) = base.addingReportingOverflow(UInt32(i-a))
                guard !overflow else { return nil }
                var units = [UInt16(truncatingIfNeeded: cp)]
                if hex.count == 8 { units.insert(UInt16(cp >> 16),at: 0) }
                let char = String(decoding: units,as: UTF16.self)
                guard !char.contains("\u{fffd}") else { return nil }
                result[i] = char
            }
        }
        maps[stream] = result
        return result
    }
    private func read(_ s: CGPDFStringRef) {
        guard let ptr = CGPDFStringGetBytePtr(s) else { error = "空文字指令"; return }
        for code in UnsafeBufferPointer(start: ptr,count: CGPDFStringGetLength(s)) {
            guard let char = active[code] else { error = "字形缺少 Unicode 映射"; return }
            append(char)
        }
    }
    private func append(_ s: String) {
        if abs(x-49.75)<1 { return }
        guard x>=80,x<=515,size>0,size<=40,y>0,y<778 else { error = "不符合原版栏位"; return }
        let i = Int(((503-x)/41).rounded())
        if lanes.last?.index != i { lanes.append(Lane(index: i,y: y,bottom: y)) }
        let j = lanes.count-1
        lanes[j].text += s
        y += units(s)*1.035*size
        lanes[j].bottom = max(lanes[j].bottom,y)
    }
    func scan(_ page: CGPDFPage, number: Int) throws -> [Lane] {
        lanes.removeAll(keepingCapacity: true)
        let content = CGPDFContentStreamCreateWithPage(page)
        defer { CGPDFContentStreamRelease(content) }
        let scanner = CGPDFScannerCreate(content,operators,Unmanaged.passUnretained(self).toOpaque())
        defer { CGPDFScannerRelease(scanner) }
        guard CGPDFScannerScan(scanner),error == nil,!lanes.isEmpty else {
            throw Problem("旧版墨叶 PDF 第 \(number) 页\(error ?? "文字层无法还原")，请改用原始电子书。")
        }
        return lanes
    }
}

extension Book {
    mutating func legacy(_ pdf: PDFDocument, headings: [Int:[(String,Int)]], check: () throws -> Void) throws {
        let reader = LegacyReader()
        guard let firstBookmark = headings.keys.filter({ $0>0 }).min(), firstBookmark < pdf.pageCount else {
            throw Problem("旧版墨叶 PDF 缺少正文书签，请改用原始文档。")
        }
        // Cover matter can precede the first bookmark. Only index pages have
        // full-height clickable columns to the right of the fish-tail rail.
        var first = 0
        while first<firstBookmark, let page=pdf.page(at: first),
              page.annotations.contains(where: { $0.type=="Link" && $0.bounds.minX>72 && $0.bounds.height>650 }) {
            first+=1
        }
        guard first>0 else { throw Problem("无法确认旧版墨叶目录范围，请改用原始文档。") }
        var lastEnd: CGFloat = 0
        var unmatched = 0
        for pn in first..<pdf.pageCount {
            try check()
            try autoreleasepool {
                guard let page = pdf.page(at: pn)?.pageRef else { throw Problem("第 \(pn+1) 页损坏。") }
                let lanes = try reader.scan(page,number: pn+1)
                var remaining = ArraySlice(headings[pn] ?? [])
                var j = 0
                while j < lanes.count {
                    let lane = lanes[j]
                    if let (name,level) = remaining.first {
                        var candidate = lane.text.trim, end = j+1
                        while end<lanes.count && candidate.count<name.count && name.hasPrefix(candidate) {
                            candidate += lanes[end].text.trim
                            end += 1
                        }
                        if candidate == name {
                            lines.append(Paragraph(text: name,level: level))
                            remaining = remaining.dropFirst()
                            lastEnd = 0
                            j = end
                            continue
                        }
                    }
                    let text = lane.text
                    let new = lane.y >= 90 || lastEnd < 645 && !"（(，。！？；”]".contains(text.first ?? " ")
                    if lines.isEmpty || lines.last?.level != 0 || new { lines.append(Paragraph(text: text)) }
                    else { lines[lines.count-1].text += text }
                    lastEnd = lane.bottom
                    j += 1
                }
                unmatched += remaining.count
            }
        }
        if unmatched>0 { warnings.append("有 \(unmatched) 个书签未与正文标题对齐，已保留原文。") }
    }
}
