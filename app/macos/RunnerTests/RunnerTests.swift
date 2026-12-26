import CoreGraphics
import Darwin
import Foundation
import Testing
@testable import moye

struct RunnerTests {
  @Test func originalCellMappingAccountsForCenteredPdfAndFractionalEdges() throws {
    let context = try #require(CGContext(data: nil, width: 2400, height: 1800, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    let source = BookScan.Detail(image: try #require(context.makeImage()),
                                 originalBounds: CGRect(x: 300, y: 225, width: 1800, height: 1350))
    let glyph = source.map(CGRect(x: 303, y: 228, width: 41, height: 70))
    #expect(glyph == CGRect(x: 4, y: 4, width: 55, height: 94))
    let line = VerticalPage(source, positions: [[CGRect(x: 300, y: 225, width: 30, height: 30)],
                                                [CGRect(x: 2070, y: 1545, width: 30, height: 30)]])
    #expect(line.lines == [[CGRect(x: 0, y: 0, width: 40, height: 40)],
                           [CGRect(x: 2360, y: 1760, width: 40, height: 40)]])
  }

  @Test func mixedTypeUsesIndependentGridsInReadingOrder() throws {
    let context = try #require(CGContext(data: nil, width: 1100, height: 900, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1100, height: 900))
    context.setFillColor(gray: 0, alpha: 1)
    // Geometric marks, not font or Vision fixtures: only exercise segmentation.
    for (x, pitch, columns, count) in [(600, 68, 7, 14), (30, 46, 10, 21)] {
      for i in 0..<columns {
        for j in 0..<count {
          let y = 75 + j * (756 / count)
          context.fill(CGRect(x: x + i * pitch, y: y, width: pitch / 2, height: 756 / count / 2))
        }
      }
    }
    let image = try #require(context.makeImage())
    let lines = try VerticalPage(image).lines
    #expect(lines.map(\.count) == Array(repeating: 14, count: 7) + Array(repeating: 21, count: 10))
    #expect(lines.first?.first?.minX ?? 0 > 900)
    for line in lines {
      #expect(zip(line, line.dropFirst()).allSatisfy { $0.maxY <= $1.minY })
    }
  }

  @Test func confirmationRequiresAlignedIndependentReadings() {
    #expect(VerticalPage.confirmed("川𠀀土", gray: "山𠀀士", enhanced: "山𠀀土", count: 3) == "山𠀀土")
    #expect(VerticalPage.confirmed("山月", gray: "山川月", enhanced: "山河月", count: 3) == "山月")
    #expect(VerticalPage.confirmed("山月", gray: "山川月", enhanced: "山川月", count: 3) == "山川月")
    #expect(VerticalPage.confirmed("未", gray: "神", enhanced: "神", count: 1) == "未")
  }

  @Test func sparseHeadingsUseRulingPitchInsteadOfSpaceBetweenHeadings() throws {
    let context = try #require(CGContext(data: nil, width: 1200, height: 960, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1200, height: 960))
    context.setFillColor(gray: 0, alpha: 1)
    for i in 0...21 {
      let x = 70 + i * 50
      context.fill(CGRect(x: x, y: 80, width: 3, height: 800))
      if i % 3 == 1 {
        for j in 0..<5 {
          context.fill(CGRect(x: x + 9, y: 480 + j * 42, width: 34, height: 28))
        }
      }
    }
    let lines = try VerticalPage(#require(context.makeImage())).lines
    #expect(lines.map(\.count) == Array(repeating: 5, count: 7))
    #expect(lines.allSatisfy { $0[0].width <= 60 })
  }

  @Test func separatedTitleAndSealKeepIndependentSourceBoxesButLoneFolioStaysInLane() throws {
    let context = try #require(CGContext(data: nil, width: 1100, height: 960, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 1100, height: 960))
    context.setFillColor(gray: 0, alpha: 1)
    for column in 0..<8 {
      let x = 150 + 76 * column
      for row in 0..<14 where column < 6 || row < 5 || row == 13 || (column == 7 && row == 12) {
        context.fill(CGRect(x: x, y: 850 - row * 58, width: 41, height: 30))
      }
    }
    let lines = try VerticalPage(#require(context.makeImage())).lines
    try #require(lines.count == 9)
    #expect(lines[0].count == 5)
    #expect(lines[1].count == 2)
    #expect(lines[0][0].minX == lines[1][0].minX)
    #expect(lines[0][4].maxY < lines[1][0].minY)
    try #require(lines[2].count == 6)
    #expect(lines[2][5].minY == lines[1][1].minY)
    #expect(lines.dropFirst(3).allSatisfy { $0.count == 14 })
  }

  @Test func trimRetryKeepsShortStrokesAndCentralRulesWithinPaddedRows() {
    let side = 64, stride = 86
    var pixels = [UInt8](repeating: 255, count: stride * side)
    for y in 0..<side {
      for x in [2, 32, 61, 80] { pixels[y * stride + x] = 0 }
      if y > 6 { pixels[y * stride + 10] = 0 }
    }
    pixels.withUnsafeMutableBufferPointer {
      VerticalPage.clearRails($0.baseAddress!, stride: stride, side: side)
    }
    for y in 0..<side {
      #expect(pixels[y * stride + 2] == 255)
      #expect(pixels[y * stride + 61] == 255)
      #expect(pixels[y * stride + 32] == 0)
      #expect(pixels[y * stride + 80] == 0)
      if y > 6 { #expect(pixels[y * stride + 10] == 0) }
    }
  }

  @Test func denseGlossDoesNotSplitThreeMainCharactersWithSeparateRadicals() throws {
    let context = try #require(CGContext(data: nil, width: 960, height: 900, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 960, height: 900))
    context.setFillColor(gray: 0, alpha: 1)
    for i in 0..<10 {
      for j in 0..<14 {
        let x = 100 + i * 74, y = 805 - j * 55
        if i == 5 && j != 10 {
          context.fill(CGRect(x: x, y: y, width: 17, height: 33))
          context.fill(CGRect(x: x + 30, y: y, width: 17, height: 33))
        } else {
          context.fill(CGRect(x: x, y: y, width: 47, height: 33))
        }
      }
    }
    let lines = try VerticalPage(#require(context.makeImage())).lines
    #expect(lines.filter { $0.count == 10 }.count == 2)
    #expect(lines.filter { $0.count == 4 }.count == 1)
    #expect(lines.filter { $0.count == 14 }.count == 9)
  }

  @Test func pairedRunsReturnToTheMainColumnWithoutSplittingAnIsolatedRadical() throws {
    let context = try #require(CGContext(data: nil, width: 640, height: 760, bitsPerComponent: 8,
                                         bytesPerRow: 0, space: CGColorSpaceCreateDeviceGray(), bitmapInfo: 0))
    context.setFillColor(gray: 1, alpha: 1)
    context.fill(CGRect(x: 0, y: 0, width: 640, height: 760))
    context.setFillColor(gray: 0, alpha: 1)
    for i in 0..<9 {
      for j in 0..<14 {
        let x = 44 + 64 * i, y = 700 - 50 * j
        if i == 4 && (4..<10).contains(j) || i == 2 && j == 6 {
          context.fill(CGRect(x: x, y: y, width: 15, height: 27))
          context.fill(CGRect(x: x + 25, y: y, width: 15, height: 27))
        } else {
          context.fill(CGRect(x: x, y: y, width: 40, height: 27))
        }
      }
    }
    let page = try VerticalPage(#require(context.makeImage()))
    let pair = page.lines.filter { $0.count == 6 }
    try #require(pair.count == 2)
    #expect(pair[0][0].minX == pair[1][0].maxX)
    #expect(page.lines.filter { $0.count == 14 }.count == 8)
    #expect(page.lines.filter { $0.count == 4 }.count == 2)
  }

  @Test func loadsEmbeddedRustBridge() throws {
    let frameworks = try #require(Bundle.main.privateFrameworksURL)
    let path = frameworks.appendingPathComponent("libmoye_bridge.dylib").path
    let loaded = dlopen(path, RTLD_NOW | RTLD_LOCAL)
    let library = try #require(loaded)
    defer { dlclose(library) }
    for name in ["moye_abi_version", "moye_request", "moye_free", "moye_scan_pdf_pages"] {
      let symbol = dlsym(library, name)
      #expect(symbol != nil)
    }
  }
}
