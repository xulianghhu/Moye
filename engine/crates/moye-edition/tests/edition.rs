use base64::{engine::general_purpose::STANDARD, Engine};
use lopdf::{dictionary, text_string, Document, Object, ObjectId, Stream};
use moye_edition::{
    export_epub, export_html, export_pdf, info, preview, render, EditionSession, RenderScale,
};
use moye_export::{
    write_new_file, write_new_file_with_control, BookOptions, BookPart, ExportControl, ExportError,
    ExportStage, ImageBook,
};
use moye_import::{import_file, open_file, ImportError, ImportedFile, PdfEdition};
use std::fs;
use std::io::Read;
use std::path::Path;
use tempfile::tempdir;
use zip::ZipArchive;

fn destination(id: ObjectId) -> Vec<Object> {
    vec![id.into(), "Fit".into()]
}

fn book() -> (Document, [ObjectId; 4]) {
    let mut pdf = Document::with_version("1.5");
    let root = pdf.new_object_id();
    let branch = pdf.new_object_id();
    let pages = std::array::from_fn(|_| pdf.new_object_id());
    let [cover, toc, preface, chapter] = pages;
    for (i, &id) in pages.iter().enumerate() {
        let stream = format!("0.{} g 20 30 100 60 re f", i + 1);
        let contents = pdf.add_object(Stream::new(dictionary! {}, stream.into_bytes()));
        let target = [toc, chapter, toc, preface][i];
        let rect = match i {
            0 => [0, 0, 550, 778],
            1 => [440, 56, 480, 722],
            _ => [10, 130, 32, 340],
        };
        let link = pdf.add_object(dictionary! {
            "Type" => "Annot", "Subtype" => "Link", "Dest" => destination(target),
            "Rect" => rect.map(Object::from).to_vec()
        });
        pdf.set_object(
            id,
            dictionary! {
                "Type" => "Page", "Parent" => if i == 0 { branch } else { root },
                "Contents" => contents, "Resources" => dictionary! {},
                "MediaBox" => vec![0.into(), 0.into(), 550.into(), 778.into()],
                "Annots" => vec![link.into()]
            },
        );
    }
    // A cover-only branch disappears when the cover is removed. PDFKit's
    // default paper size on the root does not override the individual leaves.
    pdf.set_object(
        branch,
        dictionary! {
            "Type" => "Pages", "Count" => 1, "Parent" => root, "Kids" => vec![cover.into()]
        },
    );
    pdf.set_object(
        root,
        dictionary! {
            "Type" => "Pages", "Count" => 4,
            "MediaBox" => vec![0.into(), 0.into(), 612.into(), 792.into()],
            "Kids" => vec![branch.into(), toc.into(), preface.into(), chapter.into()]
        },
    );
    let first = pdf.new_object_id();
    let index = pdf.new_object_id();
    let last = pdf.new_object_id();
    pdf.set_object(
        first,
        dictionary! {
            "Title" => text_string("封面"), "Dest" => destination(cover), "Next" => index
        },
    );
    pdf.set_object(index, dictionary! {
        "Title" => text_string("目錄"), "Dest" => destination(toc), "Prev" => first, "Next" => last
    });
    pdf.set_object(
        last,
        dictionary! {
            "Title" => text_string("卷一"), "Prev" => index,
            "A" => dictionary! { "S" => "GoTo", "D" => destination(chapter) }
        },
    );
    let marks = pdf.add_object(dictionary! { "First" => first, "Last" => last, "Count" => -3 });
    let catalog =
        pdf.add_object(dictionary! { "Type" => "Catalog", "Pages" => root, "Outlines" => marks });
    let meta = pdf.add_object(dictionary! {
        "Creator" => text_string("墨叶 · 古籍排印 1.5.2"),
        "Title" => text_string("《江上》"), "Author" => text_string("林泉")
    });
    pdf.trailer.set("Root", catalog);
    pdf.trailer.set("Info", meta);
    (pdf, pages)
}

fn read(path: &Path) -> PdfEdition {
    let ImportedFile::Edition(edition) = open_file(path, true).unwrap() else {
        panic!("unexpected reflow")
    };
    edition
}

#[test]
fn raster_uses_the_original_page_and_keeps_ink_positions_and_colour() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("彩印.pdf");
    let (mut pdf, [cover, ..]) = book();
    let stream = pdf.add_object(Stream::new(
        dictionary! {},
        b"1 0 0 rg 20 30 100 60 re f".to_vec(),
    ));
    pdf.get_dictionary_mut(cover)
        .unwrap()
        .set("Contents", stream);
    pdf.save(&path).unwrap();
    let source = read(&path);
    fs::remove_file(path).unwrap();
    let original = render(&source, 0, RenderScale::Normal);
    if !info(&source).can_render {
        assert!(original.is_err());
        return;
    }
    for (bitmap, scale, colour) in [
        (original.unwrap(), 1, true),
        (render(&source, 2, RenderScale::Double).unwrap(), 2, false),
    ] {
        let mut reader = png::Decoder::new(std::io::Cursor::new(bitmap.png))
            .read_info()
            .unwrap();
        let mut data = vec![0; reader.output_buffer_size().unwrap()];
        let page = reader.next_frame(&mut data).unwrap();
        assert_eq!((page.width, page.height), (550 * scale, 778 * scale));
        assert_eq!((bitmap.width, bitmap.height), (page.width, page.height));
        let channels = page.color_type.samples();
        let pixel = |y| {
            let pos = ((y * page.width + 60) * scale) as usize * channels;
            &data[pos..pos + channels]
        };
        assert!(pixel(60).iter().all(|v| *v == 255));
        if colour {
            assert_eq!(pixel(718), [255, 0, 0, 255]);
        } else {
            assert!((60..=90).contains(&pixel(718)[0]));
        }
    }
}

#[test]
fn moving_preview_between_threads_keeps_the_snapshot_and_render_scale() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("原件.pdf");
    let (mut pdf, _) = book();
    pdf.save(&path).unwrap();
    let mut session = EditionSession::new(read(&path));
    let snapshot = std::sync::Arc::downgrade(&session.source().snapshot());
    fs::write(&path, b"replacement").unwrap();
    assert!(session.render(usize::MAX, RenderScale::Normal).is_err());
    if !info(session.source()).can_render {
        assert!(session.render(0, RenderScale::Normal).is_err());
        return;
    }
    let first = session.render(0, RenderScale::Normal).unwrap();
    let mut session = std::thread::spawn(move || {
        let next = session.render(3, RenderScale::Double).unwrap();
        assert_eq!(
            next.png,
            render(session.source(), 3, RenderScale::Double)
                .unwrap()
                .png
        );
        assert!(session.render(4, RenderScale::Double).is_err());
        session
    })
    .join()
    .unwrap();
    assert_eq!(
        session.render(0, RenderScale::Normal).unwrap().png,
        first.png
    );
    drop(session);
    assert!(snapshot.upgrade().is_none());
}

#[test]
fn oversized_or_interrupted_image_books_do_not_publish_a_partial_archive() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("圖版.epub");
    let mut book = ImageBook {
        title: "江上",
        author: "",
        cover: true,
        contents_pages: 1,
        body_pages: ImageBook::MAX_PAGES - 1,
    };
    let result = write_new_file(&path, |file| {
        book.write(file, [], |_, _| panic!("oversized book reached renderer"))
    });
    assert!(matches!(result, Err(ExportError::TooLarge)));
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);

    book.cover = false;
    let result = write_new_file(&path, |file| {
        book.write(file, [], |part, _| match part {
            BookPart::Contents => Ok((vec![1], vec![])),
            BookPart::Body => Err(ExportError::Invalid("render failed")),
            BookPart::Cover => unreachable!(),
        })
    });
    assert!(matches!(result, Err(ExportError::Invalid("render failed"))));
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);

    for html in [false, true] {
        // Only EPUB has the ZIP entry count limit.
        let total = ImageBook::MAX_PAGES + usize::from(html);
        book.body_pages = total - book.contents_pages;
        let path = path.with_extension(if html { "html" } else { "epub" });
        let control = ExportControl::default();
        let result = write_new_file_with_control(&path, &control, |file| {
            let page = |part, index| {
                let progress = control.progress();
                assert_eq!(progress.total_pages, Some(total));
                assert_eq!(index, 0, "rendering continued after cancellation");
                if part == BookPart::Body {
                    assert_eq!(progress.stage, ExportStage::Body);
                    assert_eq!(progress.pages, 1);
                    assert!(control.cancel());
                }
                Ok((vec![1], vec![]))
            };
            if html {
                book.write_html_with_control(file, [], &control, page)
            } else {
                book.write_with_control(file, [], &control, page)
            }
        });
        assert!(matches!(result, Err(ExportError::Cancelled)));
        assert_eq!(control.progress().pages, 1);
        assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
    }
}

#[test]
fn image_epub_keeps_original_pixels_and_maps_links_and_nested_bookmarks_after_rebinding() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("舊本.pdf");
    let (mut pdf, [_, _, preface, chapter]) = book();
    let last = pdf
        .catalog()
        .unwrap()
        .get_deref(b"Outlines", &pdf)
        .unwrap()
        .as_dict()
        .unwrap()
        .get(b"Last")
        .unwrap()
        .as_reference()
        .unwrap();
    let child = pdf.add_object(dictionary! {
        "Title" => text_string("注釋"), "Dest" => destination(chapter)
    });
    let heading = pdf.get_dictionary_mut(last).unwrap();
    heading.set("Title", text_string("卷<一>&"));
    heading.set("First", child);
    heading.set("Last", child);
    let link = pdf.add_object(dictionary! {
        "Subtype" => "Link", "Dest" => destination(chapter),
        "Rect" => vec![10.125.into(), 130.1.into(), 31.7.into(), 340.25.into()]
    });
    pdf.get_dictionary_mut(preface)
        .unwrap()
        .set("Annots", vec![Object::from(link)]);
    pdf.save(&path).unwrap();
    let source = read(&path);
    fs::remove_file(path).unwrap();
    let out = dir.path().join("圖版.epub");
    assert!(export_epub(&source, &out, dir.path(), &BookOptions::default()).is_err());
    assert_eq!(fs::read_dir(dir.path()).unwrap().count(), 0);
    let off = BookOptions {
        cover: false,
        ..Default::default()
    };
    let result = export_epub(&source, &out, dir.path(), &off);
    if !info(&source).can_render {
        assert!(!info(&source).can_export_epub);
        assert!(result.is_err() && !out.exists());
        return;
    }
    assert!(info(&source).can_export_epub);
    assert_eq!(result.unwrap().pages, 3);
    assert!(matches!(import_file(&out), Err(ImportError::Empty)));
    let saved = fs::read(&out).unwrap();
    assert!(matches!(
        export_epub(&source, &out, dir.path(), &off),
        Err(ExportError::AlreadyExists)
    ));
    assert_eq!(fs::read(&out).unwrap(), saved);
    let mut zip = ZipArchive::new(std::io::Cursor::new(saved)).unwrap();
    let mut png = Vec::new();
    zip.by_name("p2.png")
        .unwrap()
        .read_to_end(&mut png)
        .unwrap();
    assert_eq!(png, render(&source, 2, RenderScale::Double).unwrap().png);
    let mut text = |name: &str| {
        let mut s = String::new();
        zip.by_name(name).unwrap().read_to_string(&mut s).unwrap();
        s
    };
    assert!(!text("book.opf").contains("cover-image"));
    let nav = text("nav.xhtml");
    let toc = roxmltree::Document::parse(&nav).unwrap();
    let marks: Vec<_> = toc
        .descendants()
        .filter(|n| n.tag_name().name() == "a")
        .map(|n| {
            (
                n.text().unwrap(),
                n.attribute("href").unwrap(),
                n.ancestors()
                    .filter(|p| p.tag_name().name() == "li")
                    .count(),
            )
        })
        .collect();
    assert_eq!(
        marks,
        [
            ("目錄", "p1.xhtml", 1),
            ("卷<一>&", "p3.xhtml", 1),
            ("注釋", "p3.xhtml", 2)
        ]
    );
    let page = text("p2.xhtml");
    assert!(page.contains(r#"xlink:href="p3.xhtml""#));
    assert!(page.contains(r#"<rect x="20" y="875" width="44" height="421""#));
    assert!(text("p3.xhtml").contains(r#"xlink:href="p2.xhtml""#));

    fs::write(
        dir.path().join("InkLeaf.ttf"),
        include_bytes!("../../../../resources/fonts/InkWood.ttf"),
    )
    .unwrap();
    let out = dir.path().join("新簽.epub");
    let result = export_epub(&source, &out, dir.path(), &BookOptions::default()).unwrap();
    assert_eq!((result.pages, result.body_pages), (4, Some(2)));
    let mut zip = ZipArchive::new(fs::File::open(out).unwrap()).unwrap();
    let mut package = String::new();
    zip.by_name("book.opf")
        .unwrap()
        .read_to_string(&mut package)
        .unwrap();
    assert!(package.contains(r#"href="p1.png" media-type="image/png" properties="cover-image""#));
    let mut body = Vec::new();
    zip.by_name("p3.png")
        .unwrap()
        .read_to_end(&mut body)
        .unwrap();
    assert_eq!(body, png);
}

#[test]
fn html_keeps_original_png_bytes_and_shifts_links_when_removing_the_cover() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("舊本.pdf");
    book().0.save(&path).unwrap();
    let source = read(&path);
    fs::remove_file(&path).unwrap();
    let out = path.with_extension("html");
    let off = BookOptions {
        cover: false,
        ..Default::default()
    };
    let result = export_html(&source, &out, dir.path(), &off);
    if !info(&source).can_render {
        assert!(result.is_err() && !out.exists());
        return;
    }
    let result = result.unwrap();
    assert_eq!((result.pages, result.body_pages), (3, Some(2)));
    let html = fs::read_to_string(out).unwrap();
    assert!(html.contains(r##"href="#p3"><span>卷一</span>"##));
    let pages: Vec<_> = html.split(r#"type="image/svg+xml">"#).skip(1).collect();
    assert_eq!(pages.len(), 3);
    let xlink = ("http://www.w3.org/1999/xlink", "href");
    for (i, (page, target)) in pages.iter().zip(["#p3", "#p1", "#p2"]).enumerate() {
        let svg = roxmltree::Document::parse(page.split_once("</script>").unwrap().0).unwrap();
        let href = |name: &str| {
            svg.descendants()
                .find(|n| n.has_tag_name(name))
                .unwrap()
                .attribute(xlink)
                .unwrap()
        };
        assert_eq!(href("a"), target);
        let png = STANDARD
            .decode(
                href("image")
                    .strip_prefix("data:image/png;base64,")
                    .unwrap(),
            )
            .unwrap();
        assert_eq!(
            png,
            render(&source, i + 1, RenderScale::Double).unwrap().png
        );
    }
}

#[test]
fn removes_and_reinserts_only_the_first_leaf_after_the_input_is_gone() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("舊本.pdf");
    let (mut pdf, ids) = book();
    pdf.reference_table.cross_reference_type = lopdf::xref::XrefType::CrossReferenceTable;
    pdf.save(&path).unwrap();
    assert!(matches!(import_file(&path), Err(ImportError::PdfEdition)));
    let original = read(&path);
    assert_eq!(info(&original).automatic_slip.title, "江上");
    assert_eq!(info(&original).body_pages, 2);
    assert_eq!(original.outline()[0].index, 1);
    let toc = preview(&original, BookPart::Contents, 0, None).unwrap();
    assert_eq!(toc.original_index, Some(1));
    let hit = toc.preview.links[0];
    assert_eq!(
        (hit.y, hit.height, hit.part, hit.index),
        (56., 666., BookPart::Body, 1)
    );
    let off = BookOptions {
        cover: false,
        ..BookOptions::default()
    };
    assert!(matches!(
        export_pdf(&original, &path, dir.path(), &off),
        Err(ExportError::AlreadyExists)
    ));
    assert_eq!(fs::read(&path).unwrap(), original.original());
    fs::remove_file(&path).unwrap();
    let bare = dir.path().join("無封面.pdf");
    assert_eq!(
        export_pdf(&original, &bare, dir.path(), &off)
            .unwrap()
            .pages,
        3
    );
    let bare = read(&bare);
    assert_eq!(bare.contents_start(), 0);
    assert_eq!(bare.outline(), original.outline());
    assert_eq!(bare.links()[2][0].target, 1);
    let copy = dir.path().join("無封面副本.pdf");
    export_pdf(&bare, &copy, dir.path(), &off).unwrap();
    assert_eq!(fs::read(copy).unwrap(), bare.original());
    fs::write(
        dir.path().join("InkLeaf.ttf"),
        include_bytes!("../../../../resources/fonts/InkWood.ttf"),
    )
    .unwrap();
    let new = BookOptions {
        title: Some("別題".into()),
        author: Some("".into()),
        rgb: Some(0x345678),
        ..BookOptions::default()
    };
    let view = preview(&bare, BookPart::Cover, 0, Some(&new)).unwrap();
    let cover = view.preview.cover.unwrap();
    assert_eq!(
        (cover.title.as_str(), cover.author.as_str(), cover.rgb),
        ("別題", "", 0x345678)
    );
    let out = dir.path().join("新簽.pdf");
    assert_eq!(export_pdf(&bare, &out, dir.path(), &new).unwrap().pages, 4);
    let saved = read(&out);
    assert_eq!((saved.title(), saved.author()), ("《江上》", "林泉"));
    assert_eq!(saved.outline(), original.outline());
    assert_eq!(saved.links(), original.links());
    let rebound = Document::load(out).unwrap();
    let pages = rebound.page_iter().collect::<Vec<_>>();
    assert_eq!(pages[1..], ids[1..]);
    for &id in &ids[1..] {
        assert_eq!(
            pdf.get_page_content(id).unwrap(),
            rebound.get_page_content(id).unwrap()
        );
    }
    let removed = dir.path().join("再去簽.pdf");
    export_pdf(&saved, &removed, dir.path(), &off).unwrap();
    let stripped = Document::load(removed).unwrap();
    assert!(stripped.page_iter().eq(ids[1..].iter().copied()));
    assert_eq!(
        stripped.trailer.get(b"Size").unwrap().as_i64().unwrap(),
        i64::from(stripped.reference_table.max_id()) + 1
    );
}

#[test]
fn only_an_unedited_matching_slip_preserves_the_snapshot_byte_for_byte() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("原件.pdf");
    let (mut pdf, _) = book();
    let meta = pdf.trailer.get(b"Info").unwrap().as_reference().unwrap();
    let info_dict = pdf.get_dictionary_mut(meta).unwrap();
    info_dict.set("Title", text_string("。"));
    info_dict.remove(b"Author");
    pdf.save(&path).unwrap();
    fs::write(
        dir.path().join("InkLeaf.ttf"),
        include_bytes!("../../../../resources/fonts/InkWood.ttf"),
    )
    .unwrap();
    let automatic = BookOptions::default();
    let first = dir.path().join("自動.pdf");
    let result = export_pdf(&read(&path), &first, dir.path(), &automatic).unwrap();
    assert!(result.warnings.is_empty(), "{:?}", result.warnings);
    let source = read(&first);
    assert_eq!(source.cover_text(), Some("。"));
    fs::write(&first, b"another book").unwrap();
    let copy = dir.path().join("副本.pdf");
    export_pdf(&source, &copy, dir.path(), &automatic).unwrap();
    if info(&source).can_render {
        assert_eq!(fs::read(&copy).unwrap(), source.original());
    }
    for (name, title, rgb) in [
        ("手填相同", Some("。"), None),
        ("另題", Some("！"), None),
        ("同底白簽", None, Some(0x13413C)),
    ] {
        let options = BookOptions {
            title: title.map(str::to_owned),
            rgb,
            ..automatic.clone()
        };
        let changed = dir.path().join(format!("{name}.pdf"));
        export_pdf(&source, &changed, dir.path(), &options).unwrap();
        let changed = read(&changed);
        assert_ne!(changed.original(), source.original());
        assert_eq!(changed.links(), source.links());
        if name != "手填相同" {
            let restored = dir.path().join(format!("{name}復原.pdf"));
            export_pdf(&changed, &restored, dir.path(), &automatic).unwrap();
            assert_ne!(fs::read(restored).unwrap(), changed.original());
        }
    }
    assert_eq!(fs::read(&first).unwrap(), b"another book");
}

#[test]
fn fallback_credit_only_reads_the_first_bookmarked_page_and_never_changes_metadata() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("小舟.pdf");
    let (mut pdf, [_, _, preface, chapter]) = book();
    let font = pdf.add_object(dictionary! {
        "Type" => "Font", "Subtype" => "Type0", "Encoding" => "UniGB-UTF16-H"
    });
    for (page, name) in [(preface, "李白"), (chapter, "林舟")] {
        let hex: String = format!("作者：{name}")
            .encode_utf16()
            .map(|c| format!("{c:04X}"))
            .collect();
        let data = format!("q 0 -29 29 0 462 713 cm BT /F 1 Tf <{hex}> Tj ET Q");
        let stream = pdf.add_object(Stream::new(dictionary! {}, data.into_bytes()));
        let leaf = pdf.get_dictionary_mut(page).unwrap();
        leaf.set("Contents", stream);
        leaf.set(
            "Resources",
            dictionary! { "Font" => dictionary! { "F" => font } },
        );
    }
    pdf.save(&path).unwrap();
    assert_eq!(info(&read(&path)).automatic_slip.author, "林泉");
    let meta = pdf.trailer.get(b"Info").unwrap().as_reference().unwrap();
    pdf.get_dictionary_mut(meta).unwrap().remove(b"Author");
    pdf.save(&path).unwrap();
    let source = read(&path);
    assert_eq!(source.author(), "");
    assert_eq!(info(&source).automatic_slip.author, "林舟");
    let bare = dir.path().join("無封面.pdf");
    let book = BookOptions {
        cover: false,
        ..BookOptions::default()
    };
    export_pdf(&source, &bare, dir.path(), &book).unwrap();
    let bare = read(&bare);
    assert_eq!(bare.author(), "");
    assert_eq!(info(&bare).automatic_slip.author, "林舟");
}

#[test]
fn rejects_untrustworthy_navigation_or_protection_even_when_opted_in() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("錯本.pdf");
    let (pdf, [_, toc, preface, chapter]) = book();
    let link = pdf
        .get_dictionary(toc)
        .unwrap()
        .get(b"Annots")
        .unwrap()
        .as_array()
        .unwrap()[0]
        .as_reference()
        .unwrap();
    let info = pdf.trailer.get(b"Info").unwrap().as_reference().unwrap();
    let root = pdf.trailer.get(b"Root").unwrap().as_reference().unwrap();
    let first = pdf
        .catalog()
        .unwrap()
        .get_deref(b"Outlines", &pdf)
        .unwrap()
        .as_dict()
        .unwrap()
        .get(b"First")
        .unwrap()
        .as_reference()
        .unwrap();
    for (id, key, value) in [
        (info, "Creator", text_string("墨叶 · 古籍排印 1.5.3")),
        (info, "Title", text_string("  ")),
        (root, "Perms", dictionary! {}.into()),
        (chapter, "Rotate", 90.into()),
        (first, "Next", first.into()),
        (link, "Dest", destination(preface).into()),
        (link, "Dest", vec![chapter.into()].into()),
        (
            link,
            "A",
            dictionary! {"S" => "GoTo", "D" => destination(toc)}.into(),
        ),
        (link, "A", dictionary! {"S" => "URI"}.into()),
    ] {
        let mut bad = pdf.clone();
        bad.get_dictionary_mut(id).unwrap().set(key, value);
        bad.save(&path).unwrap();
        assert!(open_file(&path, true).is_err(), "accepted {key}");
    }
}
