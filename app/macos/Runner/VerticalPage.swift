import Foundation
import Vision

// Vision's Chinese line reader expects horizontal runs. Lay upright glyph
// crops on temporary strips; rotating the page also rotates every character.
struct VerticalPage {
  private let page: CGImage
  let lines: [[CGRect]]
  private let automatic: Bool
  private static let blank = ScanFailure("未检出可读竖栏。可对照原页手录，或换用更清晰、平正的书影。")

  init(_ source: BookScan.Detail, positions: [[CGRect]]) {
    page = source.image
    lines = positions.map { $0.map(source.map) }
    automatic = true
  }

  // A hand-drawn lane already fixes its horizontal extent. Segment within
  // that rectangle, without inheriting a neighbouring main column's pitch.
  init(_ image: CGImage, lanes: [CGRect], gloss: [Bool], masks: [CGRect]) throws {
    automatic = false
    let w = image.width, h = image.height
    let ctx = try Self.canvas(w, h)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw Self.blank }
    func bounds(_ box: CGRect) -> CGRect {
      box.applying(CGAffineTransform(scaleX: CGFloat(w), y: CGFloat(h))).integral
        .intersection(CGRect(x: 0, y: 0, width: w, height: h))
    }
    for mask in masks {
      let box = bounds(mask)
      guard !box.isEmpty else { continue }
      ctx.fill(CGRect(x: box.minX, y: CGFloat(h) - box.maxY, width: box.width, height: box.height))
    }
    var tracks = [(box: CGRect, rows: [Double], small: Bool, pitch: Int)]()
    for (lane, small) in zip(lanes, gloss) {
      let box = bounds(lane)
      guard box.width >= 8, box.height >= 8 else { throw ScanFailure("栏框太小，请重新框选。") }
      let x = Int(box.minX), y = Int(box.minY), width = Int(box.width), height = Int(box.height)
      var rows = [Double](repeating: 0, count: height)
      var sum = 0
      for v in y..<(y + height) {
        for u in x..<(x + width) { sum += Int(pixels[v * w + u]) }
      }
      let threshold = min(160, sum / (width * height) - 35)
      for v in 0..<height {
        for u in x..<(x + width) where pixels[(y + v) * w + u] < threshold { rows[v] += 1 }
      }
      // In double-line glosses the advance can match the main text even
      // though each lane is only half as wide. Keep both ends of a manual
      // crop intact rather than trimming its first/last partial period.
      let limit = small ? width * 11 / 5 : width * 13 / 10
      let pitch = Self.period(rows, max(5, width * 3 / 5)...limit)
      tracks.append((box, rows, small, pitch))
    }
    var columns = [[CGRect]]()
    for (box, rows, small, pitch) in tracks {
      let x = Int(box.minX), y = Int(box.minY), width = Int(box.width), height = Int(box.height)
      let peers = tracks.filter {
        $0.small == small && $0.box.height > box.width * 8 &&
          abs($0.box.width - box.width) < box.width / 5
      }.map(\.pitch).sorted()
      let step = height < width * 8 && peers.count >= 2 ? peers[peers.count / 2] : pitch
      let count = max(1, Int((Double(height) / Double(step)).rounded()))
      let d = max(1, height / count / 6)
      var edges = [0]
      for i in 1..<count {
        let center = height * i / count
        let start = max(1, center - d), end = min(height - 1, center + d)
        let cut = (start...end).min {
          rows[$0] + rows[$0 - 1] < rows[$1] + rows[$1 - 1]
        }
        edges.append(cut ?? center)
      }
      edges.append(height)
      var cells = [CGRect]()
      for (top, bottom) in zip(edges, edges.dropFirst()) {
        let ink = rows[top..<bottom]
        if ink.reduce(0, +) > Double(width * (bottom - top)) * 0.022,
           ink.contains(where: { $0 > Double(width) * 0.18 }) {
          cells.append(CGRect(x: x, y: y + top, width: width, height: bottom - top))
        }
      }
      columns.append(cells)
    }
    guard let source = ctx.makeImage() else { throw Self.blank }
    page = source
    lines = columns
  }

  init(_ image: CGImage) throws {
    automatic = true
    let w = image.width, h = image.height
    guard min(w, h) >= 160, max(w, h) <= 2400 else { throw Self.blank }
    let ctx = try Self.canvas(w, h)
    ctx.draw(image, in: CGRect(x: 0, y: 0, width: w, height: h))
    guard let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw Self.blank }

    // Local paper tone varies near a binding. Use the mask for segmentation
    // only; leave faint strokes in the grayscale input to the recognizer.
    let stride = w + 1, radius = min(w, h) / 22
    var sums = [Int32](repeating: 0, count: stride * (h + 1))
    for y in 0..<h {
      var row: Int32 = 0
      for x in 0..<w {
        row += Int32(pixels[y * w + x])
        sums[(y + 1) * stride + x + 1] = sums[y * stride + x + 1] + row
      }
    }
    var ink = [Bool](repeating: false, count: w * h)
    var horizontal = [Int](repeating: 0, count: h)
    var vertical = [Int](repeating: 0, count: w)
    for y in 0..<h {
      let a = max(0, y - radius), b = min(h, y + radius)
      for x in 0..<w {
        let l = max(0, x - radius), r = min(w, x + radius)
        let sum = sums[b * stride + r] - sums[a * stride + r]
          - sums[b * stride + l] + sums[a * stride + l]
        let mean = Int(sum) / ((r - l) * (b - a))
        if Int(pixels[y * w + x]) < min(168, mean - 34) {
          ink[y * w + x] = true
          horizontal[y] += 1
          vertical[x] += 1
        }
      }
    }
    // Aligned strokes of successive glyphs can have a high total projection.
    // Mask only sustained runs, not an entire vertical stripe through the type.
    var rules = [Bool](repeating: false, count: ink.count)
    func markRules(at origin: Int, step: Int, length: Int) -> Int {
      let span = max(40, length / 9), gap = max(2, span / 28)
      let cross = step == 1 ? w : 1
      let extent = step == 1 ? h : w
      let v = origin / cross, fringe = max(1, min(w, h) / 760)
      var first = 0, last = -span, covered = 0
      for i in 0...length {
        if i == length || i - last > gap {
          if last - first >= span {
            covered += last - first + 1
            for k in max(0, v - fringe)...min(extent - 1, v + fringe) {
              for n in first...last { rules[k * cross + n * step] = true }
            }
          }
          first = i
        }
        if i < length && ink[origin + i * step] { last = i }
      }
      return covered
    }
    for y in 0..<h where horizontal[y] >= w / 12 {
      if markRules(at: y * w, step: 1, length: w) < w / 5 { horizontal[y] = 0 }
    }
    for x in 0..<w where vertical[x] >= h / 12 {
      if markRules(at: x, step: w, length: h) < h / 5 { vertical[x] = 0 }
    }
    let fringe = max(1, h / 420)
    let top = (0..<h / 3).last { horizontal[$0] > w / 3 }
    let bottom = (h * 2 / 3..<h).first { horizontal[$0] > w / 3 }
    // Staggered upper rails: the lower one can cross the first character
    // on the facing page. In this band erase only actual runs of ink.
    let upper = top.flatMap { t in
      (max(0, t - h / 16)..<max(0, t - h / 60)).last { horizontal[$0] > w / 3 }
    }
    var across = [Double](repeating: 0, count: w)
    for y in 0..<h {
      let frame = horizontal[max(0, y - fringe)...min(h - 1, y + fringe)].contains { $0 > w * 2 / 5 }
      for x in 0..<w {
        if rules[y * w + x] || (frame && (upper == nil || y >= h / 3)) {
          pixels[y * w + x] = 255
          ink[y * w + x] = false
        } else if ink[y * w + x] {
          across[x] += 1
        }
      }
    }
    var columns = [[CGRect]]()
    for (region, pitch) in Self.regions(across, rules: vertical, height: h) {
      let edges = Self.cuts(Array(across[region]), pitch: pitch).map { $0 + region.lowerBound }
      var tracks = [(x: Int, end: Int, rows: [Double], step: Int)]()
      for (left, right) in zip(edges, edges.dropFirst()).reversed() {
        var x = left + pitch / 16, end = right - pitch / 16
        guard end - x > pitch / 2 else { continue }
        if right > region.upperBound - pitch / 3,
           let rule = (max(x, right - pitch / 3)..<right).max(by: { vertical[$0] < vertical[$1] }),
           vertical[rule] > h / 4 {
          end = rule - pitch / 12
          x = max(region.lowerBound, min(x, end - pitch * 9 / 10))
        }
        guard end - x > pitch / 2 else { continue }
        var down = [Double](repeating: 0, count: h)
        for y in 0..<h {
          for u in x..<end where ink[y * w + u] { down[y] += 1 }
        }
        guard down.reduce(0, +) > Double(pitch * pitch) / 6 else { continue }
        let step = Self.period(down, pitch * 6 / 10...pitch * 12 / 10)
        tracks.append((x, end, down, step))
      }
      guard !tracks.isEmpty else { continue }
      let common = tracks.map(\.step).sorted()[tracks.count / 2]
      for (x, end, down, estimate) in tracks {
        // A partial rail at the page edge may have ink in just one half
        // of the nominal column. Stretching it to full width invents text.
        if tracks.count >= 4 && (x == tracks.first?.x || x == tracks.last?.x) {
          let middle = (x + end) / 2
          let left = across[x..<middle].reduce(0, +), right = across[middle..<end].reduce(0, +)
          if min(left, right) * 10 < left + right { continue }
        }
        let step = abs(estimate - common) > common / 12 ? common : estimate
        let localTop = upper.flatMap { rules[$0 * w + (x + end) / 2] ? $0 : nil }
        let cells = Self.cells(down, x: x, width: end - x, pitch: pitch, step: step,
                               top: localTop ?? top, bottom: bottom)
        // Don't promote a lone folio number or speck to a new strip: it
        // changes Vision's batching for unrelated columns. Keep its cell.
        var start = 0
        if x > pitch && end + pitch < w {
          for i in cells.indices.dropLast() where i - start >= 3 {
            guard cells[i].minY - cells[i - 1].maxY > CGFloat(step * 3),
                  cells[i + 1].minY - cells[i].maxY <= CGFloat(step) else { continue }
            columns += Self.readingOrder(Array(cells[start..<i]), ink: ink, width: w)
            start = i
          }
        }
        columns += Self.readingOrder(Array(cells[start...]), ink: ink, width: w)
      }
    }
    guard !columns.isEmpty, let source = ctx.makeImage() else { throw Self.blank }
    page = source
    lines = columns
  }

  // A preface and its facing page can have different type sizes. Only
  // separate the grids when the two rhythms disagree and a gutter is visible.
  private static func regions(_ ink: [Double], rules: [Int], height: Int) -> [(Range<Int>, Int)] {
    let w = ink.count, h = height
    let range = max(14, h / 56)...min(h / 6, w / 3)
    let pitch = period(ink, range)
    guard w > h * 4 / 5 else { return [(0..<w, pitch)] }
    // A title or a block of dense notes can make the space between blocks
    // dominate the spectrum. Check repeated rails, then the local ink contrast.
    func local(_ side: Range<Int>) -> Int {
      let values = Array(ink[side])
      let raw = period(values, range)
      guard raw > h / 13 else { return raw }
      var rails = [Int]()
      for i in side where rules[i] > h / 4 {
        if let last = rails.last, i - last < range.lowerBound { continue }
        rails.append(i)
      }
      let distances = zip(rails, rails.dropFirst()).map { $1 - $0 }.filter(range.contains).sorted()
      if distances.count >= 3 {
        let median = distances[distances.count / 2]
        if distances.filter({ abs($0 - median) <= median / 8 }).count >= 3 { return median }
      }
      let radius = h / 32
      var sums = [Double](repeating: 0, count: values.count + 1)
      for i in values.indices { sums[i + 1] = sums[i] + values[i] }
      let contrast = values.indices.map { i -> Double in
        let a = max(0, i - radius), b = min(values.count, i + radius + 1)
        return max(0, values[i] - (sums[b] - sums[a]) / Double(b - a))
      }
      return period(contrast, range)
    }
    let left = local(0..<w / 2)
    let right = local(w / 2..<w)
    if pitch > h / 13 {
      let narrow = min(left, right), wide = max(left, right)
      // The smaller peak can be the half-column rhythm of a double gloss.
      if abs(2 * narrow - pitch) < pitch / 10 && abs(2 * wide - pitch) < pitch / 10 {
        return [(0..<w, pitch)]
      }
      if abs(2 * narrow - wide) < wide / 5 { return [(0..<w, 2 * narrow)] }
      if abs(left - right) <= min(left, right) / 6 { return [(0..<w, (left + right) / 2)] }
    }
    let full = [(0..<w, pitch > h / 13 ? min(left, right) : pitch)]
    guard abs(left - right) > min(left, right) / 6, w / 2 >= max(left, right) * 3 else { return full }
    let gap = min(left, right) / 6
    func score(_ x: Int) -> Double { ink[(x - gap)...(x + gap)].reduce(0, +) }
    guard let mid = (w * 4 / 10...w * 6 / 10).min(by: { score($0) < score($1) }),
          score(mid) / Double(gap * 2 + 1) < ink.reduce(0, +) / Double(w) * 0.35 else { return full }
    return [(mid..<w, right), (0..<mid, left)]
  }

  private static func cells(_ down: [Double], x: Int, width: Int, pitch: Int, step: Int,
                            top: Int?, bottom: Int?) -> [CGRect] {
    let h = down.count
    var breaks = cuts(down, pitch: step)
    if let top, let bottom {
      for i in 1..<(breaks.count - 1) {
        if abs(breaks[i] - top) < step / 4 { breaks[i] = top + 1 }
        if abs(breaks[i] - bottom) < step / 4 { breaks[i] = bottom - 1 }
      }
    }
    var cells = [CGRect]()
    for (y, end) in zip(breaks, breaks.dropFirst()) where end > y {
      let rows = down[y..<end]
      guard rows.reduce(0, +) > Double(pitch * step) * 0.023,
            let peak = rows.max(), peak > Double(pitch) * 0.16 else { continue }
      let active = rows.indices.filter { rows[$0] > Double(pitch) * 0.09 }
      guard let first = active.first, let last = active.last else { continue }
      // Keep a centered horizontal stroke (一); reject narrow rule fragments
      // at a crop boundary and isolated specks above the first character.
      if active.count <= step / 6 &&
          (first > y + step * 2 / 3 || last < y + step / 3 || end - y < step / 2 ||
           peak > Double(width) * 0.9 ||
           (y < h / 3 && cells.isEmpty && down[max(0, y - step)..<y].allSatisfy { $0 == 0 } &&
            down[end..<min(h, end + step / 2)].allSatisfy { $0 == 0 })) { continue }
      cells.append(CGRect(x: x, y: y, width: width, height: end - y))
    }
    if let top, let bottom {
      let inside = cells.filter { $0.midY > CGFloat(top) && $0.midY < CGFloat(bottom) }
      if inside.count * 2 >= cells.count { cells = inside }
    }
    // Pull cuts between continuous glyphs toward the local grid. A blank
    // space or a change of run starts a new grid, not a guessed character.
    var start = 0
    while start < cells.count {
      var stop = start + 1
      while stop < cells.count && cells[stop].minY == cells[stop - 1].maxY { stop += 1 }
      if stop - start >= 4 {
        let first = cells[start].minY
        let advance = (cells[stop - 1].maxY - first) / CGFloat(stop - start)
        for i in start..<stop {
          let ideal = first + CGFloat(i - start) * advance
          let y = (0.4 * ideal + 0.6 * cells[i].minY).rounded()
          let end = (0.4 * (ideal + advance) + 0.6 * cells[i].maxY).rounded()
          cells[i] = CGRect(x: CGFloat(x), y: y, width: CGFloat(width), height: end - y)
        }
      }
      start = stop
    }
    return cells
  }

  // Split paired small type only when a sustained gutter separates ink on
  // both sides. One glyph with a left/right radical is not enough evidence.
  private static func readingOrder(_ cells: [CGRect], ink: [Bool], width: Int) -> [[CGRect]] {
    guard let firstCell = cells.first else { return [] }
    let x = Int(firstCell.minX), size = Int(firstCell.width)
    let profiles = cells.map { cell -> [Int] in
      var counts = [Int](repeating: 0, count: size)
      for y in Int(cell.minY)..<Int(cell.maxY) {
        for i in 0..<size where ink[y * width + x + i] { counts[i] += 1 }
      }
      return counts
    }
    func gutter(_ counts: [Int], fine: Bool) -> Int? {
      let d = max(1, size / (fine ? 36 : 24))
      var cut = 0, best = Int.max
      let margin = fine ? 38 : 42
      for i in size * margin / 100...size * (100 - margin) / 100 {
        let sum = counts[(i - d)..<(i + d)].reduce(0, +)
        if sum < best || (sum == best && abs(i - size / 2) < abs(cut - size / 2)) {
          cut = i
          best = sum
        }
      }
      let total = counts.reduce(0, +)
      guard best * size * (fine ? 2 : 5) < total * 2 * d,
            min(counts[..<cut].reduce(0, +), counts[cut...].reduce(0, +)) * 5 > total else { return nil }
      return x + cut
    }
    var result = [[CGRect]]()
    // A fine seam is credible only if it lines up through most of a long
    // interior lane. Keep the stricter test near cropped page edges.
    var gaps = profiles.map { gutter($0, fine: false) }
    if cells.count >= 8, x > size, x + 2 * size < width,
       gaps.compactMap({ $0 }).count * 5 < cells.count * 3 {
      let fine = profiles.map { gutter($0, fine: true) }
      let positions = fine.compactMap { $0 }.sorted()
      if !positions.isEmpty {
        let median = positions[positions.count / 2]
        if positions.filter({ abs($0 - median) <= size / 12 }).count * 5 >= cells.count * 3 {
          gaps = fine
        }
      }
    }
    var i = 0, first = 0
    while i < cells.count {
      guard gaps[i] != nil else { i += 1; continue }
      var j = i + 1
      while j < cells.count && gaps[j] != nil && cells[j].minY <= cells[j - 1].maxY + 1 { j += 1 }
      if j - i >= 4 {
        let centers = gaps[i..<j].compactMap { $0 }.sorted()
        let cut = CGFloat(centers[centers.count / 2])
        if first < i { result.append(Array(cells[first..<i])) }
        for (l, r) in [(cut, cells[i].maxX), (cells[i].minX, cut)] {
          result.append(cells[i..<j].map { CGRect(x: l, y: $0.minY, width: r - l, height: $0.height) })
        }
        first = j
      }
      i = j
    }
    if first < cells.count { result.append(Array(cells[first...])) }
    return result
  }

  private static func canvas(_ width: Int, _ height: Int) throws -> CGContext {
    guard let ctx = CGContext(data: nil, width: width, height: height, bitsPerComponent: 8,
                              bytesPerRow: width, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0) else {
      throw ScanFailure("无法分配识别图像，请缩小书影。")
    }
    ctx.setFillColor(gray: 1, alpha: 1)
    ctx.fill(CGRect(x: 0, y: 0, width: width, height: height))
    return ctx
  }

  // Strongest periodic component of the ink projection gives an approximate
  // column pitch, then a separate character pitch for each column.
  private static func period(_ values: [Double], _ range: ClosedRange<Int>) -> Int {
    let mean = values.reduce(0, +) / Double(values.count)
    var best = 0.0, pitch = range.lowerBound
    for p in range {
      var s = 0.0, c = 0.0
      let angle = 2 * Double.pi / Double(p)
      for (i, v) in values.enumerated() {
        s += sin(Double(i) * angle) * (v - mean)
        c += cos(Double(i) * angle) * (v - mean)
      }
      let score = s * s + c * c
      if score > best {
        best = score
        pitch = p
      }
    }
    return pitch
  }

  // Minimize ink at each cut while penalizing departures from the local
  // rhythm. This tolerates small gaps within characters and slight skew.
  private static func cuts(_ input: [Double], pitch: Int) -> [Int] {
    // Let the final cut fall in blank paper instead of forcing the outer
    // edge of the photo to be a character/column boundary.
    let ink = input + [Double](repeating: 0, count: 2 * pitch)
    let n = ink.count, d = pitch / 12
    let scale = max(1, ink.reduce(0, +) / Double(n)) * Double(2 * d + 1)
    var cost = [Double](repeating: 0, count: n)
    var prev = [Int](repeating: 0, count: n)
    let low = pitch * 6 / 10, high = pitch * 14 / 10
    for i in low..<n {
      cost[i] = .infinity
      for j in max(0, i - high)...(i - low) {
        let diff = Double(i - j - pitch) / Double(pitch)
        let value = cost[j] + diff * diff * 10
        if value < cost[i] {
          cost[i] = value
          prev[i] = j
        }
      }
      cost[i] += ink[max(0, i - d)...min(n - 1, i + d)].reduce(0, +) / scale
    }
    var i = n - 1
    var result = [Int]()
    while i > 0 {
      result.append(i)
      i = prev[i]
    }
    return [0] + result.reversed().filter { $0 < input.count } + [input.count]
  }

  private static func normalize(_ pixels: UnsafeMutablePointer<UInt8>, stride: Int, side: Int) {
    var histogram = [Int](repeating: 0, count: 256)
    for y in 0..<side {
      for x in 0..<side { histogram[Int(pixels[y * stride + x])] += 1 }
    }
    // Estimate paper and ink separately for each cell. Bound the gain so
    // faint stains and JPEG noise do not turn into full black strokes.
    var dark = 0, light = 255, n = 0
    while n < side * side / 20 { n += histogram[dark]; dark += 1 }
    n = 0
    while n < side * side / 3 { n += histogram[light]; light -= 1 }
    let gain = min(2.5, 215.0 / Double(max(12, light - dark)))
    for y in 0..<side {
      for x in 0..<side {
        let at = y * stride + x
        pixels[at] = UInt8(clamping: Int(246 + gain * Double(Int(pixels[at]) - light)))
      }
    }
  }

  private struct Reading {
    var text = ""
    var confidence: Float?
  }

  // On an overlong strip only, check for a rail entering the edge of a
  // glyph. A short stroke or a line in the middle is not a margin.
  static func clearRails(_ pixels: UnsafeMutablePointer<UInt8>, stride: Int, side: Int) {
    for direction in [-1, 1] {
      let edge = direction == 1 ? 0 : side - 1
      var end = 0
      for i in 1..<(side / 5) {
        let x = edge + direction * i
        var dark = 0
        for y in 0..<side {
          let p = y * stride + x
          if min(pixels[p - 1], pixels[p], pixels[p + 1]) < 160 { dark += 1 }
        }
        if dark * 20 >= side * 19 { end = i }
      }
      if end > 0 {
        for y in 0..<side {
          for i in 0...end { pixels[y * stride + edge + direction * i] = 255 }
        }
      }
    }
  }

  private enum Retry { case spaced, trimRails }

  private func read(_ request: VNRecognizeTextRequest, cell: Int, enhance: Bool,
                    selected: [Int]? = nil, retry: Retry? = nil) throws -> [Reading] {
    var result = [Reading](repeating: Reading(), count: lines.count)
    // Bound the scratch image even for unusually long, narrow columns.
    let strips = (selected ?? Array(lines.indices)).flatMap { line in
      stride(from: 0, to: lines[line].count, by: 32).map { (line, $0) }
    }
    for start in stride(from: 0, to: strips.count, by: 24) {
      let batch = strips[start..<min(start + 24, strips.count)]
      let rowHeight = cell + 20
      let width = (1 + (batch.map { min(32, lines[$0.0].count - $0.1) }.max() ?? 0)) * cell
      let height = rowHeight * batch.count
      let ctx = try Self.canvas(width, height)
      for (row, (line, offset)) in batch.enumerated() {
        for (i, box) in lines[line].dropFirst(offset).prefix(32).enumerated() {
          guard let glyph = page.cropping(to: box) else { throw Self.blank }
          let tile = CGRect(x: cell / 2 + i * cell, y: height - cell - 10 - row * rowHeight,
                            width: cell, height: cell)
          ctx.draw(glyph, in: retry == .spaced ? tile.insetBy(dx: 3, dy: 3) : tile)
        }
      }
      if enhance {
        guard let pixels = ctx.data?.assumingMemoryBound(to: UInt8.self) else { throw Self.blank }
        for (row, (line, offset)) in batch.enumerated() {
          for i in 0..<min(32, lines[line].count - offset) {
            let start = (row * rowHeight + (rowHeight - cell) / 2) * ctx.bytesPerRow + cell / 2 + i * cell
            Self.normalize(pixels + start, stride: ctx.bytesPerRow, side: cell)
            if retry == .trimRails {
              Self.clearRails(pixels + start, stride: ctx.bytesPerRow, side: cell)
            }
          }
        }
      }
      guard let sheet = ctx.makeImage() else { throw Self.blank }
      try VNImageRequestHandler(cgImage: sheet).perform([request])
      for item in (request.results ?? []).sorted(by: { $0.boundingBox.minX < $1.boundingBox.minX }) {
        let row = Int((1 - item.boundingBox.midY) * Double(batch.count))
        if (0..<batch.count).contains(row), let candidate = item.topCandidates(1).first {
          let line = strips[start + row].0
          result[line].text += candidate.string
          result[line].confidence = min(result[line].confidence ?? 1, candidate.confidence)
        }
      }
    }
    return result
  }

  // Only combine visual readings that align one-to-one with the cells. Swift
  // string equality can equate distinct compatibility ideographs; compare bytes.
  static func confirmed(_ primary: String, gray: String, enhanced: String, count: Int) -> String {
    guard gray.count == count, enhanced.count == count else { return primary }
    if gray.utf8.elementsEqual(enhanced.utf8) { return gray }
    guard primary.count == count else { return primary }
    return String(zip(primary, zip(gray, enhanced)).map { original, pair in
      pair.0.utf8.elementsEqual(pair.1.utf8) ? pair.0 : original
    })
  }

  func recognize(allowBlank: Bool = false) throws -> [[String: Any]] {
    let request = VNRecognizeTextRequest()
    request.recognitionLevel = .accurate
    request.usesLanguageCorrection = false
    guard try request.supportedRecognitionLanguages().contains("zh-Hant") else {
      throw ScanFailure("当前系统没有繁体中文离线识别能力。")
    }
    request.recognitionLanguages = ["zh-Hant"]
    var readings = try read(request, cell: 60, enhance: automatic)
    if automatic {
      let gray = try read(request, cell: 64, enhance: false)
      let enhanced = try read(request, cell: 64, enhance: true)
      for i in lines.indices {
        let text = Self.confirmed(readings[i].text, gray: gray[i].text,
                                  enhanced: enhanced[i].text, count: lines[i].count)
        if !readings[i].text.utf8.elementsEqual(text.utf8) {
          readings[i].text = text
          readings[i].confidence = [readings[i], gray[i], enhanced[i]].compactMap(\.confidence).min()
        }
      }
      let missed = lines.indices.filter { lines[$0].count >= 3 && readings[$0].text.count * 2 < lines[$0].count }
      let extra = lines.indices.filter { lines[$0].count >= 3 && readings[$0].text.count > lines[$0].count }
      for (indices, mode) in [(missed, Retry.spaced), (extra, .trimRails)] where !indices.isEmpty {
        let retry = try read(request, cell: mode == .spaced ? 60 : 64, enhance: true,
                             selected: indices, retry: mode)
        for i in indices {
          let count = lines[i].count
          let error = abs(retry[i].text.count - count)
          if error <= max(1, count / 10) && error < abs(readings[i].text.count - count) {
            let confidence = [readings[i], retry[i]].compactMap(\.confidence).min()
            readings[i] = Reading(text: retry[i].text, confidence: confidence)
          }
        }
      }
    }
    guard allowBlank || readings.contains(where: { !$0.text.isEmpty }) else { throw Self.blank }
    return lines.indices.map { index in
      let cells = lines[index]
      let rect = cells.reduce(CGRect.null) { $0.union($1) }
      let w = CGFloat(page.width), h = CGFloat(page.height)
      var line: [String: Any] = ["text": readings[index].text, "cells": cells.count]
      if !rect.isNull {
        line["box"] = [rect.minX / w, rect.minY / h, rect.width / w, rect.height / h]
      }
      if let score = readings[index].confidence { line["confidence"] = Double(score) }
      return line
    }
  }
}
