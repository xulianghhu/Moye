import PDFKit
import ImageIO

// OCF requires the first ZIP entry (mimetype) to have no extra fields.
// PNGs are already compressed. Store entries directly, retaining only the central directory.
private struct EPUBArchive {
    let file: FileHandle
    private var directory = Data()
    private var count: UInt16 = 0
    private var offset: UInt32 = 0
    private let tooLarge = Problem("固定版 EPUB 超过普通 ZIP 容量，请分册导出。")

    init(_ file: FileHandle) { self.file = file }

    mutating func add(_ name: String, _ data: Data) throws {
        guard count < UInt16.max-1, let size = UInt32(exactly: data.count),
              let end = UInt32(exactly: Int(offset)+30+name.utf8.count+data.count) else { throw tooLarge }
        let crc = data.withUnsafeBytes { bytes in
            UInt32(crc32(0,bytes.bindMemory(to: UInt8.self).baseAddress,size))
        }
        var common = Data()
        common.appendLE(UInt16(20))
        common.appendLE(UInt32(0)) // No flags, stored.
        common.appendLE(UInt32(0x00210000)) // DOS date 1980-01-01.
        common.appendLE(crc)
        common.appendLE(size)
        common.appendLE(size)
        common.appendLE(UInt16(name.utf8.count))
        common.appendLE(UInt16(0))
        var header = Data([0x50,0x4b,3,4])
        header.append(common)
        header.append(contentsOf: name.utf8)
        try file.write(contentsOf: header)
        try file.write(contentsOf: data)
        directory.append(contentsOf: [0x50,0x4b,1,2,20,0])
        directory.append(common)
        directory.append(Data(count: 10))
        directory.appendLE(offset)
        directory.append(contentsOf: name.utf8)
        count += 1
        offset = end
    }

    mutating func text(_ name: String, _ value: String) throws {
        try add(name,Data(value.utf8))
    }

    func finish() throws {
        guard Int(offset)+directory.count+22 < Int(UInt32.max) else { throw tooLarge }
        var end = Data([0x50,0x4b,5,6,0,0,0,0])
        end.appendLE(count)
        end.appendLE(count)
        end.appendLE(UInt32(directory.count))
        end.appendLE(offset)
        end.appendLE(UInt16(0))
        try file.write(contentsOf: directory)
        try file.write(contentsOf: end)
        try file.synchronize()
    }
}

private extension Data {
    mutating func appendLE<T: FixedWidthInteger>(_ number: T) {
        Swift.withUnsafeBytes(of: number.littleEndian) { append(contentsOf: $0) }
    }
}

private func xmlText(_ text: String) -> String {
    let clean = text.unicodeScalars.filter {
        $0.value >= 32 && $0.value != 0xfffe && $0.value != 0xffff || [9,10,13].contains($0.value)
    }
    return String(clean).replacingOccurrences(of: "&",with: "&amp;")
        .replacingOccurrences(of: "<",with: "&lt;").replacingOccurrences(of: ">",with: "&gt;")
}

private let pageScale = CGAffineTransform(scaleX: 2,y: 2)

private func pagePNG(_ page: CGPDFPage, _ number: Int) throws -> Data {
    let data = NSMutableData()
    guard let space = CGColorSpace(name: CGColorSpace.sRGB),
          let context = CGContext(data: nil,width: 1100,height: 1556,bitsPerComponent: 8,bytesPerRow: 0,
                                  space: space,bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue),
          let encoder = CGImageDestinationCreateWithData(data, "public.png" as CFString,1,nil)
    else { throw Problem("无法创建 EPUB 第 \(number) 页图像。") }
    let rect = CGRect(x: 0,y: 0,width: 1100,height: 1556)
    context.setFillColor(gray: 1,alpha: 1)
    context.fill(rect)
    context.concatenate(pageScale)
    context.drawPDFPage(page)
    guard let image = context.makeImage() else { throw Problem("EPUB 第 \(number) 页绘制失败。") }
    CGImageDestinationAddImage(encoder,image,nil)
    guard CGImageDestinationFinalize(encoder) else { throw Problem("EPUB 第 \(number) 页编码失败。") }
    return data as Data
}

extension Converter {
    func fixedEPUB(_ pdf: URL, to output: URL, pages: Int) throws {
        guard let doc = PDFDocument(url: pdf), doc.pageCount == pages,
              let root = doc.outlineRoot, root.numberOfChildren > 0,
              let title = doc.documentAttributes?[PDFDocumentAttribute.titleAttribute] as? String else {
            throw Problem("成书缺少有效的页面、书名或导航，无法生成固定版 EPUB。")
        }
        let file = try FileHandle(forWritingTo: output)
        defer { try? file.close() }
        var archive = EPUBArchive(file)
        try archive.text("mimetype","application/epub+zip")
        try archive.text("META-INF/container.xml","""
        <container xmlns="urn:oasis:names:tc:opendocument:xmlns:container" version="1.0">
        <rootfiles><rootfile full-path="book.opf" media-type="application/oebps-package+xml"/></rootfiles></container>
        """)
        func target(_ destination: PDFDestination?) throws -> Int {
            guard let page = destination?.page, case let index = doc.index(for: page), (0..<pages).contains(index)
            else { throw Problem("成书的内部跳转目标无效，无法生成固定版 EPUB。") }
            return index+1
        }
        var navigation = ""
        func appendOutline(_ parent: PDFOutline, depth: Int) throws {
            guard depth <= 32 else { throw Problem("EPUB 目录层级过深。") }
            navigation += "<ol>"
            for i in 0..<parent.numberOfChildren {
                try check()
                guard let item = parent.child(at: i), let label = item.label else { throw Problem("无法读取成书目录。") }
                let number = try target(item.destination ?? (item.action as? PDFActionGoTo)?.destination)
                navigation += "<li><a href=\"p\(number).xhtml\">\(xmlText(label))</a>"
                if item.numberOfChildren > 0 { try appendOutline(item,depth: depth+1) }
                navigation += "</li>"
            }
            navigation += "</ol>"
        }
        try appendOutline(root,depth: 0)
        try archive.text("nav.xhtml","""
        <html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" xml:lang="zh">
        <head><title>目錄</title></head><body><nav epub:type="toc"><h1>目錄</h1>\(navigation)</nav></body></html>
        """)
        var manifest = "", spine = ""
        for n in 1...pages {
            try check()
            if (n-1) % max(1,pages/200) == 0 { progress(0.5+0.49*Double(n-1)/Double(pages),"生成 EPUB \(n) / \(pages) 页") }
            try autoreleasepool {
                guard let page = doc.page(at: n-1), let ref = page.pageRef else { throw Problem("成书第 \(n) 页损坏。") }
                guard ref.getBoxRect(.mediaBox) == CGRect(x: 0,y: 0,width: 550,height: 778), ref.rotationAngle == 0
                else { throw Problem("第 \(n) 页不符合墨叶固定版尺寸。") }
                try archive.add("p\(n).png",try pagePNG(ref,n))
                var links = ""
                for link in page.annotations where link.type == "Link" {
                    guard let destination = link.destination ?? (link.action as? PDFActionGoTo)?.destination else { continue }
                    let index = try target(destination)
                    let box = link.bounds.applying(pageScale).integral.intersection(CGRect(x: 0,y: 0,width: 1100,height: 1556))
                    guard !box.isEmpty else { continue }
                    links += """
                    <a xlink:href="p\(index).xhtml"><title>前往第 \(index) 页</title><rect x="\(Int(box.minX))" y="\(1556-Int(box.maxY))" width="\(Int(box.width))" height="\(Int(box.height))" fill-opacity="0"/></a>
                    """
                }
                try archive.text("p\(n).xhtml","""
                <html xmlns="http://www.w3.org/1999/xhtml" xml:lang="zh"><head><title>第 \(n) 页</title>
                <meta name="viewport" content="width=1100, height=1556"/>
                <style>html,body{margin:0;padding:0;width:100%;height:100%}svg{display:block;width:100%;height:100%}</style>
                </head><body><svg xmlns="http://www.w3.org/2000/svg" xmlns:xlink="http://www.w3.org/1999/xlink" viewBox="0 0 1100 1556" width="100%" height="100%">
                <title>第 \(n) 页</title><image xlink:href="p\(n).png" width="1100" height="1556"/>\(links)</svg></body></html>
                """)
            }
            let property = cover && n == 1 ? " properties=\"cover-image\"" : ""
            manifest += "<item id=\"im\(n)\" href=\"p\(n).png\" media-type=\"image/png\"\(property)/>"
            manifest += "<item id=\"p\(n)\" href=\"p\(n).xhtml\" media-type=\"application/xhtml+xml\" properties=\"svg\"/>"
            spine += "<itemref idref=\"p\(n)\"/>"
        }
        let author = doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String
        let creator = author.map { "<dc:creator>\(xmlText($0))</dc:creator>" } ?? ""
        let modified = ISO8601DateFormatter().string(from: Date())
        try archive.text("book.opf","""
        <package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/">
        <dc:identifier id="uid">urn:uuid:\(UUID().uuidString)</dc:identifier><dc:language>zh</dc:language>
        <dc:title>\(xmlText(title))</dc:title>\(creator)<meta property="dcterms:modified">\(modified)</meta>
        <meta property="rendition:layout">pre-paginated</meta><meta property="rendition:spread">none</meta>
        </metadata><manifest><item id="nav" href="nav.xhtml" properties="nav" media-type="application/xhtml+xml"/>
        \(manifest)</manifest><spine page-progression-direction="rtl">\(spine)</spine></package>
        """)
        try archive.finish()
    }
}
