// Optional smoke test compiled only with UI_TEST=1. Uses the actual window and queue.
import SwiftUI
import PDFKit

@MainActor func exercise(_ app: App) {
    let suite = "InkLeaf.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    precondition(Model.styles(defaults) == (.original,false))
    defaults.set(true,forKey: "wood")
    precondition(Model.styles(defaults) == (.vermilion,false))
    precondition(defaults.object(forKey: "wood") == nil && Model.styles(defaults) == (.vermilion,false))
    defaults.set(true,forKey: "halfRail")
    precondition(Model.styles(defaults) == (.vermilion,true))
    defaults.set(false,forKey: "vermilion")
    precondition(Model.styles(defaults) == (.original,true))
    defaults.removePersistentDomain(forName: suite)
    let model = app.model
    let args = CommandLine.arguments
    guard args.count >= 4 else { fatalError("Supply a test output folder, screenshot path and input files.") }
    model.folder = URL(fileURLWithPath: args[1])
    model.smart = true
    model.cover = true
    model.traditional = false
    model.choosePunctuation(.original)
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
            if let requested = ProcessInfo.processInfo.environment["INK_TEST_TARGET"], let index = Int(requested) {
                setbuf(stdout,nil)
                DispatchQueue.main.asyncAfter(deadline: .now()+45) {
                    print("Timeout",model.tab,model.turning,model.enlarged,model.alert,model.pages?.positions as Any)
                    exit(1)
                }
                let body = 1, toc = 2
                let folder = model.folder
                @MainActor func capture(_ name: String) {
                    let view = app.window.contentView!
                    view.displayIfNeeded()
                    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try! rep.representation(using: .png, properties: [:])!.write(to: folder.appendingPathComponent(name+".png"))
                }
                @MainActor func measure(_ updates: [(String, @MainActor () -> Void)], _ finish: @escaping @MainActor () -> Void) {
                    guard let next = updates.first else { finish(); return }
                    let planBeforeChange = model.pages!.file.source!.plan!
                    let ready = planBeforeChange.readyBody, position = model.pages!.positions[body]
                    let start = CACurrentMediaTime(), old = model.pages!.images[body]
                    next.1()
                    precondition(model.pages!.images[body] === old)
                    @MainActor func tick() {
                        if model.turning {
                            DispatchQueue.main.asyncAfter(deadline: .now()+0.002) { tick() }
                            return
                        }
                        precondition(model.alert.isEmpty && model.pages != nil && model.tab == body)
                        app.window.contentView!.displayIfNeeded()
                        print(next.0,Int((CACurrentMediaTime()-start)*1000),"ms",model.pages!.localAnchor as Any)
                        capture(next.0)
                        if let face = BodyFace(rawValue: next.0) {
                            precondition(model.face == face && model.pages!.images[body] !== old)
                            precondition(model.pages!.file.source!.plan === planBeforeChange)
                            precondition(planBeforeChange.readyBody == ready && model.pages!.positions[body] == position)
                        }
                        measure(Array(updates.dropFirst()),finish)
                    }
                    tick()
                }
                model.tab = body
                model.chooseFace(.ming)
                model.chooseCopyright(true)
                wait(until: { !model.turning }) {
                    model.chooseTab(toc)
                    wait(until: { !model.turning }) {
                        let plan = model.pages!.file.source!.plan!
                        try! plan.extendIndex(through: index,check: {})
                        let (image,state) = try! model.pages!.file.source!.image(true,index,model.face)
                        model.pages!.images[toc] = image
                        model.pages!.state = state
                        model.pages!.positions[toc] = index
                        let point = CGPoint(x: 503-41*3,y: 170)
                        wait(until: { true }) {
                            capture("目录")
                            model.jump(point)
                            wait(until: { !model.turning && model.tab == body }) {
                                let pos = model.pages!.positions[body]!
                                precondition(model.pages!.positions[toc] == index)
                                precondition(try! plan.target(index,at: point,check: {}) == pos)
                                print("jump",index+1,"->",pos+1,"ready",plan.readyBody)
                                capture("正文")
                                let count = plan.readyBody
                                measure([("wenkai",{ model.chooseFace(.wenkai) }),
                                         ("sung",{ model.chooseFace(.sung) }),
                                         ("iansui",{ model.chooseFace(.iansui) }),
                                         ("huninn",{ model.chooseFace(.huninn) }),
                                         ("hei",{ model.chooseFace(.hei) }),
                                         ("ming",{ model.chooseFace(.ming) }),
                                         ("半边版心",{ model.chooseHalfRail(true) }),
                                         ("朱色句读",{ model.choosePunctuation(.vermilion) }),
                                         ("保留版权",{ model.chooseCopyright(false) })]) {
                                    precondition(model.pages!.positions[toc] == index)
                                    if pos >= 8 {
                                        precondition(plan === model.pages!.file.source!.plan && plan.readyBody == count)
                                        precondition(model.pages!.localAnchor == plan.content[pos].origin)
                                    }
                                    model.turn(1)
                                    wait(until: { !model.turning }) {
                                        precondition(model.pages!.localAnchor == nil)
                                        print("turn",model.pages!.positions[body]!+1)
                                        model.chooseTab(toc)
                                        model.enlarged = true
                                        wait(until: { model.enlarged && !model.turning }) {
                                            let page = model.pages!.positions[toc]!
                                            let x: CGFloat = page.isMultiple(of: 2) ? 453.25 : 506.75
                                            print("zoom hit",model.tab,page,x-41*3)
                                            model.jump(CGPoint(x: x-41*3,y: 625))
                                            wait(until: { !model.turning }) {
                                                precondition(model.tab == body && model.pages!.positions[toc] == page)
                                                print("zoom",page+1,"->",model.pages!.positions[body]!+1)
                                                model.enlarged = false
                                                wait(until: { !model.enlarged }) {
                                                    guard index == 0 else { NSApp.terminate(nil); return }
                                                    app.window.setContentSize(app.window.contentMinSize)
                                                    model.chooseCopyright(true)
                                                    wait(until: { !model.turning }) {
                                                        capture("小窗口")
                                                        let plan = model.pages!.file.source!.plan
                                                        model.cover = false
                                                        wait(until: { !model.turning && model.pages?.labels.first != "封面" }) {
                                                            precondition(model.omitCopyright && model.pages!.file.source!.plan === plan)
                                                            capture("小窗口无封面")
                                                            model.cover = true
                                                            wait(until: { !model.turning && model.pages?.labels.first == "封面" }) {
                                                                precondition(model.omitCopyright && model.pages!.file.source!.plan === plan)
                                                                print("cover off/on, minimum window",app.window.contentView!.bounds.size)
                                                                NSApp.terminate(nil)
                                                            }
                                                        }
                                                    }
                                                }
                                            }
                                        }
                                    }
                                }
                            }
                        }
                    }
                }
                return
            }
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
                            if job.id == model.selection, ProcessInfo.processInfo.environment["INK_TEST_MARKS"] != nil, let pages = model.pages,
                               let row = pages.range(at: model.tab),let source = pages.file.source,
                               ["正文","诗词"].contains(pages.labels[model.tab]) {
                                let start = pages.state.indexDone ? 1 + pages.state.indexCount :
                                    pdf.index(for: pdf.outlineRoot!.child(at: 2)!.destination!.page!)
                                func match(_ image: NSImage, _ position: Int) {
                                    let page = pdf.page(at: start + position)!
                                    let raster = page.thumbnail(of: NSSize(width: 1100,height: 1556),for: .mediaBox)
                                    precondition(raster.tiffRepresentation == image.tiffRepresentation,
                                                 "预览与导出正文不一致")
                                }
                                match(pages.images[model.tab],row.page)
                                if !pages.state.indexDone && !pages.state.bodyDone {
                                    let (next,state) = try! source.image(false,pages.state.bodyCount,model.face)
                                    precondition(!state.indexDone)
                                    match(next,pages.state.bodyCount)
                                    _ = try! source.image(true,pages.state.indexCount,model.face)
                                    match(try! source.image(false,1,model.face).0,1)
                                }
                                print("预览与导出正文一致",row.page + 1,"目录已排",pages.state.indexCount,"目录总页",start-1)
                            }
                        }
                        NSApp.terminate(nil)
                    }
                }
                if ProcessInfo.processInfo.environment["INK_TEST_MARKS"] != nil {
                    let current = model.pages!
                    let positions = current.positions
                    let tab = model.tab
                    model.enlarged = true
                    wait(until: { model.enlarged }) {
                        let style: Punctuation = ProcessInfo.processInfo.environment["INK_TEST_MARKS"] == "original" ? .original : .vermilion
                        let folded = ProcessInfo.processInfo.environment["INK_TEST_HALF"] == "1"
                        model.choosePunctuation(.vermilion)
                        model.chooseHalfRail(!folded)
                        model.choosePunctuation(.original)
                        model.choosePunctuation(style)
                        model.chooseHalfRail(folded)
                        wait(until: { model.pages != nil && !model.turning }) {
                            let updated = model.pages!
                            precondition(model.enlarged && model.tab == tab && model.punctuation == style && model.halfRail == folded)
                            precondition(updated.positions == positions)
                            if folded || style != .original {
                                precondition(updated.images[tab].tiffRepresentation != current.images[tab].tiffRepresentation)
                            }
                            model.enlarged = false
                            wait(until: { !model.enlarged },then: finish)
                        }
                    }
                    return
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
