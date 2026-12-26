import Foundation
import CryptoKit
import ImageIO
import Vision

struct ScanFailure: LocalizedError {
  let errorDescription: String?
  init(_ message: String) { errorDescription = message }
}

// A scan owns one immutable source, never a path that might change after the
// permission check. The worker renders only the requested physical page.
final class BookScan {
  private enum Source {
    case pdf(CGPDFDocument)
    case photo(CGImage, CGImageSource)
  }

  private let source: Source
  private let maxSide = 2400
  private var layout: (index: Int, size: CGSize, lines: [[CGRect]])?
  private var original: Detail?
  private var candidates: (range: Range<Int>, text: [String])?
  let count: Int
  let fingerprint: String

  init(url: URL, bridge: URL) throws {
    let limit = 256 * 1024 * 1024
    let info = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
    guard url.isFileURL, info.isRegularFile == true, let size = info.fileSize,
          size > 0, size <= limit else {
      throw ScanFailure("请选择非空的本地文件，大小不超过 256 MiB。")
    }
    let file = try FileHandle(forReadingFrom: url)
    defer { file.closeFile() }
    guard let data = try file.read(upToCount: size + 1), data.count == size else {
      throw ScanFailure("文件读取不完整或已更改，请重新选择。")
    }
    fingerprint = Data(SHA256.hash(data: data)).base64EncodedString()
    if url.pathExtension.lowercased() == "pdf" {
      let pages = try Self.checkedPages(data, bridge: bridge)
      guard let provider = CGDataProvider(data: data as CFData),
            let pdf = CGPDFDocument(provider), !pdf.isEncrypted, pdf.allowsCopying,
            pdf.numberOfPages == pages else {
        throw ScanFailure("PDF 受保护、限制复制或页数不符，无法识别。")
      }
      source = .pdf(pdf)
      count = pages
    } else {
      guard let input = CGImageSourceCreateWithData(data as CFData, nil),
            let type = CGImageSourceGetType(input) as String?,
            ["public.jpeg", "public.png"].contains(type),
            CGImageSourceGetCount(input) == 1,
            let image = CGImageSourceCreateThumbnailAtIndex(input, 0, [
              kCGImageSourceCreateThumbnailFromImageAlways: true,
              kCGImageSourceCreateThumbnailWithTransform: true,
              kCGImageSourceThumbnailMaxPixelSize: maxSide,
              kCGImageSourceShouldCacheImmediately: true,
            ] as CFDictionary), CGImageSourceGetStatusAtIndex(input, 0) == .statusComplete else {
        throw ScanFailure("图片损坏或格式不支持，请选用单张 JPG 或 PNG 书影。")
      }
      source = .photo(image, input)
      count = 1
    }
  }

  private static func checkedPages(_ data: Data, bridge: URL) throws -> Int {
    let unavailable = ScanFailure("无法核验 PDF，请更新墨叶排版引擎。")
    guard let library = dlopen(bridge.path, RTLD_LOCAL | RTLD_NOW) else { throw unavailable }
    defer { dlclose(library) }
    guard let symbol = dlsym(library, "moye_scan_pdf_pages") else { throw unavailable }
    typealias Check = @convention(c) (UnsafeRawPointer?, Int) -> Int32
    let check = unsafeBitCast(symbol, to: Check.self)
    let pages = data.withUnsafeBytes { check($0.baseAddress, $0.count) }
    switch pages {
    case -1: throw ScanFailure("墨叶成书不能扫描重排，请使用「添加文档」打开。")
    case -2: throw ScanFailure("PDF 过大或页数过多，请分卷处理。")
    case ...0: throw ScanFailure("PDF 已加密、限制复制或结构损坏，无法识别。")
    default: return Int(pages)
    }
  }

  private func image(at index: Int) throws -> CGImage {
    guard (0..<count).contains(index) else { throw ScanFailure("页码超出范围。") }
    if layout?.index != index {
      layout = nil
      original = nil
      candidates = nil
    }
    switch source {
    case .photo(let image, _): return image
    case .pdf(let document):
      let failed = ScanFailure("无法绘制第 \(index + 1) 页，请检查原件。")
      guard let page = document.page(at: index + 1) else { throw failed }
      let box = page.getBoxRect(.cropBox).standardized
      let side = max(box.width, box.height)
      guard side.isFinite, side > 0, min(box.width, box.height) >= side / 10,
            page.rotationAngle % 90 == 0 else { throw failed }
      let rotated = page.rotationAngle % 180 != 0
      let width = Int(((rotated ? box.height : box.width) / side * CGFloat(maxSide)).rounded())
      let height = Int(((rotated ? box.width : box.height) / side * CGFloat(maxSide)).rounded())
      let rect = CGRect(x: 0, y: 0, width: width, height: height)
      guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                                bytesPerRow: 0, space: CGColorSpaceCreateDeviceRGB(),
                                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue) else { throw failed }
      ctx.setFillColor(gray: 1, alpha: 1)
      ctx.fill(rect)
      ctx.concatenate(page.getDrawingTransform(.cropBox, rect: rect, rotate: 0, preserveAspectRatio: true))
      ctx.drawPDFPage(page)
      guard let image = ctx.makeImage() else { throw failed }
      return image
    }
  }

  struct Detail {
    let image: CGImage
    let originalBounds: CGRect

    func map(_ box: CGRect) -> CGRect {
      let w = CGFloat(image.width) / originalBounds.width
      let h = CGFloat(image.height) / originalBounds.height
      return box.offsetBy(dx: -originalBounds.minX, dy: -originalBounds.minY)
        .applying(CGAffineTransform(scaleX: w, y: h)).integral
    }
  }

  private func detail(at index: Int, size: CGSize) throws -> Detail {
    let limit = 4608
    let canvas = CGRect(origin: .zero, size: size)
    let unavailable = ScanFailure("原件没有更多可用像素，或本页不是单图扫描页。请直接对照校改。")
    let failed = ScanFailure("无法读取原图细节，校稿未改动。")
    switch source {
    case .photo(_, let input):
      guard let properties = CGImageSourceCopyPropertiesAtIndex(input, 0, nil) as? [CFString: Any],
            let w = properties[kCGImagePropertyPixelWidth] as? Int,
            let h = properties[kCGImagePropertyPixelHeight] as? Int,
            w > 0, h > 0, w <= 48_000_000 / h, max(w, h) > maxSide else { throw unavailable }
      guard let image = CGImageSourceCreateThumbnailAtIndex(input, 0, [
        kCGImageSourceCreateThumbnailFromImageAlways: true,
        kCGImageSourceCreateThumbnailWithTransform: true,
        kCGImageSourceThumbnailMaxPixelSize: limit,
        kCGImageSourceShouldCacheImmediately: true,
      ] as CFDictionary), CGImageSourceGetStatusAtIndex(input, 0) == .statusComplete,
            image.width > Int(size.width), image.height > Int(size.height) else { throw failed }
      return Detail(image: image, originalBounds: canvas)
    case .pdf(let document):
      guard let page = document.page(at: index + 1),
            let density = ScanRaster.density(page) else { throw unavailable }
      // getDrawingTransform can center a small PDF without enlarging it.
      // Map through the actual preview, not the whole 2400 px canvas.
      let transform = page.getDrawingTransform(.cropBox, rect: canvas, rotate: 0, preserveAspectRatio: true)
      let crop = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
      let visible = crop.applying(transform).intersection(canvas)
      guard !visible.isEmpty, visible.width.isFinite, visible.height.isFinite else { throw unavailable }
      let scale = min(density / hypot(transform.a, transform.b),
                      CGFloat(limit) / max(visible.width, visible.height))
      guard scale.isFinite, scale > 1.01 else { throw unavailable }
      let w = Int((visible.width * scale).rounded()), h = Int((visible.height * scale).rounded())
      guard w > 0, h > 0, w <= limit, h <= limit,
            let ctx = CGContext(data: nil, width: w, height: h, bitsPerComponent: 8,
                                bytesPerRow: w, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0)
      else { throw failed }
      ctx.setFillColor(gray: 1, alpha: 1)
      ctx.fill(CGRect(x: 0, y: 0, width: w, height: h))
      ctx.scaleBy(x: CGFloat(w) / visible.width, y: CGFloat(h) / visible.height)
      ctx.translateBy(x: -visible.minX, y: -visible.minY)
      ctx.concatenate(transform)
      ctx.drawPDFPage(page)
      guard let image = ctx.makeImage() else { throw failed }
      let box = CGRect(x: visible.minX, y: canvas.height - visible.maxY,
                       width: visible.width, height: visible.height)
      return Detail(image: image, originalBounds: box)
    }
  }

  // Restrict extra decoding to pages with a single placed image. A thumbnail
  // resource or a high-resolution logo is not evidence of a high-resolution scan.
  private final class ScanRaster {
    private var placement: CGRect?
    private var pixelsPerPoint: CGFloat?
    private var unsupported = false

    static func density(_ page: CGPDFPage) -> CGFloat? {
      guard let table = CGPDFOperatorTableCreate() else { return nil }
      defer { CGPDFOperatorTableRelease(table) }
      CGPDFOperatorTableSetCallback(table, "cm") { scanner, info in
        guard let info else { return }
        let state = Unmanaged<ScanRaster>.fromOpaque(info).takeUnretainedValue()
        var m = [CGFloat](repeating: 0, count: 6)
        for i in m.indices.reversed() where !CGPDFScannerPopNumber(scanner, &m[i]) {
          state.unsupported = true
          return
        }
        guard state.placement == nil, m.allSatisfy(\.isFinite), m[1] == 0, m[2] == 0,
              m[0] != 0, m[3] != 0 else { state.unsupported = true; return }
        state.placement = CGRect(x: m[4], y: m[5], width: m[0], height: m[3]).standardized
      }
      CGPDFOperatorTableSetCallback(table, "Q") { _, info in
        guard let info else { return }
        let state = Unmanaged<ScanRaster>.fromOpaque(info).takeUnretainedValue()
        if state.placement != nil && state.pixelsPerPoint == nil { state.unsupported = true }
      }
      CGPDFOperatorTableSetCallback(table, "Do") { scanner, info in
        guard let info else { return }
        let state = Unmanaged<ScanRaster>.fromOpaque(info).takeUnretainedValue()
        var name: UnsafePointer<CChar>?, kind: UnsafePointer<CChar>?, stream: CGPDFStreamRef?
        var w = 0, h = 0
        guard state.pixelsPerPoint == nil, let box = state.placement,
              CGPDFScannerPopName(scanner, &name), let name,
              let obj = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(scanner), "XObject", name),
              CGPDFObjectGetValue(obj, .stream, &stream), let stream,
              let dict = CGPDFStreamGetDictionary(stream),
              CGPDFDictionaryGetName(dict, "Subtype", &kind), let kind, strcmp(kind, "Image") == 0,
              CGPDFDictionaryGetInteger(dict, "Width", &w), CGPDFDictionaryGetInteger(dict, "Height", &h),
              w > 0, h > 0, w <= 48_000_000 / h else { state.unsupported = true; return }
        state.pixelsPerPoint = min(CGFloat(w) / box.width, CGFloat(h) / box.height)
      }
      let state = ScanRaster()
      let content = CGPDFContentStreamCreateWithPage(page)
      defer { CGPDFContentStreamRelease(content) }
      let scanner = CGPDFScannerCreate(content, table, Unmanaged.passUnretained(state).toOpaque())
      defer { CGPDFScannerRelease(scanner) }
      let crop = page.getBoxRect(.cropBox).intersection(page.getBoxRect(.mediaBox))
      guard CGPDFScannerScan(scanner), !state.unsupported,
            state.placement?.insetBy(dx: -1, dy: -1).contains(crop) == true else { return nil }
      return state.pixelsPerPoint
    }
  }

  func preview(at index: Int) throws -> (data: Data, width: Int, height: Int) {
    let image = try image(at: index)
    let data = NSMutableData()
    let error = ScanFailure("无法生成原页预览。")
    guard let dest = CGImageDestinationCreateWithData(data, "public.jpeg" as CFString, 1, nil) else {
      throw error
    }
    CGImageDestinationAddImage(dest, image, [kCGImageDestinationLossyCompressionQuality: 0.94] as CFDictionary)
    guard CGImageDestinationFinalize(dest) else { throw error }
    return (data as Data, image.width, image.height)
  }

  func recognize(at index: Int) throws -> [[String: Any]] {
    let image = try image(at: index)
    let page = try VerticalPage(image)
    layout = (index, CGSize(width: image.width, height: image.height), page.lines)
    return try page.recognize()
  }

  // Rebuild only geometry on resume. Older drafts may have been segmented
  // differently: never attach a reading to a merely nearby column.
  func compare(at index: Int, column: Int, cells: Int, box: [Double]) throws -> (Data, String) {
    let mismatch = ScanFailure("原栏位置与当前分栏不符，请对照原图手校。")
    guard (0..<count).contains(index), column >= 0, (1...128).contains(cells),
          box.count == 4, box.allSatisfy(\.isFinite) else { throw mismatch }
    if layout?.index != index {
      let image = try image(at: index)
      layout = try (index, CGSize(width: image.width, height: image.height), VerticalPage(image).lines)
    }
    guard let layout, layout.lines.indices.contains(column),
          layout.lines[column].count == cells else { throw mismatch }
    let bounds = layout.lines[column].reduce(CGRect.null) { $0.union($1) }
    let size = layout.size
    let expected = [bounds.minX / size.width, bounds.minY / size.height,
                    bounds.width / size.width, bounds.height / size.height]
    guard zip(expected, box).allSatisfy({ abs(Double($0) - $1) < 0.000001 }) else { throw mismatch }
    if original == nil { original = try detail(at: index, size: size) }
    guard let original else { throw mismatch }
    let rect = original.map(bounds).intersection(
      CGRect(x: 0, y: 0, width: original.image.width, height: original.image.height))
    guard !rect.isEmpty, rect.width * rect.height <= 4_000_000,
          let crop = original.image.cropping(to: rect) else { throw mismatch }
    // Bound work to one neighbouring batch; changing the strip neighbours
    // for every click makes the same characters read differently in Vision.
    if candidates?.range.contains(column) != true {
      let start = column / 24 * 24
      let range = start..<min(start + 24, layout.lines.count)
      let positions = Array(layout.lines[range])
      guard positions.reduce(0, { $0 + $1.count }) <= 768 else {
        throw ScanFailure("本组字格过多，请改用版面分区。")
      }
      let page = VerticalPage(original, positions: positions)
      let result = try page.recognize(allowBlank: true)
      let text = result.compactMap { $0["text"] as? String }
      guard text.count == range.count else { throw mismatch }
      candidates = (range, text)
    }
    let data = NSMutableData()
    guard let candidates,
          let dest = CGImageDestinationCreateWithData(data, "public.png" as CFString, 1, nil) else {
      throw ScanFailure("无法生成原栏预览。")
    }
    CGImageDestinationAddImage(dest, crop, nil)
    guard CGImageDestinationFinalize(dest) else { throw ScanFailure("无法生成原栏预览。") }
    return (data as Data, candidates.text[column - candidates.range.lowerBound])
  }

  func recognize(at index: Int, lanes: [[Double]], gloss: [Bool], masks: [[Double]]) throws -> [[String: Any]] {
    let invalid = ScanFailure("分区数量或位置无效，请重新框选。")
    func rect(_ data: [Double]) throws -> CGRect {
      guard data.count == 4, data.allSatisfy(\.isFinite), data[0] >= 0, data[1] >= 0,
            data[2] > 0, data[3] > 0, data[0] + data[2] <= 1.000001,
            data[1] + data[3] <= 1.000001 else { throw invalid }
      return CGRect(x: data[0], y: data[1], width: data[2], height: data[3])
    }
    guard !lanes.isEmpty, lanes.count == gloss.count, lanes.count <= 128, masks.count <= 128 else { throw invalid }
    let columns = try lanes.map(rect)
    guard columns.allSatisfy({ $0.width <= 0.4 }),
          columns.reduce(0.0, { $0 + $1.width * $1.height }) <= 2 else { throw invalid }
    let page = try VerticalPage(image(at: index), lanes: columns, gloss: gloss, masks: masks.map(rect))
    return try page.recognize(allowBlank: true)
  }
}
