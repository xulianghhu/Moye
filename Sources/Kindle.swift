import Foundation

extension Archive {
    init(kindle url: URL, check: () throws -> Void) throws {
        guard let helper = Bundle.main.url(forAuxiliaryExecutable: "KindleReader") else {
            throw Problem("缺少 Kindle 导入组件，请重新解压完整应用。")
        }
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: folder) }
        let archive = folder.appendingPathComponent("text.zip")
        guard fm.createFile(atPath: archive.path,contents: nil) else { throw Problem("无法创建 Kindle 临时文件。") }
        let input = try FileHandle(forReadingFrom: url)
        defer { try? input.close() }
        let output = try FileHandle(forWritingTo: archive)
        defer { try? output.close() }
        let job = Process()
        job.executableURL = helper
        job.standardInput = input
        job.standardOutput = output
        try check()
        try job.run()
        let limit = ProcessInfo.processInfo.systemUptime + 90
        while job.isRunning {
            do {
                try check()
                if ProcessInfo.processInfo.systemUptime > limit { throw Problem("Kindle 解析超时，请检查文件或分卷处理。") }
            } catch {
                if job.isRunning { job.terminate() }
                job.waitUntilExit()
                throw error
            }
            Thread.sleep(forTimeInterval: 0.03)
        }
        guard job.terminationReason == .exit else { throw Problem("Kindle 文件损坏或结构不受支持，解析已停止。") }
        switch job.terminationStatus {
        case 0:
            try self.init(archive,check: check)
            // libmobi emits UTF-8. Without a BOM, Foundation's HTML repair decodes
            // legacy MOBI markup (e.g. unbound mbp:pagebreak tags) as Windows-1252.
            for path in files.keys where path.hasSuffix(".html") {
                guard let data = files[path], String(data: data,encoding: .utf8) != nil else {
                    throw Problem("Kindle 正文编码无效，无法可靠提取文字。")
                }
                if !data.starts(with: [0xef,0xbb,0xbf]) { files[path] = Data([0xef,0xbb,0xbf]) + data }
            }
        case 3: throw Problem("Kindle 电子书已加密或受 DRM 保护，仅支持无 DRM 文件。")
        case 4: throw Problem("不支持此 Kindle 变体。请使用无 DRM 的 MOBI7 或 KF8 文字书。")
        case 5: throw Problem("Kindle 文件或解压文本过大，请分卷处理。")
        case 6: throw Problem("无法写出 Kindle 临时文件，请检查可用空间。")
        default: throw Problem("Kindle 文件损坏或结构不完整，无法读取。")
        }
    }
}
