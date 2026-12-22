// Optional smoke test compiled only with UI_TEST=1. Uses the actual window and queue.
import SwiftUI
import PDFKit

@MainActor func exercise(_ app: App) {
    let suite = "InkLeaf.test.\(UUID().uuidString)"
    let defaults = UserDefaults(suiteName: suite)!
    precondition(CoverColor.saved(defaults) == .pine)
    defaults.set(0x13413C,forKey: "coverRGB")
    precondition(CoverColor.saved(defaults) == CoverColor(rgb: 0x13413C))
    defaults.set(true,forKey: "coverPreset")
    defaults.set(true,forKey: "coverSolid")
    precondition(CoverColor.saved(defaults) == CoverColor(rgb: 0x13413C))
    let savedColor = CoverColor.schemes.first { $0.name == "玄金" }!.color
    savedColor.save(defaults)
    precondition(CoverColor.saved(defaults) == savedColor)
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
    model.chooseColor(.pine)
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
            if let mode = ProcessInfo.processInfo.environment["INK_TEST_EDITS"] {
                let job = model.selected!
                let source = before.file.source!
                let body = before.labels.firstIndex(where: { ["正文","诗词"].contains($0) })!
                @MainActor func capture(_ name: String) {
                    let view = (app.window.attachedSheet ?? app.window!).contentView!
                    view.displayIfNeeded()
                    let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)!
                    view.cacheDisplay(in: view.bounds, to: rep)
                    try! rep.representation(using: .png, properties: [:])!.write(to: model.folder.appendingPathComponent(name+".png"))
                }
                @MainActor func ready(_ run: @escaping @MainActor () -> Void) {
                    wait(until: { model.pages != nil && !model.turning },then: run)
                }
                if mode == "epub" {
                    precondition(model.format == .pdf && CoverColor.schemes.first?.color == savedColor)
                    model.chooseColor(savedColor)
                    model.choosePunctuation(.vermilion)
                    ready {
                        model.start()
                        wait(until: { !model.busy }) {
                            let pdf = model.selected!.output!
                            precondition(pdf.url.pathExtension == "pdf")
                            let image = model.pages!.images[body]
                            model.chooseFormat(.epub)
                            precondition(model.selected!.output == nil && model.pages!.images[body] === image)
                            model.chooseTab(body)
                            ready {
                                capture("EPUB-正文")
                                model.start()
                                wait(until: { !model.busy }) {
                                    let epub = model.selected!.output!
                                    precondition(epub.url.pathExtension == "epub" && pdf.pages == epub.pages && pdf.pairs == epub.pairs)
                                    precondition(FileManager.default.fileExists(atPath: pdf.url.path))
                                    model.chooseTab(0)
                                    ready {
                                        capture("EPUB-封面")
                                        print(epub.url.lastPathComponent,epub.pages,epub.entries,epub.pairs)
                                        NSApp.terminate(nil)
                                    }
                                }
                            }
                        }
                    }
                    return
                }
                if mode == "fit" {
                    let toc = before.labels.firstIndex(of: "目录")!
                    model.chooseColor(.blue)
                    let steps: [(String, @MainActor () -> Void)] = [
                        ("主窗-封面", {}),
                        ("主窗-正文", { model.chooseTab(body) }),
                        ("主窗-目录", { model.chooseTab(toc) }),
                        ("小窗-目录", { app.window.setContentSize(app.window.contentMinSize) }),
                        ("小窗-正文", { model.chooseTab(body) }),
                        ("小窗-封面", { model.chooseTab(0) }),
                        ("放大-封面", { model.enlarged = true }),
                        ("放大-正文", { model.chooseTab(body) }),
                        ("放大-正文翻页", { model.turn(1) }),
                        ("放大-目录", { model.chooseTab(toc) }),
                        ("放大-目录翻页", { model.turn(1) }),
                        ("放大-细节", { model.showDetail = true }),
                        ("放大-选列", {
                            model.chooseTab(body)
                            precondition(!model.showDetail && model.pages!.positions[body] == 1)
                            model.beginColumns()
                            for col in model.visibleColumns.prefix(2) {
                                model.pickColumn(CGPoint(x: col.rect.midX,y: col.rect.midY))
                            }
                            precondition(model.columnSelection?.range != nil)
                        }),
                        ("小面板-正文", {
                            model.columnSelection = nil
                            app.window.attachedSheet!.setContentSize(NSSize(width: 810,height: 520))
                        }),
                        ("小面板-目录", { model.chooseTab(toc) }),
                        ("小面板-封面", { model.chooseTab(0) }),
                    ]
                    @MainActor func step(_ i: Int) {
                        guard i < steps.count else {
                            precondition(model.pages!.positions[toc] == 1 && model.pages!.positions[body] == 1)
                            model.enlarged = false
                            ready { NSApp.terminate(nil) }
                            return
                        }
                        let (name,action) = steps[i]
                        action()
                        ready {
                            capture(name)
                            print(name,(app.window.attachedSheet ?? app.window!).contentView!.bounds.size)
                            step(i+1)
                        }
                    }
                    step(0)
                    return
                }
                if mode == "themes" {
                    let author = source.slip.author!
                    let folder = model.folder
                    let themes = CoverColor.schemes + [("同底白签",CoverColor(rgb: 0xC33E2C)),
                        ("浅底白签",CoverColor(rgb: 0xF6EDDB)),("自定义",.blue),
                        ("隐藏署名",.blue),("手填署名",.blue),("恢复署名",.blue)]
                    @MainActor func render(_ i: Int) {
                        guard i < themes.count else { NSApp.terminate(nil); return }
                        let (name,color) = themes[i]
                        model.chooseColor(color)
                        if name == "手填署名" { model.editCover(\.author,"山人校注",for: job.id) }
                        if name == "恢复署名" { model.editCover(\.author,nil,for: job.id) }
                        ready {
                            capture(name)
                            if i < 10 { precondition(model.pages!.images[body] === before.images[body]) }
                            let target = folder.appendingPathComponent(name)
                            try! FileManager.default.createDirectory(at: target,withIntermediateDirectories: true)
                            model.folder = target
                            model.start()
                            wait(until: { !model.busy }) {
                                let doc = PDFDocument(url: model.selected!.output!.url)!
                                let page = doc.page(at: 0)!
                                precondition(try! model.coverColor.matches(page))
                                precondition(doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == author)
                                let label = page.string!.filter { !$0.isWhitespace }
                                let expected = name == "隐藏署名" ? "" : (name == "手填署名" ? "山人校注" : author)
                                precondition(label == expected + source.slip.title || label == source.slip.title + expected)
                                print(name,label)
                                model.folder = folder
                                if name == "自定义" {
                                    model.editCover(\.author,"",for: job.id)
                                    model.select(model.jobs[1].id)
                                    ready {
                                        model.select(job.id)
                                        ready {
                                            precondition(model.selected!.coverEdits.author == "")
                                            render(i+1)
                                        }
                                    }
                                } else { render(i+1) }
                            }
                        }
                    }
                    render(0)
                    return
                }
                if mode == "book" {
                    model.chooseTab(body)
                    ready {
                        capture("opening")
                        model.chooseCopyright(true)
                        ready {
                            if model.pages!.localAnchor != nil { model.turn(0) }
                            ready {
                                precondition(model.pages!.localAnchor == nil)
                                let plan = model.pages!.file.source!.plan!
                                print("skipped",source.raw!.skipped,"ready",plan.readyBody)
                                if let phrase = ProcessInfo.processInfo.environment["INK_TEST_PHRASE"] {
                                    let row = source.raw!.lines.first(where: { $0.text.contains(phrase) })!
                                    let n = try! plan.bodyPage(near: row.origin,delta: 0,check: {})
                                    model.pages!.state = try! model.pages!.file.source!.image(false,n,model.face).1
                                    model.turn(n-model.pages!.positions[body]!)
                                }
                                ready {
                                    capture("normal")
                                    model.enlarged = true
                                    ready {
                                        capture("zoom")
                                        model.enlarged = false
                                        model.chooseCopyright(false)
                                        ready {
                                            if model.pages!.localAnchor != nil { model.turn(0) }
                                            ready { capture("restored"); NSApp.terminate(nil) }
                                        }
                                    }
                                }
                            }
                        }
                    }
                    return
                }
                if mode == "columns" {
                    let raw = source.raw!, plan = source.plan!
                    let original = raw.lines.map(\.text).joined()
                    func text(_ cols: ArraySlice<Column>) -> String {
                        cols.flatMap(\.runs).map(\.text).joined()
                    }
                    let first = plan.content[0].columns, second = plan.content[1].columns
                    precondition(first.count == 11 && second.count >= 3)
                    let single = BodyColumn(page: 0,slot: 3)
                    let cut = try! raw.removing(BodyPages(columns: single...single),from: plan,settings: source.settings!,check: {})
                    precondition(cut.lines.map(\.text).joined() == text(first[..<3]) + original.dropFirst(text(first[...3]).count))
                    let invalid = BodyColumn(page: 0,slot: 11)
                    precondition((try? raw.removing(BodyPages(columns: single...invalid),from: plan,settings: source.settings!,check: {})) == nil)
                    model.chooseTab(body)
                    ready {
                        capture("before")
                        model.beginColumns()
                        model.pickColumn(CGPoint(x: 48,y: 300))
                        model.pickColumn(CGPoint(x: 421,y: 40))
                        precondition(model.columnSelection?.first == nil)
                        model.pickColumn(CGPoint(x: 339,y: 200))
                        model.pickColumn(CGPoint(x: 421,y: 200))
                        let range = model.columnSelection!.range!
                        precondition(range.lowerBound.slot == 2 && range.upperBound.slot == 4)
                        ready {
                            capture("selected")
                            model.enlarged = true
                            ready {
                                capture("zoom")
                                model.editPages(.remove(BodyPages(columns: range)))
                                ready {
                                    model.enlarged = false
                                    let kept = text(first[..<2]) + original.dropFirst(text(first[...4]).count)
                                    precondition(model.selected!.edited!.lines.map(\.text).joined() == kept)
                                    ready {
                                        capture("after")
                                        model.editPages(.undo)
                                        ready {
                                            precondition(model.selected!.edited!.lines.map(\.text).joined() == original)
                                            model.beginColumns()
                                            model.pickColumn(CGPoint(x: 134,y: 300))
                                            model.turn(1)
                                            ready {
                                                model.pickColumn(CGPoint(x: 462,y: 300))
                                                let span = model.columnSelection!.range!
                                                precondition(span.lowerBound == BodyColumn(page: 0,slot: 9))
                                                precondition(span.upperBound == BodyColumn(page: 1,slot: 1))
                                                capture("across")
                                                model.editPages(.remove(BodyPages(columns: span)))
                                                ready {
                                                    let retained = text(first[..<9]) + original.dropFirst((text(first[...])+text(second[...1])).count)
                                                    precondition(model.selected!.edited!.lines.map(\.text).joined() == retained)
                                                    model.beginColumns()
                                                    model.choosePunctuation(.vermilion)
                                                    precondition(model.columnSelection == nil)
                                                    ready {
                                                        model.start()
                                                        wait(until: { !model.busy }) {
                                                            print("columns",model.selected!.output!.url.lastPathComponent)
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
                    return
                }
                let custom = "江南小記拾遺"
                let credit = "林小山撰"
                @MainActor func save() {
                    model.start()
                    wait(until: { !model.busy }) {
                        let files = model.jobs.map { $0.output!.url }
                        let doc = PDFDocument(url: files[0])!
                        let label = doc.page(at: 0)!.string!.filter { !$0.isWhitespace }
                        precondition(label.contains(custom))
                        if mode == "cover" {
                            precondition(label.contains(credit))
                            let author = doc.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String
                            precondition(author == source.slip.author)
                            let long = String(repeating: "江南小記", count: 20)
                            let byline = String(repeating: "西溪林小山校注", count: 4)
                            let converter = Converter(traditional: false,coverEdits: CoverEdits(title: long, author: byline))
                            let replaced = try! converter.convert(files[0],to: model.folder)
                            precondition(replaced.existing)
                            let copy = PDFDocument(url: replaced.url)!
                            precondition(copy.documentAttributes?[PDFDocumentAttribute.authorAttribute] as? String == author)
                            let updated = copy.page(at: 0)!.string!.filter { !$0.isWhitespace }
                            precondition(updated.contains(long) && updated.contains(byline))
                            precondition(copy.pageCount == doc.pageCount)
                            for i in 1..<copy.pageCount { precondition(copy.page(at: i)!.string == doc.page(at: i)!.string) }
                        }
                        print("export",files.map(\.lastPathComponent))
                        NSApp.terminate(nil)
                    }
                }
                if mode == "cover" {
                    capture("auto")
                    model.editCover(\.author,credit,for: job.id)
                    precondition(model.selected!.coverEdits.applying(to: source.slip).title == source.slip.title)
                    model.editCover(\.title,custom,for: job.id)
                    wait(until: { model.customSlip != nil }) {
                        capture("custom")
                        precondition(model.pages!.images[body] === before.images[body])
                        model.editCover(\.title,"  ",for: job.id)
                        precondition(model.selected!.coverEdits.author == credit)
                        model.editCover(\.author,"",for: job.id)
                        precondition(model.selected!.coverEdits.applying(to: source.slip).author == nil)
                        model.editCover(\.author,nil,for: job.id)
                        precondition(model.customSlip == nil)
                        model.editCover(\.title,custom,for: job.id)
                        precondition(model.selected!.coverEdits.applying(to: source.slip).author == source.slip.author)
                        model.editCover(\.author,credit,for: job.id)
                        if model.jobs.count == 1 { save(); return }
                        model.select(model.jobs[1].id)
                        ready {
                            precondition(model.customSlip == nil && model.selected!.coverEdits.isEmpty)
                            model.editCover(\.author,"他書署名",for: model.selected!.id)
                            model.select(job.id)
                            wait(until: { model.customSlip != nil }) {
                                precondition(model.selected!.coverEdits.author == credit)
                                model.cover = false
                                wait(until: { model.pages?.labels.first != "封面" && !model.turning }) {
                                    model.cover = true
                                    wait(until: { model.customSlip != nil && !model.turning },then: save)
                                }
                            }
                        }
                    }
                    return
                }
                for input in ["","-1","1,,2","3-1","0","1.5","1-3-4"] {
                    precondition((try? BodyPages(input)) == nil)
                }
                let numbers = try! BodyPages("1,3，5-8,6,7-8")
                precondition(numbers.label == "1, 3, 5-8")
                let plan = source.plan!, raw = source.raw!
                precondition(!plan.bodyDone)
                precondition((try? raw.removing(BodyPages("1,9999"),from: plan,settings: source.settings!,check: {})) == nil)
                precondition(plan.bodyDone)
                precondition((try? raw.removing(BodyPages("1-\(plan.readyBody)"),from: plan,settings: source.settings!,check: {})) == nil)
                model.tab = body
                ready {
                    capture("before")
                    model.editPages(.remove(try! BodyPages("1")))
                    ready {
                        capture("after")
                        precondition(model.selected!.edited!.lines.first!.text != raw.lines[0].text)
                        model.enlarged = true
                        ready {
                            model.editPages(.undo)
                            ready {
                                precondition(model.selected!.edited!.lines.map(\.text) == raw.lines.map(\.text))
                                model.editPages(.remove(numbers))
                                ready {
                                    capture("zoom")
                                    model.enlarged = false
                                    model.choosePunctuation(.vermilion)
                                    ready {
                                        model.editCover(\.title,custom,for: job.id)
                                        wait(until: { model.customSlip != nil },then: save)
                                    }
                                }
                            }
                        }
                    }
                }
                return
            }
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
