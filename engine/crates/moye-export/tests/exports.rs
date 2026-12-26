use base64::{engine::general_purpose::STANDARD, Engine};
use flate2::read::ZlibDecoder;
use moye_export::{
    automatic_slip, export_book_epub, export_book_html, export_book_pdf, export_epub, export_html,
    export_pdf, write_new_file_with_control, BookOptions, BookPart, BookPlan, ExportControl,
    ExportError,
};
use moye_import::{import_file, open_file, ImportError, ImportedFile, PdfEdition};
use moye_layout::LayoutSession;
use moye_model::{Block, BlockKind, Document, LayoutOptions, Punctuation, SourcePosition};
use skrifa::{FontRef, MetadataProvider};
use std::fs;
use std::io::{Read, Write};
use std::path::Path;
use tempfile::tempdir;
use zip::{CompressionMethod, ZipArchive};

// Use the small, tracked punctuation face when the large optional Git blobs
// are absent. The sample includes both mapped and unmapped source clusters.
fn fonts(dir: &Path) {
    let data = include_bytes!("../../../../resources/fonts/InkWood.ttf");
    fs::write(dir.join("InkLeaf.ttf"), data).unwrap();
    fs::write(dir.join("InkWood.ttf"), data).unwrap();
}

fn edition(path: &Path) -> PdfEdition {
    assert!(matches!(import_file(path), Err(ImportError::PdfEdition)));
    let ImportedFile::Edition(book) = open_file(path, true).unwrap() else {
        panic!("a complete book must not reflow")
    };
    book
}

fn session() -> LayoutSession {
    let doc = Document {
        title: "甲<&>乙".into(),
        author: "作者".into(),
        blocks: vec![
            Block::heading(1, "《一》"),
            Block::paragraph("，𠀀\u{e0100}。"),
            Block::heading(3, "小題"),
            Block::paragraph("文&字？"),
        ],
    };
    LayoutSession::new(
        doc,
        LayoutOptions {
            columns: 1,
            punctuation: Punctuation::Vermilion,
            ..Default::default()
        },
    )
    .unwrap()
}

fn streams(bytes: &[u8]) -> impl Iterator<Item = Vec<u8>> + '_ {
    let start = b"\nstream\n";
    bytes
        .windows(start.len())
        .enumerate()
        .filter_map(move |(i, w)| {
            if w != start {
                return None;
            }
            let mut stream = Vec::new();
            ZlibDecoder::new(&bytes[i + start.len()..])
                .read_to_end(&mut stream)
                .unwrap();
            Some(stream)
        })
}

#[test]
fn thread_bound_is_a_separate_print_job_and_never_replaces_an_edition() {
    use moye_export::{export_thread_bound, Binding, PrintPaper};
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let mut session = session();
    let original = session.page(0).unwrap();
    let book = BookOptions::default();
    let target = dir.path().join("線裝.pdf");
    let mut write = |limit, control: &ExportControl| {
        export_thread_bound(
            &mut session,
            &target,
            dir.path(),
            &book,
            Binding {
                paper: PrintPaper::A3,
                max_leaves: limit,
                colophon: true,
            },
            control,
        )
    };
    let control = ExportControl::default();
    assert!(matches!(
        write(Some(3), &control),
        Err(ExportError::Invalid(_))
    ));
    assert!(!target.exists());
    let cancelled = ExportControl::default();
    assert!(cancelled.cancel());
    assert!(matches!(
        write(None, &cancelled),
        Err(ExportError::Cancelled)
    ));
    assert!(!target.exists());
    let (result, count) = write(None, &control).unwrap();
    assert_eq!((count, result.pages, result.body_pages), (1, 6, Some(4)));
    let bytes = fs::read(&target).unwrap();
    assert!(matches!(
        open_file(&target, true),
        Err(ImportError::PdfEdition)
    ));
    assert!(matches!(
        write(None, &ExportControl::default()),
        Err(ExportError::AlreadyExists)
    ));
    assert_eq!(bytes, fs::read(&target).unwrap());
    assert_eq!(session.page(0).unwrap(), original);
    let ordinary = dir.path().join("普通.pdf");
    export_book_pdf(&mut session, &ordinary, dir.path(), &book).unwrap();
    edition(&ordinary);
}

#[test]
fn pdf_writes_real_page_offsets_outlines_cmaps_and_font_subsets() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let path = dir.path().join("印本.pdf");
    let mut session = session();
    let first = session.page(0).unwrap();
    let result = export_pdf(&mut session, &path, dir.path()).unwrap();
    assert!(serde_json::to_value(&result)
        .unwrap()
        .get("body_pages")
        .is_none());
    assert_eq!(Some(result.pages), session.progress().total_pages);
    assert_eq!(session.page(0).unwrap(), first);
    assert!(matches!(
        open_file(&path, true),
        Err(ImportError::PdfEdition)
    ));
    assert!(result.warnings.iter().any(|w| w.contains("缺少")));
    let pdf = fs::read(path).unwrap();
    let text = String::from_utf8_lossy(&pdf);
    let offset: usize = text
        .rsplit_once("startxref\n")
        .unwrap()
        .1
        .lines()
        .next()
        .unwrap()
        .parse()
        .unwrap();
    let xref = std::str::from_utf8(&pdf[offset..]).unwrap();
    assert!(xref.starts_with("xref\n"));
    for (i, line) in xref
        .lines()
        .skip(3)
        .take_while(|s| s.ends_with("n "))
        .enumerate()
    {
        let pos: usize = line[..10].parse().unwrap();
        assert!(pdf[pos..].starts_with(format!("{} 0 obj", i + 1).as_bytes()));
    }
    for field in [
        "/FontFile2",
        "/CIDToGIDMap",
        "/ToUnicode",
        "/Outlines",
        "/Dest",
        "/Subtype /Link",
    ] {
        assert!(text.contains(field), "missing {field}");
    }
    let streams: Vec<_> = streams(&pdf).collect();
    assert!(streams
        .iter()
        .any(|bytes| FontRef::new(bytes).is_ok_and(|f| f.charmap().map('，').is_some())));
    let extracted = streams
        .iter()
        .filter_map(|s| std::str::from_utf8(s).ok())
        .collect::<String>();
    assert!(extracted.contains("D840DC00DB40DD00"), "{extracted}");
    assert!(extracted.contains("3 Tr"));
    let glyph = &first.glyphs[0];
    assert!(extracted.contains(&format!(
        "0 -1 1 0 {} {} Tm",
        glyph.x,
        first.height - glyph.y
    )));
}

#[test]
fn automatic_titles_keep_the_main_words_without_notes_or_explicit_subtitles() {
    for (title, expected) in [
        ("清溪詩選（（附錄） (叢書)", "清溪詩選"),
        ("《清溪（校〔二〕）詩選》【新版】（附圖）：副題", "清溪詩選"),
        ("《清溪詩選：新注》", "清溪詩選"),
        ("清溪[注：初稿]詩選）——附錄", "清溪詩選"),
        ("清溪詩選(校本", "清溪詩選"),
        ("清溪詩選【補】) — 別錄", "清溪詩選"),
        ("（清溪詩選）（校本）", "清溪詩選"),
        ("《詩經》與《楚辭》", "《詩經》與《楚辭》"),
        ("清溪·詩選 第 1-3 卷 2.0", "清溪·詩選 第 1-3 卷 2.0"),
        ("A-B (ed.) 12:30: Notes", "A-B 12:30"),
        ("紀事 1912–1949", "紀事 1912–1949"),
        (
            "12345678-90ab-cdef-1234-567890abcdef-《清溪詩選》・豎排 (2)",
            "清溪詩選",
        ),
    ] {
        let slip = automatic_slip(&Document {
            title: title.into(),
            ..Default::default()
        });
        assert_eq!(slip.title, expected, "{title}");
    }
}

#[test]
fn running_titles_follow_conversion_but_not_the_cover_or_chapter_title() {
    let doc = Document {
        title: "《清溪诗选》（初版）——补注".into(),
        author: "溪客（编）".into(),
        blocks: vec![Block::heading(1, "山行：有序"), Block::paragraph("山色。")],
    };
    for half_rail in [false, true] {
        let mut session = LayoutSession::new(
            doc.clone(),
            LayoutOptions {
                half_rail,
                traditional: true,
                ..Default::default()
            },
        )
        .unwrap();
        let metadata = session.document().clone();
        assert_eq!(metadata.title, "《清溪詩選》（初版）——補註");
        assert_eq!(session.outline()[0].title, "山行：有序");
        let automatic = automatic_slip(&metadata);
        assert_eq!(automatic.title, "清溪詩選");
        assert_eq!(automatic.author, metadata.author);
        for (cover, title) in [
            (true, None),
            (true, Some("手写（甲）：别题")),
            (false, None),
        ] {
            let book = BookOptions {
                cover,
                title: title.map(str::to_owned),
                ..Default::default()
            };
            let mut plan = BookPlan::new(&session, &book).unwrap();
            let front = plan.page(&mut session, BookPart::Cover, 0).unwrap();
            assert_eq!(
                front.cover.as_ref().map(|c| c.title.as_str()),
                cover.then_some(title.unwrap_or("清溪詩選"))
            );
            for part in [BookPart::Contents, BookPart::Body] {
                let page = plan.page(&mut session, part, 0).unwrap();
                let rail: String = page
                    .decorations
                    .iter()
                    .filter(|g| !g.vermilion)
                    .map(|g| g.text.as_str())
                    .collect();
                let section = if part == BookPart::Contents || half_rail {
                    "目錄"
                } else {
                    "山行：有序"
                };
                assert_eq!(rail, format!("清溪詩選{section}一"));
            }
            assert_eq!(session.document(), &metadata);
        }
    }
}

#[test]
fn slip_edits_are_per_book_and_never_change_the_source_credit() {
    let doc = Document {
        title: "《詩經》（校注本）・豎排 (2)".into(),
        author: "王某".into(),
        blocks: vec![Block::paragraph("關關雎鳩。")],
    };
    let mut session = LayoutSession::new(doc.clone(), Default::default()).unwrap();
    let automatic = automatic_slip(&doc);
    assert_eq!(automatic.title, "詩經");
    let mut options: BookOptions =
        serde_json::from_str(r#"{"scheme":"gold","author":""}"#).unwrap();
    let mut plan = BookPlan::new(&session, &options).unwrap();
    let short = plan.page(&mut session, BookPart::Cover, 0).unwrap();
    let cover = short.cover.unwrap();
    let bounds = (cover.x, cover.y, cover.width, cover.height);
    assert_eq!(bounds, (54.0, 56.0, 95.0, 472.0));
    let title = short.page.unwrap().glyphs;
    assert_eq!(title.len(), 2);
    assert_eq!((title[0].x, title[0].font_size), (101.5, 55.0));
    assert!(title[0].y > 79.0 && title[0].advance > title[1].advance);
    assert_eq!(title[1].y, title[0].y + title[0].advance);
    assert!(title[1].y + title[1].advance < cover.y + cover.height / 2.0);
    assert!(cover.author.is_empty());
    assert_eq!(cover.rgb, 0x222529);
    assert_eq!(short.links[0].part, BookPart::Contents);

    options.author = None;
    options.title = Some("詩經".into());
    let mut plan = BookPlan::new(&session, &options).unwrap();
    let signed = plan.page(&mut session, BookPart::Cover, 0).unwrap();
    let cover = signed.cover.unwrap();
    assert_eq!((cover.x, cover.y, cover.width, cover.height), bounds);
    let glyphs = signed.page.unwrap().glyphs;
    assert_eq!(glyphs[..title.len()], title);
    assert_eq!(glyphs[title.len()].text, "王");
    assert!(glyphs[title.len()].y > title[1].y + title[1].advance);

    options.rgb = Some(0x13413c);
    options.title = Some("詩選𠀀\u{e0100}春夏秋冬".repeat(5));
    let mut plan = BookPlan::new(&session, &options).unwrap();
    let long = plan.page(&mut session, BookPart::Cover, 0).unwrap();
    let json = serde_json::to_value(&long).unwrap();
    assert_eq!(json["part"], "cover");
    assert_eq!(json["cover"]["paper"], 0xffffff);
    assert_eq!(json["cover"]["author"], "王某");
    let cover = long.cover.unwrap();
    assert_eq!((cover.x, cover.y, cover.width, cover.height), bounds);
    let glyphs = long.page.unwrap().glyphs;
    assert!(glyphs.iter().any(|g| g.column > 0));
    assert!(glyphs.iter().any(|g| g.text == "𠀀\u{e0100}"));
    assert!(glyphs.iter().all(|g| g.y + g.advance <= 504.001 && !g.wood));
    assert_eq!(session.progress().ready_pages, 0);
    assert_eq!(session.document(), &doc);
    options.rgb = Some(0x1000000);
    assert!(BookPlan::new(&session, &options).is_err());
}

#[test]
fn short_slip_spacing_tapers_without_splitting_clusters_or_crowding_the_credit() {
    let mut session = session();
    let mut slip = |title: &str, author: &str| {
        let book = BookOptions {
            title: Some(title.into()),
            author: Some(author.into()),
            ..Default::default()
        };
        BookPlan::new(&session, &book)
            .unwrap()
            .page(&mut session, BookPart::Cover, 0)
            .unwrap()
            .page
            .unwrap()
            .glyphs
    };
    let ordinary = slip("山", "")[0].advance;
    let pitches = (2..=7)
        .map(|n| slip(&"山".repeat(n), "")[0].advance)
        .collect::<Vec<_>>();
    assert!(pitches.windows(2).all(|w| w[0] > w[1]));
    assert_eq!(*pitches.last().unwrap(), ordinary);
    let pair = slip("𠀀\u{e0100}山", "");
    assert_eq!(pair.len(), 2);
    assert_eq!(pair[0].advance, pitches[0]);
    let punctuated = slip("山·水", "");
    assert_eq!(punctuated[0].advance, ordinary);
    assert!(punctuated[1].advance < ordinary);

    let crowded = slip("江南風物志", "溪上人校訂");
    let end = crowded[4].y + crowded[4].advance;
    assert!(end + 34.0 <= crowded[5].y + 0.001);
    assert_eq!(crowded[0].advance, crowded[4].advance);
    assert_eq!(&crowded[5..], &slip("山居", "溪上人校訂")[2..]);
}

#[test]
fn folded_rail_pairs_index_and_body_without_moving_body_anchors() {
    let doc = Document {
        title: "長目錄".into(),
        blocks: (0..25)
            .flat_map(|_| [Block::heading(1, "同名"), Block::paragraph("正文。")])
            .collect(),
        ..Default::default()
    };
    let mut session = LayoutSession::new(
        doc,
        LayoutOptions {
            half_rail: true,
            ..Default::default()
        },
    )
    .unwrap();
    let original = session.page(0).unwrap();
    for cover in [false, true] {
        let mut plan = BookPlan::new(
            &session,
            &BookOptions {
                cover,
                ..Default::default()
            },
        )
        .unwrap();
        let body = plan.page(&mut session, BookPart::Body, 0).unwrap();
        assert!(body.verso);
        let page = body.page.unwrap();
        assert_eq!(page.index, 0);
        assert_eq!(page.glyphs[0].x, 506.75);
        for (g, before) in page.glyphs.iter().zip(&original.glyphs) {
            assert_eq!(
                (g.source, g.y, g.advance),
                (before.source, before.y, before.advance)
            );
        }
        let toc = plan.page(&mut session, BookPart::Contents, 2).unwrap();
        assert_eq!(toc.progress.total_pages, Some(3));
        assert!(!toc.verso);
        let rail = |glyphs: &[moye_model::Glyph]| {
            glyphs
                .iter()
                .filter(|g| !g.vermilion)
                .map(|g| g.text.as_str())
                .collect::<String>()
        };
        assert_eq!(rail(&body.decorations), "長目錄目錄二");
        assert_eq!(rail(&toc.decorations), rail(&body.decorations));
        let jumps: Vec<_> = toc
            .links
            .iter()
            .filter(|l| l.part == BookPart::Body)
            .map(|l| l.index)
            .collect();
        assert_eq!(jumps, [21, 22, 23, 24]);
        let labels: String = toc
            .decorations
            .iter()
            .filter(|g| g.vermilion)
            .map(|g| g.text.as_str())
            .collect();
        assert_eq!(labels, "二十二二十三二十四二十五");
        let last = plan.page(&mut session, BookPart::Body, 24).unwrap();
        assert_eq!(
            last.links.iter().map(|l| l.index).collect::<Vec<_>>(),
            [0, 2]
        );
        assert!(last
            .links
            .iter()
            .all(|l| l.part == BookPart::Contents && l.x == 527.25));
        assert_eq!(session.page(0).unwrap(), original);
    }
}

#[test]
fn even_contents_keep_the_original_side_and_subheadings_do_not_replace_the_rail() {
    let doc = Document {
        title: "選集".into(),
        blocks: std::iter::once(Block::heading(1, "卷一"))
            .chain((0..11).map(|_| Block::heading(2, "小題")))
            .collect(),
        ..Default::default()
    };
    let mut session = LayoutSession::new(
        doc,
        LayoutOptions {
            half_rail: true,
            ..Default::default()
        },
    )
    .unwrap();
    let mut plan = BookPlan::new(&session, &BookOptions::default()).unwrap();
    let first = plan.page(&mut session, BookPart::Body, 0).unwrap();
    assert!(!first.verso);
    assert_eq!(first.page, session.page(0));
    let second = plan.page(&mut session, BookPart::Body, 1).unwrap();
    let rail: String = second.decorations.iter().map(|g| g.text.as_str()).collect();
    assert_eq!(rail, "選集卷一二");
    assert!(second.verso);
    assert_eq!(second.links[1].index, 1);
}

#[test]
fn body_rail_uses_the_rectos_work_and_first_layer_not_its_first_seal() {
    let doc = Document {
        title: "選本".into(),
        blocks: vec![
            Block::heading(1, "詞"),
            Block::heading(2, "試調"),
            Block::paragraph("林小山"),
            Block::paragraph("湖上春風早。"),
            Block::paragraph("集評：末句佳。"),
            Block::heading(1, "詩"),
            Block::heading(2, "溪行[1]【有序】"),
            Block::paragraph("題序：春日過溪。"),
            Block::paragraph("月出照溪橋。"),
            Block::paragraph("[1]舊題。"),
            Block::heading(1, "雜記"),
            Block::paragraph("別篇。".repeat(500)),
        ],
        ..Default::default()
    };
    let mut session =
        LayoutSession::new_with_chapter_flow(doc.clone(), Default::default(), true).unwrap();
    let outline = session.outline();
    assert_eq!(outline[1].title, "試調·林小山");
    let options = BookOptions {
        title: Some("另題".into()),
        ..Default::default()
    };
    let rail =
        |glyphs: &[moye_model::Glyph]| glyphs.iter().map(|g| g.text.as_str()).collect::<String>();
    let mut plan = BookPlan::new(&session, &options).unwrap();
    let first = plan.page(&mut session, BookPart::Body, 0).unwrap();
    assert_eq!(rail(&first.decorations), "選本試調詞作一");
    assert_eq!(first.page, session.page(0));
    let second = plan.page(&mut session, BookPart::Body, 1).unwrap();
    assert_eq!(rail(&second.decorations), "選本溪行【有序】題序二");

    session
        .reconfigure(LayoutOptions {
            half_rail: true,
            punctuation: Punctuation::Vermilion,
            ..Default::default()
        })
        .unwrap();
    for cover in [false, true] {
        let mut plan = BookPlan::new(
            &session,
            &BookOptions {
                cover,
                ..options.clone()
            },
        )
        .unwrap();
        let back = plan.page(&mut session, BookPart::Body, 2).unwrap();
        assert!(back.verso);
        let front = plan.page(&mut session, BookPart::Body, 1).unwrap();
        let opening = plan.page(&mut session, BookPart::Body, 0).unwrap();
        assert_eq!(rail(&opening.decorations), "選本目錄一");
        for (view, x) in [(front, 0.0), (back, 550.0)] {
            assert_eq!(rail(&view.decorations), "選本溪行有序題序二");
            let red: Vec<_> = view.decorations.iter().filter(|g| g.vermilion).collect();
            assert_eq!((red[0].x, red[0].y, red[0].font_size), (x, 466.0, 13.0));
            assert_eq!(
                red.iter().map(|g| g.text.as_str()).collect::<String>(),
                "題序"
            );
        }
        assert_eq!(session.progress().ready_pages, 3);
        assert_eq!(session.progress().total_pages, None);
    }
    assert_eq!(session.outline(), outline);
    assert_eq!(session.source_document(), &doc);
}

#[test]
fn printed_contents_and_rail_links_use_real_physical_destinations() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let doc = Document {
        title: "文集".into(),
        author: "林小山".into(),
        blocks: vec![
            Block::heading(1, "湖上"),
            Block::paragraph("溪水。"),
            Block::heading(1, "山中"),
            Block::paragraph("山色。"),
        ],
    };
    let mut session = LayoutSession::new(doc.clone(), Default::default()).unwrap();
    let options = BookOptions {
        title: Some("另題".into()),
        author: Some("新署名".into()),
        ..Default::default()
    };
    let pdf = dir.path().join("成書.pdf");
    let epub = dir.path().join("成書.epub");
    for (path, result) in [
        (
            &pdf,
            export_book_pdf(&mut session, &pdf, dir.path(), &options).unwrap(),
        ),
        (
            &epub,
            export_book_epub(&mut session, &epub, dir.path(), &options).unwrap(),
        ),
    ] {
        assert_eq!((result.pages, result.body_pages), (4, Some(2)));
        assert!(path.is_file());
    }
    let data = fs::read(&pdf).unwrap();
    let text = String::from_utf8_lossy(&data);
    assert_eq!(text.matches("/Subtype /Link").count(), 9);
    let mut archive = ZipArchive::new(fs::File::open(&epub).unwrap()).unwrap();
    let mut part = |name: &str| {
        let mut xml = String::new();
        archive
            .by_name(name)
            .unwrap()
            .read_to_string(&mut xml)
            .unwrap();
        xml
    };
    let nav = part("nav.xhtml");
    let nav = roxmltree::Document::parse(&nav).unwrap();
    let entries = nav
        .descendants()
        .filter(|n| n.tag_name().name() == "a")
        .map(|n| (n.text().unwrap(), n.attribute("href").unwrap()))
        .collect::<Vec<_>>();
    assert_eq!(
        entries,
        [
            ("封面", "p1.xhtml"),
            ("目錄", "p2.xhtml"),
            ("湖上", "p3.xhtml#b0"),
            ("山中", "p4.xhtml#b2")
        ]
    );
    for (file, expected) in [
        ("p1.xhtml", &[2][..]),
        ("p2.xhtml", &[3, 4, 2, 2]),
        ("p3.xhtml", &[2, 2]),
        ("p4.xhtml", &[2, 2]),
    ] {
        let xml = part(file);
        let dom = roxmltree::Document::parse(&xml).unwrap();
        let links: Vec<_> = dom
            .descendants()
            .filter(|n| n.tag_name().name() == "a")
            .map(|n| {
                n.attribute(("http://www.w3.org/1999/xlink", "href"))
                    .unwrap()
            })
            .collect();
        assert_eq!(
            links,
            expected
                .iter()
                .map(|i| format!("p{i}.xhtml"))
                .collect::<Vec<_>>()
        );
    }
    let recovered = import_file(&epub).unwrap();
    assert_eq!(recovered.document, doc);
    assert!(recovered.warnings.is_empty());
    assert!(matches!(
        export_book_pdf(&mut session, &pdf, dir.path(), &options),
        Err(ExportError::AlreadyExists)
    ));
    assert_eq!(fs::read(&pdf).unwrap(), data);
}

fn epub_part(path: &Path, part: &str) -> String {
    let mut zip = ZipArchive::new(fs::File::open(path).unwrap()).unwrap();
    let mut xml = String::new();
    zip.by_name(part).unwrap().read_to_string(&mut xml).unwrap();
    xml
}

fn html_page(html: &str, n: usize) -> String {
    let tag = format!(r#"<script id="leaf{n}" type="application/zlib">"#);
    let encoded = html
        .split_once(&tag)
        .unwrap()
        .1
        .split_once("</script>")
        .unwrap()
        .0;
    let compressed = STANDARD.decode(encoded).unwrap();
    let mut svg = String::new();
    ZlibDecoder::new(compressed.as_slice())
        .read_to_string(&mut svg)
        .unwrap();
    svg
}

#[test]
fn names_and_title_waves_are_body_ink_not_contents_or_extra_text() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let doc = Document {
        title: "山中".into(),
        blocks: vec![Block::heading(1, "山行"), Block::paragraph("與王維同遊。")],
        ..Default::default()
    };
    let mut layout = LayoutSession::new(
        doc.clone(),
        LayoutOptions {
            top_margin: 90,
            bottom_margin: 70,
            single_frame: true,
            hide_fishtails: true,
            title_wave: true,
            ..Default::default()
        },
    )
    .unwrap();
    layout
        .set_name(
            moye_model::SourceRange {
                block: 1,
                start: 3,
                end: 9,
            },
            true,
        )
        .unwrap();
    let book = BookOptions::default();
    let mut plan = BookPlan::new(&layout, &book).unwrap();
    let body = plan
        .page(&mut layout, BookPart::Body, 0)
        .unwrap()
        .page
        .unwrap();
    let name = body.glyphs.iter().find(|g| g.name_line).unwrap();
    let x = name.x - name.font_size * 0.53;
    let pdf = dir.path().join("新刊.pdf");
    export_book_pdf(&mut layout, &pdf, dir.path(), &book).unwrap();
    assert_eq!(edition(&pdf).body_start(), 2);
    let paths = streams(&fs::read(pdf).unwrap())
        .filter_map(|s| String::from_utf8(s).ok())
        .collect::<String>();
    assert!(paths.contains(&format!("{x} {} m", body.height - name.y)));
    assert!(paths.contains("26.5 697 m"));
    let epub = dir.path().join("新刊.epub");
    export_book_epub(&mut layout, &epub, dir.path(), &book).unwrap();
    assert_eq!(import_file(&epub).unwrap().document, doc);
    let html = dir.path().join("新刊.html");
    export_book_html(&mut layout, &html, dir.path(), &book).unwrap();
    let html = fs::read_to_string(html).unwrap();
    for page in [epub_part(&epub, "p3.xhtml"), html_page(&html, 3)] {
        assert!(page.contains("M26.5 81 L523.5 81"));
        assert!(!page.contains("<polygon"));
        assert_eq!(page.matches("stroke=\"#696969\"").count(), 4);
        assert!(page.contains(&format!("M{x} {} L{x} {}", name.y, name.y + name.advance)));
    }
    for page in [epub_part(&epub, "p2.xhtml"), html_page(&html, 2)] {
        assert!(page.contains("M26.5 56 L523.5 56"));
        assert!(!page.contains("stroke=\"#696969\""));
    }
}

#[test]
fn contents_and_body_share_paper_without_changing_the_cover_or_navigation() {
    for name in ["bamboo", "qingshan", "sajin", "xuetao", "songhua"] {
        check_shared_paper(name);
    }
}

#[test]
fn legacy_paper_names_migrate_without_recoloring_the_cover() {
    for (old, current) in [("celadon", "qingshan"), ("hemp", "sajin")] {
        let book: BookOptions = serde_json::from_value(serde_json::json!({
            "paper": old, "scheme": "celadon"
        }))
        .unwrap();
        let saved = serde_json::to_value(book).unwrap();
        assert_eq!(saved["paper"], current);
        assert_eq!(saved["scheme"], "celadon");
    }
}

fn check_shared_paper(name: &str) {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let doc = Document {
        title: "山中".into(),
        blocks: vec![
            Block::heading(1, "秋日"),
            Block::paragraph(format!("山[1]。{}", "清風滿林。".repeat(100))),
            Block::paragraph("[1]山名。"),
        ],
        ..Default::default()
    };
    let mut layout = LayoutSession::new(
        doc,
        LayoutOptions {
            traditional: true,
            half_rail: true,
            ..Default::default()
        },
    )
    .unwrap();
    let mut plain = BookPlan::new(&layout, &BookOptions::default()).unwrap();
    let book: BookOptions = serde_json::from_value(serde_json::json!({"paper": name})).unwrap();
    let mut printed = BookPlan::new(&layout, &book).unwrap();
    for part in [BookPart::Cover, BookPart::Contents, BookPart::Body] {
        let a = plain.page(&mut layout, part, 0).unwrap();
        let b = printed.page(&mut layout, part, 0).unwrap();
        assert_eq!(a.page, b.page);
        assert_eq!(a.links, b.links);
        assert_eq!(a.decorations, b.decorations);
        assert!(a.paper.is_none());
        assert_eq!(b.paper.is_none(), part == BookPart::Cover);
    }
    let papers = Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../resources/papers");
    let jpg = fs::read(papers.join(format!("{name}.jpg"))).unwrap();
    let pdf = dir.path().join("book.pdf");
    let result = export_book_pdf(&mut layout, &pdf, dir.path(), &book).unwrap();
    assert!(result.pages > 4);
    let verified = edition(&pdf);
    assert_eq!(verified.body_start(), 2);
    let mut bytes = fs::read(&pdf).unwrap();
    let offset = bytes.windows(16).position(|b| b == &jpg[..16]).unwrap();
    assert_eq!(&bytes[offset..offset + jpg.len()], jpg);
    assert_eq!(bytes.windows(10).filter(|s| *s == b"/DCTDecode").count(), 1);
    bytes[offset + jpg.len() / 2] ^= 1;
    fs::write(&pdf, bytes).unwrap();
    assert!(open_file(&pdf, true).is_err());

    let epub = dir.path().join("book.epub");
    export_book_epub(&mut layout, &epub, dir.path(), &book).unwrap();
    let restored = import_file(&epub).unwrap();
    assert_eq!(restored.document, *layout.document());
    assert!(restored.s2t_applied);
    assert!(restored.warnings.is_empty());
    assert_eq!(epub_part(&epub, "book.opf").matches("paper.jpg").count(), 1);
    let mut zip = ZipArchive::new(fs::File::open(&epub).unwrap()).unwrap();
    let mut image = Vec::new();
    zip.by_name("paper.jpg")
        .unwrap()
        .read_to_end(&mut image)
        .unwrap();
    assert_eq!(image, jpg);
    let html = dir.path().join("book.html");
    export_book_html(&mut layout, &html, dir.path(), &book).unwrap();
    let html = fs::read_to_string(html).unwrap();
    assert_eq!(html.matches("data:image/jpeg;base64,").count(), 1);
    assert!(html.contains(&STANDARD.encode(&jpg)));
    for n in 1..=result.pages {
        let xml = epub_part(&epub, &format!("p{n}.xhtml"));
        assert_eq!(xml.contains("paper.jpg"), n > 1);
        assert_eq!(html_page(&html, n).contains("data-paper"), n > 1);
    }
}

#[test]
fn html_keeps_fonts_and_svg_local_and_escapes_book_and_navigation_text() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let label = "</title><script>例</script>&";
    let doc = Document {
        title: label.into(),
        author: "\"/><img>".into(),
        blocks: vec![
            Block::heading(1, label),
            Block::paragraph("初，晴【舊注】。"),
            Block::paragraph("春風。".repeat(100)),
        ],
    };
    let mut session = LayoutSession::new(
        doc,
        LayoutOptions {
            half_rail: true,
            punctuation: Punctuation::Vermilion,
            ..Default::default()
        },
    )
    .unwrap();
    let book = BookOptions {
        title: Some("別題".into()),
        author: Some(String::new()),
        ..Default::default()
    };
    let path = dir.path().join("選讀.html");
    let result = export_book_html(&mut session, &path, dir.path(), &book).unwrap();
    let html = fs::read_to_string(path).unwrap();
    assert!(result.pages > 3);
    assert_eq!(result.body_pages, Some(result.pages - 2));
    assert!(!html.contains(label) && !html.contains("<img>"));
    assert!(html.contains("<title>&lt;/title&gt;&lt;script&gt;例&lt;/script&gt;&amp;</title>"));
    let nav = html
        .split_once(r#"<nav aria-label="书签">"#)
        .unwrap()
        .1
        .split_once("</nav>")
        .unwrap()
        .0;
    let toc = roxmltree::Document::parse(nav).unwrap();
    let last = toc.descendants().rfind(|n| n.has_tag_name("a")).unwrap();
    assert_eq!(last.attribute("href"), Some("#p3-b0"));
    assert_eq!(last.first_element_child().unwrap().text(), Some(label));

    let data = html
        .split_once("font-family:InkWood;src:url(data:font/ttf;base64,")
        .unwrap()
        .1;
    let font = STANDARD.decode(data.split_once(')').unwrap().0).unwrap();
    assert!(FontRef::new(&font).unwrap().charmap().map('，').is_some());
    let cover = html_page(&html, 1);
    let slip = roxmltree::Document::parse(&cover).unwrap();
    let title: String = slip
        .descendants()
        .filter(|n| n.has_tag_name("text"))
        .filter_map(|n| n.text())
        .collect();
    assert_eq!(title, "別題");
    assert!(cover.contains(r##"xlink:href="#p2""##));
    assert!(html_page(&html, 2).contains(r##"xlink:href="#p3""##));

    let mut plan = BookPlan::new(&session, &book).unwrap();
    for n in 3..=result.pages {
        let svg = html_page(&html, n);
        let dom = roxmltree::Document::parse(&svg).unwrap();
        let page = plan
            .page(&mut session, BookPart::Body, n - 3)
            .unwrap()
            .page
            .unwrap();
        let letters = dom
            .descendants()
            .filter(|node| node.has_tag_name("g") && node.attribute("class") == Some("moye-block"))
            .flat_map(|group| {
                assert!(group
                    .attribute("id")
                    .unwrap()
                    .starts_with(&format!("p{n}-b")));
                group.children().filter(|node| node.has_tag_name("text"))
            })
            .collect::<Vec<_>>();
        assert_eq!(letters.len(), page.glyphs.len());
        for (letter, glyph) in letters.iter().zip(&page.glyphs) {
            assert_eq!(letter.text(), Some(glyph.text.as_str()));
            assert_eq!(
                letter.attribute("transform").unwrap(),
                format!("translate({} {}) rotate(90)", glyph.x, glyph.y)
            );
            assert_eq!(letter.attribute("fill") == Some("#b83224"), glyph.vermilion);
        }
    }
}

#[test]
fn numbered_collections_split_after_twenty_two_printed_entries() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    for articles in [20, 21] {
        let mut blocks = vec![Block::heading(1, "溪上")];
        for i in 1..=articles {
            if i == 12 {
                blocks.push(Block::heading(1, "橋南"));
            }
            blocks.push(Block::heading(2, format!("第{i}篇")));
            if i == 1 {
                blocks.push(Block::paragraph("微雨[1]。"));
                blocks.push(Block::paragraph("[1]舊作晴。"));
            } else {
                blocks.push(Block::paragraph("溪水清。"));
            }
        }
        let mut session = LayoutSession::new_with_chapter_flow(
            Document {
                blocks,
                ..Default::default()
            },
            LayoutOptions::default(),
            true,
        )
        .unwrap();
        let options = BookOptions::default();
        let mut plan = BookPlan::new(&session, &options).unwrap();
        let grouped = articles == 21;
        let columns: &[usize] = if grouped {
            &[2, 11, 1, 11]
        } else {
            &[10, 11, 1]
        };
        for (i, &count) in columns.iter().enumerate() {
            let cold = plan
                .preview(&mut session, BookPart::Contents, i, true)
                .unwrap();
            let pending = cold.pending_links.unwrap();
            assert_eq!(pending.len(), count);
            if grouped && i == 0 {
                assert_eq!(
                    cold.page
                        .unwrap()
                        .glyphs
                        .iter()
                        .filter(|g| g.source.start == 0)
                        .map(|g| g.source.block)
                        .collect::<Vec<_>>(),
                    [0, 1, 13]
                );
                for (n, (index, block)) in [(1, 0), (3, 24)].into_iter().enumerate() {
                    let top = cold.links[n];
                    let bottom = pending[n];
                    assert_eq!((top.part, top.index), (BookPart::Contents, index));
                    assert_eq!((top.y, top.height), (56., 530.));
                    assert_eq!((bottom.y, bottom.height), (586., 136.));
                    assert_eq!((top.x, top.width), (bottom.x, bottom.width));
                    assert_eq!(bottom.target, SourcePosition { block, byte: 0 });
                }
            } else {
                assert!(pending.iter().all(|a| (a.y, a.height) == (56., 666.)));
            }
        }
        assert_eq!(session.progress().ready_pages, 0);
        let backs = if grouped {
            [1, 1, 2, 3, 3]
        } else {
            [0, 0, 1, 1, 2]
        };
        for (i, back) in backs.into_iter().enumerate() {
            let page = plan.page(&mut session, BookPart::Body, i).unwrap();
            assert_eq!(page.links[1].index, back);
        }
        let path = dir.path().join(format!("{articles}.epub"));
        let result = export_book_epub(&mut session, &path, dir.path(), &options).unwrap();
        assert_eq!(
            (result.pages, result.body_pages),
            (6 + columns.len(), Some(5))
        );
        let pdf = path.with_extension("pdf");
        export_book_pdf(&mut session, &pdf, dir.path(), &options).unwrap();
        let book = edition(&pdf);
        assert_eq!(book.body_start(), 1 + columns.len());
        assert_eq!(book.outline().len(), articles + 3);
        assert_eq!(
            book.outline().iter().filter(|e| e.is_printed()).count(),
            articles + 2
        );
        for (page, back) in book.links()[book.body_start()..].iter().zip(backs) {
            assert_eq!(page.last().unwrap().target, 1 + back);
        }
        if grouped {
            assert_eq!(
                book.links()[1].iter().map(|l| l.target).collect::<Vec<_>>(),
                [2, 5, 4, 8, 1, 1]
            );
            let text = epub_part(&path, "p2.xhtml");
            let xml = roxmltree::Document::parse(&text).unwrap();
            let destinations = xml
                .descendants()
                .filter(|n| n.has_tag_name("a"))
                .map(|n| {
                    n.attribute(("http://www.w3.org/1999/xlink", "href"))
                        .unwrap()
                })
                .collect::<Vec<_>>();
            assert_eq!(
                destinations,
                ["p3.xhtml", "p6.xhtml", "p5.xhtml", "p9.xhtml", "p2.xhtml", "p2.xhtml"]
            );
        }
    }
}

#[test]
fn editorial_bookmarks_distinguish_shared_columns_and_bytes_without_adding_seal_text() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let prefix = "題序：故園𠀀。";
    let doc = Document {
        title: "春雨".into(),
        blocks: vec![
            Block::heading(1, "詞"),
            Block::heading(2, "試調[1]"),
            Block::paragraph(format!("{prefix}[1]詞調。")),
        ],
        ..Default::default()
    };
    for columns in [1, 11] {
        let options = LayoutOptions {
            columns,
            half_rail: true,
            ..Default::default()
        };
        let mut session = LayoutSession::new_with_chapter_flow(doc.clone(), options, true).unwrap();
        let book = BookOptions::default();
        let mut plan = BookPlan::new(&session, &book).unwrap();
        let pdf = dir.path().join(format!("{columns}.pdf"));
        let epub = dir.path().join(format!("{columns}.epub"));
        let html = dir.path().join(format!("{columns}.html"));
        let result = export_book_epub(&mut session, &epub, dir.path(), &book).unwrap();
        let front = result.pages - result.body_pages.unwrap();
        export_book_pdf(&mut session, &pdf, dir.path(), &book).unwrap();
        export_book_html(&mut session, &html, dir.path(), &book).unwrap();
        let html = fs::read_to_string(html).unwrap();
        let reopened = edition(&pdf);
        assert_eq!(reopened.body_start(), front);
        assert_eq!(reopened.outline().len(), 4);
        assert!(reopened.outline()[2..].iter().all(|e| !e.is_printed()));
        let data = fs::read(pdf).unwrap();
        let raw = String::from_utf8_lossy(&data);
        let nav = epub_part(&epub, "nav.xhtml");
        let nav = roxmltree::Document::parse(&nav).unwrap();
        let entries: Vec<_> = nav
            .descendants()
            .filter(|n| n.has_tag_name("a"))
            .skip(2)
            .collect();
        assert_eq!(entries.len(), 4);
        for (entry, (block, byte, level, label)) in entries.iter().zip([
            (0, 0, 1, "詞"),
            (1, 0, 2, "試調"),
            (2, 0, 3, "題序"),
            (2, prefix.len(), 3, "注釋"),
        ]) {
            let index = session.locate(SourcePosition { block, byte }).unwrap();
            let page = plan
                .page(&mut session, BookPart::Body, index)
                .unwrap()
                .page
                .unwrap();
            let g = page
                .glyphs
                .iter()
                .find(|g| (g.source.block, g.source.start) == (block, byte))
                .unwrap();
            assert!(raw.contains(&format!("/XYZ {} {} ", g.x, page.height - g.y)));
            assert_eq!(entry.text(), Some(label));
            assert_eq!(
                entry.ancestors().filter(|n| n.has_tag_name("li")).count(),
                level
            );
            let (file, id) = entry.attribute("href").unwrap().split_once('#').unwrap();
            let n = front + index + 1;
            assert_eq!(file, format!("p{n}.xhtml"));
            let anchor = format!("p{n}-{id}");
            assert!(html.contains(&format!(r##"href="#{anchor}"><span>{label}</span>"##)));
            assert_eq!(
                html_page(&html, n)
                    .matches(&format!(r#"id="{anchor}""#))
                    .count(),
                1
            );
            let xml = epub_part(&epub, file);
            let dom = roxmltree::Document::parse(&xml).unwrap();
            let mut hits = dom.descendants().filter(|n| n.attribute("id") == Some(id));
            let target = hits.next().unwrap();
            assert!(hits.next().is_none());
            if byte != 0 {
                assert_eq!(target.text(), Some("["));
                assert_eq!(
                    target.attribute("transform").unwrap(),
                    format!("translate({} {}) rotate(90)", g.x, g.y)
                );
                let stamp = session.stamps(&page).pop().unwrap();
                let seal = dom
                    .descendants()
                    .rfind(|n| n.attribute("class") == Some("moye-decoration moye-stamp"))
                    .unwrap();
                let frame = seal.children().find(|n| n.has_tag_name("rect")).unwrap();
                assert_eq!(
                    frame.attribute("x").unwrap().parse::<f32>().unwrap(),
                    stamp.x
                );
                assert_eq!(
                    seal.children().filter(|n| n.has_tag_name("path")).count(),
                    2
                );
                assert!(!seal.descendants().any(|n| n.has_tag_name("text")));
            }
        }
        let paths = streams(&data)
            .filter_map(|s| String::from_utf8(s).ok())
            .collect::<String>();
        assert!(paths.contains("/Artifact BMC"));
        for section in paths.split("/Artifact BMC").skip(1) {
            assert!(!section.split_once("EMC").unwrap().0.contains(" Tj"));
        }
        let recovered = import_file(&epub).unwrap();
        assert_eq!(recovered.document, doc);
        assert!(recovered.warnings.is_empty());
        session
            .reconfigure(LayoutOptions {
                smart: false,
                ..options
            })
            .unwrap();
        let plain = dir.path().join(format!("raw-{columns}.epub"));
        export_epub(&mut session, &plain, dir.path()).unwrap();
        let nav = epub_part(&plain, "nav.xhtml");
        assert!(nav.contains("試調[1]"));
        assert!(!nav.contains("注釋"));
        assert_eq!(import_file(&plain).unwrap().document, doc);
    }
}

fn note_anchors(path: &Path, page: usize) -> Vec<(String, String, [f32; 4])> {
    let xml = epub_part(path, &format!("p{page}.xhtml"));
    let dom = roxmltree::Document::parse(&xml).unwrap();
    dom.descendants()
        .filter(|n| n.tag_name().name() == "a" && n.has_attribute("id"))
        .map(|n| {
            let id = n.attribute("id").unwrap();
            let href = n
                .attribute(("http://www.w3.org/1999/xlink", "href"))
                .unwrap();
            let rect = n
                .children()
                .find(|c| c.tag_name().name() == "rect")
                .unwrap();
            let bounds =
                ["x", "y", "width", "height"].map(|k| rect.attribute(k).unwrap().parse().unwrap());
            (id.into(), href.into(), bounds)
        })
        .collect()
}

#[test]
fn linked_epub_correction_keeps_both_cross_volume_pairs_and_the_original_file() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let src = dir.path().join("元集.epub");
    let mut archive = zip::ZipWriter::new(fs::File::create(&src).unwrap());
    for (path, body) in [
        (
            "META-INF/container.xml",
            r#"<container><rootfiles><rootfile full-path="book.opf"/></rootfiles></container>"#,
        ),
        (
            "book.opf",
            r#"<package><manifest><item id="a" href="a.xhtml"/><item id="b" href="b.xhtml"/></manifest><spine><itemref idref="a"/><itemref idref="b"/></spine></package>"#,
        ),
        (
            "a.xhtml",
            r#"<html><body><h1>卷一</h1><p>元稹<a id="r1" href="b.xhtml#n1"><sup>[1]</sup></a>。</p><h1>卷二</h1><p>元稹<a id="r2" href="b.xhtml#n2"><sup>[1]</sup></a>。</p></body></html>"#,
        ),
        (
            "b.xhtml",
            r#"<html><body><h1>卷三</h1><p class="note"><a id="n2" href="a.xhtml#r2">[1]</a>乙注。</p><p class="note"><a id="n1" href="a.xhtml#r1">[1]</a>甲注。</p></body></html>"#,
        ),
    ] {
        archive
            .start_file(path, zip::write::SimpleFileOptions::default())
            .unwrap();
        archive.write_all(body.as_bytes()).unwrap();
    }
    archive.finish().unwrap();
    let raw = fs::read(&src).unwrap();
    let input = import_file(&src).unwrap();
    assert_eq!(input.note_anchors.len(), 4);
    let mut session = LayoutSession::new_imported_with_notes(
        input.document,
        LayoutOptions::default(),
        true,
        input.copyright_ranges,
        input.s2t_applied,
        input.note_anchors,
    )
    .unwrap();
    let original = session.document().clone();
    let at = |block| moye_model::SourceRange {
        block,
        start: 0,
        end: 6,
    };
    session.mark_name(at(1), "元稹", true).unwrap();
    session.replace(at(3), "元稹", "元微之").unwrap();
    assert_eq!(session.note_pairs(), 2);
    assert_eq!(session.document().blocks[1].text, "元稹[1]。");
    assert_eq!(session.document().blocks[3].text, "元微之[1]。");
    for (page, byte, target) in [(0, 6, 6), (1, 9, 5)] {
        let leaf = session.page(page).unwrap();
        let link = session.note_links(&leaf)[0];
        assert_eq!((link.source.start, link.target.block), (byte, target));
        assert_eq!(
            leaf.glyphs.iter().filter(|g| g.name_line).count(),
            if page == 0 { 2 } else { 0 }
        );
    }
    let out = dir.path().join("校本.epub");
    let pdf = dir.path().join("校本.pdf");
    export_book_epub(&mut session, &out, dir.path(), &BookOptions::default()).unwrap();
    export_book_pdf(&mut session, &pdf, dir.path(), &BookOptions::default()).unwrap();
    assert_eq!(edition(&pdf).body_start(), 2);
    assert_eq!(import_file(&out).unwrap().document, *session.document());
    let targets = note_anchors(&out, 5);
    assert_eq!(targets.len(), 2);
    for (p, peer) in [(3, 1), (4, 0)] {
        let link = &note_anchors(&out, p)[0];
        assert_eq!(link.1, format!("p5.xhtml#{}", targets[peer].0));
        assert_eq!(targets[peer].1, format!("p{p}.xhtml#{}", link.0));
    }
    session.undo().unwrap();
    assert_eq!(session.document(), &original);
    assert_eq!(session.note_pairs(), 2);
    assert_eq!(fs::read(src).unwrap(), raw);
}

#[test]
fn same_page_notes_distinguish_repeated_numbers_and_offsets_within_one_block() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let doc = Document {
        title: "詞".into(),
        blocks: vec![
            Block::heading(1, "詞"),
            Block::heading(2, "試調[1]"),
            Block::paragraph("春風早[2]。"),
            Block::paragraph("[1]詞調。[2]春風。"),
            Block::heading(2, "新調[1]"),
            Block::paragraph("[1]又名。"),
            Block::paragraph("孤號[4]。另見[3]，又見[3]。"),
        ],
        ..Default::default()
    };
    let mut session = LayoutSession::new(
        doc.clone(),
        LayoutOptions {
            half_rail: true,
            punctuation: Punctuation::Vermilion,
            ..Default::default()
        },
    )
    .unwrap();
    let book = BookOptions::default();
    let mut plan = BookPlan::new(&session, &book).unwrap();
    let page = plan
        .page(&mut session, BookPart::Body, 0)
        .unwrap()
        .page
        .unwrap();
    let notes = session.note_links(&page);
    assert_eq!(notes.len(), 6);
    let pdf = dir.path().join("注.pdf");
    let epub = dir.path().join("注.epub");
    export_book_pdf(&mut session, &pdf, dir.path(), &book).unwrap();
    export_book_epub(&mut session, &epub, dir.path(), &book).unwrap();
    assert_eq!(edition(&pdf).links()[2].len(), notes.len() + 2);
    let data = fs::read(pdf).unwrap();
    let raw = String::from_utf8_lossy(&data);
    assert_eq!(raw.matches("/XYZ ").count(), 6);
    assert!(note_anchors(&epub, 2).is_empty());
    let links = note_anchors(&epub, 3);
    assert_eq!(links.len(), 6);
    for (i, peer) in [2, 3, 0, 1, 5, 4].into_iter().enumerate() {
        let hit = notes[i];
        let (id, href, bounds) = &links[i];
        assert_eq!(links.iter().filter(|l| l.0 == *id).count(), 1);
        assert_eq!(*bounds, [hit.x, hit.y, hit.width, hit.height]);
        assert_eq!(href, &format!("p3.xhtml#{}", links[peer].0));
        assert!(raw.contains(&format!("/XYZ {} {} ", hit.x, page.height - hit.y)));
    }
    let restored = import_file(&epub).unwrap();
    assert_eq!(restored.document, doc);
    assert!(restored.warnings.is_empty());
}

#[test]
fn distant_endnotes_respect_front_matter_and_do_not_advance_preview() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let mut doc = Document {
        title: "溪亭".into(),
        blocks: vec![Block::heading(1, "序"), Block::paragraph("事見後注[7]。")],
        ..Default::default()
    };
    doc.blocks
        .extend((0..25).map(|_| Block::paragraph("臨溪有亭。")));
    doc.blocks
        .extend([Block::heading(1, "註釋"), Block::paragraph("[7]舊渡口。")]);
    let mut session = LayoutSession::new_with_chapter_flow(doc, Default::default(), true).unwrap();
    let book = BookOptions {
        cover: false,
        ..Default::default()
    };
    let mut plan = BookPlan::new(&session, &book).unwrap();
    let first = plan
        .page(&mut session, BookPart::Body, 0)
        .unwrap()
        .page
        .unwrap();
    assert_eq!(session.note_links(&first).len(), 1);
    assert_eq!(session.progress().ready_pages, 1);
    for offset in [0, 1] {
        let path = dir.path().join(format!("尾注{offset}.epub"));
        let result = if offset == 0 {
            export_epub(&mut session, &path, dir.path())
        } else {
            export_book_epub(&mut session, &path, dir.path(), &book)
        }
        .unwrap();
        assert_eq!(result.pages, 3 + offset);
        let from = note_anchors(&path, 1 + offset);
        let to = note_anchors(&path, 3 + offset);
        assert_eq!((from.len(), to.len()), (1, 1));
        assert_eq!(from[0].1, format!("p{}.xhtml#{}", 3 + offset, to[0].0));
        assert_eq!(to[0].1, format!("p{}.xhtml#{}", 1 + offset, from[0].0));
        assert_eq!(&import_file(&path).unwrap().document, session.document());
        let path = path.with_extension("html");
        let result = if offset == 0 {
            export_html(&mut session, &path, dir.path())
        } else {
            export_book_html(&mut session, &path, dir.path(), &book)
        }
        .unwrap();
        assert_eq!(result.pages, 3 + offset);
        let html = fs::read_to_string(path).unwrap();
        for (n, peer, note) in [(1, 3, &to[0].0), (3, 1, &from[0].0)] {
            let target = format!("p{}-{note}", peer + offset);
            assert!(html_page(&html, n + offset).contains(&format!(r##"xlink:href="#{target}""##)));
            assert!(html_page(&html, peer + offset).contains(&format!(r#"id="{target}""#)));
        }
    }
    session
        .reconfigure(LayoutOptions {
            smart: false,
            ..session.options()
        })
        .unwrap();
    let path = dir.path().join("原文.epub");
    let result = export_book_epub(&mut session, &path, dir.path(), &book).unwrap();
    assert!((1..=result.pages).all(|page| note_anchors(&path, page).is_empty()));
}

#[test]
fn coverless_untitled_sections_keep_an_editable_body_and_a_book_name_link() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let doc = Document {
        title: "散記".into(),
        blocks: vec![Block::paragraph("風雨。".repeat(120))],
        ..Default::default()
    };
    let mut session = LayoutSession::new(doc.clone(), Default::default()).unwrap();
    let options = BookOptions {
        cover: false,
        ..Default::default()
    };
    let mut plan = BookPlan::new(&session, &options).unwrap();
    assert!(plan
        .page(&mut session, BookPart::Cover, 0)
        .unwrap()
        .page
        .is_none());
    let index = plan.page(&mut session, BookPart::Contents, 0).unwrap();
    assert_eq!(index.links[0].part, BookPart::Body);
    assert_eq!(index.links[0].index, 0);
    let path = dir.path().join("無封面.epub");
    let result = export_book_epub(&mut session, &path, dir.path(), &options).unwrap();
    assert_eq!(result.pages, result.body_pages.unwrap() + 1);
    assert_eq!(import_file(&path).unwrap().document, doc);
    assert!(session.document().outline().is_empty());
    for columns in [1, 16] {
        session
            .reconfigure(LayoutOptions {
                columns,
                font_size: 26.,
                half_rail: true,
                ..Default::default()
            })
            .unwrap();
        let pdf = dir.path().join(format!("散記-{columns}.pdf"));
        export_book_pdf(&mut session, &pdf, dir.path(), &options).unwrap();
        let book = edition(&pdf);
        assert_eq!(book.contents_start(), 0);
        assert_eq!(book.body_start(), if columns == 1 { 2 } else { 1 });
        assert_eq!(
            (book.outline()[0].title.as_str(), book.outline()[0].index),
            ("散記", 0)
        );
        assert_eq!(
            book.links()[book.body_start() - 1][0].target,
            book.body_start()
        );
    }
}

#[test]
fn printed_note_titles_and_an_unmarked_preface_survive_a_wrapped_index() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let doc = Document {
        title: "小集".into(),
        blocks: vec![
            Block::paragraph("無題序文。"),
            Block::heading(1, "溪山".repeat(46)),
            Block::heading(2, "注釋"),
            Block::heading(2, "注釋"),
        ],
        ..Default::default()
    };
    let layout = LayoutOptions {
        columns: 1,
        ..Default::default()
    };
    let mut session = LayoutSession::new(doc, layout).unwrap();
    let path = dir.path().join("小集.pdf");
    export_book_pdf(&mut session, &path, dir.path(), &BookOptions::default()).unwrap();
    let book = edition(&path);
    assert!(book.body_start() > 5);
    assert_eq!(book.outline().len(), 3);
    assert_eq!(book.outline()[0].index, 1);
    assert!(book.outline().iter().all(|entry| entry.is_printed()));
    assert_eq!(book.links()[2][0].target, book.body_start() + 1);
}

#[test]
fn cancellation_and_a_competing_file_are_checked_after_the_last_write() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("校本.pdf");
    let stop = ExportControl::default();
    let result = write_new_file_with_control(&path, &stop, |mut file| {
        file.write_all(b"complete")?;
        assert!(stop.cancel());
        assert!(stop.cancel());
        Ok(())
    });
    assert!(matches!(result, Err(ExportError::Cancelled)));
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);

    let retry = ExportControl::default();
    let result = write_new_file_with_control(&path, &retry, |mut file| {
        file.write_all(b"complete")?;
        fs::write(&path, b"other book")?;
        Ok(())
    });
    assert!(matches!(result, Err(ExportError::AlreadyExists)));
    assert!(!retry.cancel());
    assert_eq!(fs::read(&path).unwrap(), b"other book");
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 1);
}

#[test]
fn refuses_overwrites_and_does_not_publish_broken_fonts() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("原件.pdf");
    let mut session = session();
    fs::write(&path, b"original").unwrap();
    assert!(matches!(
        export_pdf(&mut session, &path, dir.path()),
        Err(ExportError::AlreadyExists)
    ));
    assert_eq!(fs::read(path).unwrap(), b"original");
    let path = dir.path().join("out.pdf");
    assert!(matches!(
        export_pdf(&mut session, &path, dir.path()),
        Err(ExportError::ReadFont { .. })
    ));
    fs::write(dir.path().join("InkLeaf.ttf"), b"not a font").unwrap();
    assert!(matches!(
        export_pdf(&mut session, &path, dir.path()),
        Err(ExportError::InvalidFont(_))
    ));
    assert!(!path.exists());
}

#[test]
fn missing_selected_face_warns_but_broken_selected_face_aborts() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    fs::write(dir.path().join("InkHarborSans.ttf"), b"invalid").unwrap();
    let mut session = session();
    let book = serde_json::from_str(r#"{"face":"ming"}"#).unwrap();
    let epub = dir.path().join("fallback.epub");
    let result = export_book_epub(&mut session, &epub, dir.path(), &book).unwrap();
    assert!(result
        .warnings
        .iter()
        .any(|s| s.contains("InkColumnOne.ttf")));
    assert_eq!(&import_file(&epub).unwrap().document, session.document());
    let book = serde_json::from_str(r#"{"face":"hei"}"#).unwrap();
    let pdf = dir.path().join("broken.pdf");
    assert!(matches!(
        export_book_pdf(&mut session, &pdf, dir.path(), &book),
        Err(ExportError::InvalidFont("InkHarborSans"))
    ));
    assert!(!pdf.exists());
    assert!(serde_json::from_str::<BookOptions>(r#"{"face":"unknown"}"#).is_err());
}

#[test]
fn missing_main_face_characters_use_the_extension_when_available() {
    let dir = tempdir().unwrap();
    fs::write(
        dir.path().join("InkLeaf.ttf"),
        include_bytes!("../../../../tests/fixtures/InkStops.ttf"),
    )
    .unwrap();
    fs::write(
        dir.path().join("InkLeafExt.ttf"),
        include_bytes!("../../../../resources/fonts/InkWood.ttf"),
    )
    .unwrap();
    let mut session = LayoutSession::new(
        Document {
            blocks: vec![Block::paragraph("。！")],
            ..Default::default()
        },
        Default::default(),
    )
    .unwrap();
    let path = dir.path().join("雙字庫.epub");
    let result = export_epub(&mut session, &path, dir.path()).unwrap();
    assert!(result.warnings.is_empty());
    let mut zip = ZipArchive::new(fs::File::open(path).unwrap()).unwrap();
    for (name, ch) in [("InkLeaf.ttf", '。'), ("InkLeafExt.ttf", '！')] {
        let mut font = Vec::new();
        zip.by_name(name).unwrap().read_to_end(&mut font).unwrap();
        assert!(FontRef::new(&font).unwrap().charmap().map(ch).is_some());
    }
}

#[test]
fn fixed_epub_embeds_text_at_layout_coordinates_and_links_to_real_targets() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let path = dir.path().join("詩文.epub");
    let mut session = session();
    let result = export_epub(&mut session, &path, dir.path()).unwrap();
    let bytes = fs::read(&path).unwrap();
    assert_eq!(&bytes[28..30], &[0, 0]); // OCF forbids an extra field on mimetype.
    assert_eq!(&bytes[30..58], b"mimetypeapplication/epub+zip");
    let mut zip = ZipArchive::new(std::io::Cursor::new(bytes)).unwrap();
    assert_eq!(
        zip.by_index(0).unwrap().compression(),
        CompressionMethod::Stored
    );
    let mut font = Vec::new();
    zip.by_name("InkWood.ttf")
        .unwrap()
        .read_to_end(&mut font)
        .unwrap();
    assert!(FontRef::new(&font).unwrap().charmap().map('，').is_some());
    let mut part = |name: &str| {
        let mut s = String::new();
        zip.by_name(name).unwrap().read_to_string(&mut s).unwrap();
        s
    };
    let package = part("book.opf");
    let package = roxmltree::Document::parse(&package).unwrap();
    assert!(package.descendants().any(|n| n.text() == Some("甲<&>乙")));
    assert!(package
        .descendants()
        .any(|n| n.attribute("property") == Some("rendition:layout")
            && n.text() == Some("pre-paginated")));
    let spine = package
        .descendants()
        .find(|n| n.tag_name().name() == "spine")
        .unwrap();
    assert_eq!(spine.attribute("page-progression-direction"), Some("rtl"));
    assert_eq!(
        spine.children().filter(|n| n.is_element()).count(),
        result.pages
    );
    for page in session.pages() {
        let data = part(&format!("p{}.xhtml", page.index + 1));
        let content = roxmltree::Document::parse(&data).unwrap();
        let letters: Vec<_> = content
            .descendants()
            .filter(|n| n.tag_name().name() == "text")
            .collect();
        assert_eq!(letters.len(), page.glyphs.len());
        for (letter, g) in letters.iter().zip(&page.glyphs) {
            assert_eq!(letter.text(), Some(g.text.as_str()));
            assert_eq!(
                letter.attribute("transform").unwrap(),
                format!("translate({} {}) rotate(90)", g.x, g.y)
            );
        }
        if page.index > 0 {
            assert!(data.contains(&format!("xlink:href=\"p{}.xhtml\"", page.index)));
        }
    }
    let nav = part("nav.xhtml");
    let nav = roxmltree::Document::parse(&nav).unwrap();
    let items: Vec<_> = nav
        .descendants()
        .filter(|n| n.tag_name().name() == "a")
        .collect();
    assert_eq!(items.len(), 2);
    for (depth, item) in items.iter().enumerate() {
        assert_eq!(
            item.ancestors()
                .filter(|n| n.tag_name().name() == "li")
                .count(),
            depth + 1
        );
        let (file, anchor) = item.attribute("href").unwrap().split_once('#').unwrap();
        let chapter = part(file);
        let doc = roxmltree::Document::parse(&chapter).unwrap();
        let target = doc
            .descendants()
            .find(|n| n.attribute("id") == Some(anchor))
            .unwrap();
        let heading = target
            .children()
            .filter_map(|n| n.text())
            .collect::<String>();
        assert_eq!(heading, item.text().unwrap());
    }
    assert_eq!(&import_file(&path).unwrap().document, session.document());
    assert!(matches!(
        export_epub(&mut session, &path, dir.path()),
        Err(ExportError::AlreadyExists)
    ));
}

#[test]
fn fixed_epub_restores_split_blocks_without_turning_the_fallback_title_into_text() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let document = Document {
        title: "書名".into(),
        author: String::new(),
        blocks: vec![
            Block::paragraph(format!("{}末。", "万里雲來雨落。 ".repeat(50))),
            Block {
                kind: BlockKind::Note,
                ..Block::paragraph("# 原文【注】")
            },
        ],
    };
    for traditional in [false, true] {
        let path = dir.path().join(format!("長篇-{traditional}.epub"));
        let options = LayoutOptions {
            columns: 1,
            traditional,
            ..Default::default()
        };
        let mut session = LayoutSession::new(document.clone(), options).unwrap();
        let result = export_epub(&mut session, &path, dir.path()).unwrap();
        assert!(result.pages > 2);
        let imported = import_file(&path).unwrap();
        assert_eq!(imported.s2t_applied, traditional);
        assert_eq!(&imported.document, session.document());
    }
}

#[test]
fn invalid_metadata_leaves_no_partial_book_or_temporary_file() {
    let dir = tempdir().unwrap();
    fonts(dir.path());
    let mut session = LayoutSession::new(
        Document {
            title: "invalid\0title".into(),
            blocks: vec![Block::paragraph("。")],
            ..Default::default()
        },
        Default::default(),
    )
    .unwrap();
    let path = dir.path().join("unfinished.epub");
    assert!(matches!(
        export_epub(&mut session, &path, dir.path()),
        Err(ExportError::Invalid(_))
    ));
    assert!(matches!(
        export_html(&mut session, &path.with_extension("html"), dir.path()),
        Err(ExportError::Invalid(_))
    ));
    assert!(!path.exists());
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 2);
}
