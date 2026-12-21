// Optional smoke test compiled only with UI_TEST=1. Uses the actual window and queue.
import SwiftUI
import PDFKit

@MainActor func exercise(_ app: App) {
    let model = app.model
    let args = CommandLine.arguments
    guard args.count >= 4 else { fatalError("Supply a test output folder, screenshot path and input files.") }
    model.folder = URL(fileURLWithPath: args[1])
    model.smart = true
    model.cover = true
    model.traditional = false
    model.chooseColor(.blue)
    let target: CoverColor
    if let hex = ProcessInfo.processInfo.environment["INK_TEST_RGB"] {
        guard hex.count == 6, let rgb = Int(hex, radix: 16),
              let selected = CoverColor(color: NSColor(Color(nsColor: CoverColor(rgb: rgb).color))),
              selected.rgb == rgb else { fatalError("自定义颜色转换失败") }
        target = selected
    } else {
        target = CoverColor.palette[1].color
    }
    func wait(until ready: @escaping @MainActor () -> Bool, then action: @escaping @MainActor () -> Void) {
        DispatchQueue.main.asyncAfter(deadline: .now()+0.4) {
            if !model.previewError.isEmpty || !model.alert.isEmpty { fatalError(model.previewError + model.alert) }
            if ready() { action() } else { wait(until: ready, then: action) }
        }
    }
    wait(until: { model.pages != nil }) {
        let providers = args.dropFirst(3).map { NSItemProvider(object: URL(fileURLWithPath: $0) as NSURL) }
        guard model.drop(providers) else { exit(1) }
        wait(until: { !model.scanning && !model.jobs.isEmpty && model.pages != nil }) {
            guard let before = model.pages, before.labels.first == "封面" else { fatalError("未显示封面预览") }
            model.tab = 1
            model.chooseColor(target)
            guard model.tab == 0, model.pages?.images.first === before.images.first else { fatalError("切换底色触发重排") }
            let key = ProcessInfo.processInfo.environment["INK_TEST_FACE"]
            if let key {
                guard let face = BodyFace(rawValue: key) else { fatalError("未知字体") }
                model.tab = before.labels.firstIndex { ["正文","诗词"].contains($0) }!
                model.chooseFace(face)
            }
            wait(until: { model.coverColor == target && model.pages != nil && !model.turning }) {
                if let key {
                    guard model.face.id == key, let pages = model.pages, pages.images.first === before.images.first,
                          ["正文","诗词"].contains(pages.labels[model.tab]) else { fatalError("未切换正文预览") }
                }
                @MainActor func finish() {
                    let view = app.window.contentView!
                    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try! rep.representation(using: .png, properties: [:])!.write(to: URL(fileURLWithPath: args[2]))
                    model.start()
                    wait(until: { !model.busy }) {
                        for job in model.jobs {
                            print(job.state,job.output?.url.lastPathComponent ?? job.error ?? "")
                            guard let file = job.output, let pdf = PDFDocument(url: file.url),
                                  try! target.matches(pdf.page(at: 0)), pdf.pageCount == file.pages else { exit(1) }
                        }
                        NSApp.terminate(nil)
                    }
                }
                guard ProcessInfo.processInfo.environment["INK_TEST_PAGING"] != nil,
                      let pages = model.pages, let toc = pages.labels.firstIndex(of: "目录"),
                      let body = pages.labels.firstIndex(where: { ["正文","诗词"].contains($0) })
                else { finish(); return }
                guard let index = pages.range(at: toc), let text = pages.range(at: body),
                      pages.range(at: 0) == nil else { fatalError("预览分区错误") }
                print("目录",index.total,index.done,"正文",text.total,text.done,"代表页",text.page+1)
                var steps = [(toc,-1), (toc,1), (toc,1), (toc,-1), (body,1), (body,-1), (body,1)]
                if !text.done { steps += Array(repeating: (body,1),count: text.total-text.page) }
                @MainActor func step(_ i: Int) {
                    guard i < steps.count else {
                        let current = model.pages!
                        precondition(current.positions[toc] == (!index.done || index.total > 2 ? 1 : 0))
                        precondition(text.done || current.state.bodyCount > text.total)
                        print("续排",current.state.indexCount,current.state.bodyCount,current.positions)
                        guard !current.file.existing, let key, let choice = BodyFace(rawValue: key) else { finish(); return }
                        model.enlarged = true
                        wait(until: { model.enlarged }) {
                            model.chooseFace(.ming)
                            model.chooseFace(.wenkai)
                            model.chooseFace(choice)
                            wait(until: { !model.turning }) {
                                let refreshed = model.pages!
                                precondition(model.enlarged && model.tab == body && model.face == choice)
                                precondition(refreshed.positions == current.positions && refreshed.state.bodyCount == current.state.bodyCount)
                                precondition(refreshed.images[0] === current.images[0])
                                precondition(refreshed.images[body].tiffRepresentation == current.images[body].tiffRepresentation)
                                model.enlarged = false
                                wait(until: { !model.enlarged },then: finish)
                            }
                        }
                        return
                    }
                    let (tab,delta) = steps[i]
                    model.enlarged = i == 2 || i == 3
                    model.tab = tab
                    let old = model.pages!
                    let range = old.range(at: tab)!
                    let next = range.page + delta
                    let valid = next >= 0 && (!range.done || next < range.total)
                    model.turn(delta)
                    precondition(model.turning == valid)
                    wait(until: { !model.turning }) {
                        let updated = model.pages!
                        precondition(updated.positions[tab] == (valid ? next : range.page))
                        precondition((updated.images[tab] !== old.images[tab]) == valid)
                        step(i+1)
                    }
                }
                step(0)
            }
        }
    }
}
