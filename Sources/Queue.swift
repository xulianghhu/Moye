import Foundation

struct Inputs {
    static let formats = ["epub","mobi","azw","azw3","docx","txt","pdf"]
    var files = [URL]()
    var failures = [String]()
    private var seen = Set<URL>()

    init(_ urls: [URL]) {
        let fm = FileManager.default
        func include(_ file: URL) {
            if Self.formats.contains(file.pathExtension.lowercased()), !file.lastPathComponent.hasPrefix("~$"),
               seen.insert(file.resolvingSymlinksInPath().standardizedFileURL).inserted {
                files.append(file)
            }
        }
        for url in urls {
            var directory: ObjCBool = false
            if !fm.fileExists(atPath: url.path, isDirectory: &directory) {
                failures.append("找不到 \(url.path)")
            } else if directory.boolValue {
                var errors = [String]()
                let enumerator = fm.enumerator(at: url, includingPropertiesForKeys: [.isRegularFileKey],
                    options: [.skipsHiddenFiles,.skipsPackageDescendants]) { path,error in
                        errors.append("\(path.lastPathComponent)：\(error.localizedDescription)")
                        return true
                    }
                if let enumerator {
                    var children = [URL]()
                    for case let child as URL in enumerator {
                        if (try? child.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true { children.append(child) }
                    }
                    for file in children.sorted(by: { $0.path.localizedStandardCompare($1.path) == .orderedAscending }) { include(file) }
                } else { errors.append("无法读取 \(url.path)") }
                failures += errors
            } else { include(url) }
        }
    }
}

func exportBatch(_ arguments: [String]) -> Int32 {
    let flags = arguments.prefix { ["--traditional","--no-cover","--vermilion","--wood","--half-rail","--omit-copyright","--epub"].contains($0) || $0.hasPrefix("--font=") }
    let faceID = flags.first { $0.hasPrefix("--font=") }.map { String($0.dropFirst(7)) } ?? "kai"
    let args = arguments.dropFirst(flags.count)
    guard args.count >= 2, let directory = args.first, let face = BodyFace(rawValue: faceID) else {
        print("--export [--epub] [--traditional] [--no-cover] [--vermilion] [--half-rail] [--omit-copyright] [--font=\(BodyFace.allCases.map(\.id).joined(separator: "|"))] 输出目录 输入文件或文件夹…")
        return 2
    }
    let jobs = Inputs(args.dropFirst().map { URL(fileURLWithPath: $0) })
    jobs.failures.forEach { print($0) }
    var failed = !jobs.failures.isEmpty || jobs.files.isEmpty
    for url in jobs.files {
        autoreleasepool {
            do {
                let result = try Converter(traditional: flags.contains("--traditional"),cover: !flags.contains("--no-cover"),face: face,
                                           style: flags.contains("--wood") || flags.contains("--vermilion") ? .vermilion : .original,
                                           halfRail: flags.contains("--half-rail"),omitCopyright: flags.contains("--omit-copyright"),
                                           format: flags.contains("--epub") ? .epub : .pdf)
                    .convert(url, to: URL(fileURLWithPath: directory))
                print("\(result.url.lastPathComponent)　\(result.pages) 页　\(result.entries) 条目录", result.warnings.joined(separator: " "))
            } catch { print("\(url.lastPathComponent)：\(error.localizedDescription)"); failed = true }
        }
    }
    return failed ? 1 : 0
}
