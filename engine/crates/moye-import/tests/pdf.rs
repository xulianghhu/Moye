use lopdf::{dictionary, text_string, Bookmark, Dictionary, Document, Object, ObjectId, Stream};
use moye_import::{import_file, open_file, ImportError, ImportedFile};
use moye_model::Block;
use std::fs;
use tempfile::tempdir;

fn document(programs: &[&str], cmap: Option<&str>, creator: &str) -> (Document, Vec<ObjectId>) {
    let mut pdf = Document::with_version("1.7");
    let root = pdf.new_object_id();
    let mut font = dictionary! {
        "Type" => "Font", "Subtype" => "Type0", "BaseFont" => "Heiti",
        "Encoding" => "UniGB-UTF16-H"
    };
    if let Some(map) = cmap {
        let stream = pdf.add_object(Stream::new(dictionary! {}, map.as_bytes().to_vec()));
        font.set("ToUnicode", stream);
        font.set("Encoding", "Identity-H");
    }
    let font = pdf.add_object(font);
    let pages: Vec<_> = programs
        .iter()
        .map(|program| {
            let contents = pdf.add_object(Stream::new(dictionary! {}, program.as_bytes().to_vec()));
            pdf.add_object(
                dictionary! { "Type" => "Page", "Parent" => root, "Contents" => contents },
            )
        })
        .collect();
    pdf.set_object(
        root,
        dictionary! {
            "Type" => "Pages", "Count" => pages.len() as i64,
            "Kids" => pages.iter().copied().map(Into::into).collect::<Vec<_>>(),
            "MediaBox" => vec![0.into(), 0.into(), 550.into(), 778.into()],
            "Resources" => dictionary! {"Font" => dictionary! {"F" => font}}
        },
    );
    let catalog = pdf.add_object(dictionary! { "Type" => "Catalog", "Pages" => root });
    let info = pdf.add_object(dictionary! {
        "Title" => text_string("山居"), "Author" => text_string("林泉"),
        "Creator" => text_string(creator)
    });
    pdf.trailer.set("Root", catalog);
    pdf.trailer.set("Info", info);
    (pdf, pages)
}

fn save(pdf: &mut Document, path: &std::path::Path) {
    if let Some(id) = pdf.build_outline() {
        pdf.catalog_mut().unwrap().set("Outlines", id);
    }
    pdf.compress();
    pdf.save(path).unwrap();
}

fn resources(pdf: &mut Document, page: ObjectId) -> &mut Dictionary {
    let root = pdf
        .get_dictionary(page)
        .unwrap()
        .get(b"Parent")
        .unwrap()
        .as_reference()
        .unwrap();
    pdf.get_dictionary_mut(root)
        .unwrap()
        .get_mut(b"Resources")
        .unwrap()
        .as_dict_mut()
        .unwrap()
}

#[test]
fn actual_text_replaces_a_span_once_without_normalizing_real_radicals() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("溪畔.pdf");
    let (mut pdf, pages) = document(
        &[r#"/Span << /ActualText (\376\377\\q) >> BDC
            BT /F 18 Tf 72 710 Td <01> Tj ET /Artifact BMC
            BT /F 18 Tf 80 710 Td <ff> Tj ET EMC EMC
            BT /F 18 Tf 90 710 Td <02> Tj /Span /Water BDC [<03> 10 <03>] TJ EMC
            0 -32 Td <01> Tj /Span << /ActualText () >> BDC <02> Tj EMC ET"#],
        Some("3 beginbfchar <01><2f2d> <02><9752> <03><2f54> endbfchar"),
        "",
    );
    let info = pdf.add_object(dictionary! {
        "Title" => Object::Null, "Author" => Object::Null, "Creator" => Object::Null
    });
    pdf.trailer.set("Info", info);
    let props = pdf.add_object(dictionary! {"ActualText" => text_string("水\u{e0101}秀")});
    resources(&mut pdf, pages[0]).set("Properties", dictionary! {"Water" => props});
    save(&mut pdf, &path);
    let result = import_file(&path).unwrap();
    assert_eq!(result.document.title, "溪畔");
    assert_eq!(result.document.author, "");
    assert_eq!(
        result.document.blocks,
        [
            Block::paragraph("山青水\u{e0101}秀"),
            Block::paragraph("⼭")
        ]
    );
    assert!(result.warnings.iter().any(|s| s.contains("部首")));
}

#[test]
fn rejects_unresolved_mapping_conflicts_and_incomplete_actual_text() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("異體.pdf");
    let cmap = Some("2 beginbfchar <01><2f2d> <01><5c71> endbfchar");
    let (mut pdf, _) = document(&["BT /F 18 Tf <01> Tj ET"], cmap, "");
    save(&mut pdf, &path);
    assert!(import_file(&path).unwrap_err().to_string().contains("映射"));
    let (mut pdf, _) = document(
        &["/Span << /ActualText <feff5c71> >> BDC BT /F 18 Tf <01> Tj ET EMC"],
        cmap,
        "",
    );
    save(&mut pdf, &path);
    assert_eq!(
        import_file(&path).unwrap().document.blocks,
        [Block::paragraph("山")]
    );
    for invalid in [
        "/Span << /ActualText <feff5c> >> BDC BT /F 18 Tf <01> Tj ET EMC",
        "/Span << /ActualText (text) >> BDC BT /F 18 Tf <01> Tj ET",
    ] {
        let (mut pdf, _) = document(&[invalid], cmap, "");
        save(&mut pdf, &path);
        assert!(import_file(&path).is_err());
    }
}

#[test]
fn joins_superscripts_and_measures_tj_and_absolute_word_gaps_not_kerning() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("腳注.pdf");
    let (mut pdf, pages) = document(
        &["BT /H 10 Tf 107 618 Td ([1]) Tj ET
           BT /F 18 Tf 70 610 Td <67f35cb8> Tj 49 0 Td <98a86e053002> Tj ET
           BT /H 16 Tf 70 570 Td (Nor) Tj (th) Tj 43.568 0 Td (Gate) Tj
              1 0 0 1 70 530 Tm [(Ne) -15 (w) -278 (York) -278 ( City)] TJ ET
           BT /D 20 Tf 70 490 Td (A) Tj 4 0 Td (B) Tj 14 0 Td (A) Tj ET"],
        None,
        "",
    );
    let fonts = resources(&mut pdf, pages[0])
        .get_mut(b"Font")
        .unwrap()
        .as_dict_mut()
        .unwrap();
    fonts.set(
        "H",
        dictionary! {
            "Type" => "Font", "Subtype" => "Type1", "BaseFont" => "Helvetica",
            "Encoding" => "WinAnsiEncoding"
        },
    );
    fonts.set(
        "D",
        dictionary! {
            "Type" => "Font", "Subtype" => "TrueType", "FirstChar" => 65, "LastChar" => 66,
            "Widths" => vec![200.into(), 400.into()], "Encoding" => "WinAnsiEncoding"
        },
    );
    save(&mut pdf, &path);
    assert_eq!(
        import_file(&path).unwrap().document.blocks,
        [
            Block::paragraph("柳岸[1]風清。"),
            Block::paragraph("North Gate"),
            Block::paragraph("New York City"),
            Block::paragraph("AB A")
        ]
    );
}

#[test]
fn keeps_explicit_upright_columns_together_between_horizontal_lines() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("直排.pdf");
    let (mut pdf, _) = document(
        &["BT /F 18 Tf 70 715 Td <6C5F4E0A> Tj
           1 0 0 1 340 615 Tm <5de6> Tj 0 -27 Td <6b04> Tj 0 -27 Td <3002> Tj
           1 0 0 1 392 600 Tm <53f3> Tj 0 -27 Td <6b04> Tj 0 -27 Td <3002> Tj
           1 0 0 1 70 300 Tm <6C34> Tj 18 0 Td <79C0> Tj 18 0 Td <3002> Tj ET"],
        None,
        "",
    );
    save(&mut pdf, &path);
    assert_eq!(
        import_file(&path).unwrap().document.blocks,
        [
            Block::paragraph("江上"),
            Block::paragraph("右欄。"),
            Block::paragraph("左欄。"),
            Block::paragraph("水秀。")
        ]
    );
}

#[test]
fn reads_chinese_in_line_order_and_aligns_nested_repeated_bookmarks() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("原件.PDF");
    let (mut pdf, pages) = document(
        &[
            "BT /F 18 Tf 1 0 0 1 90 650 Tm <5C71> Tj 1 0 0 1 72 650 Tm <9752> Tj
         1 0 0 1 72 710 Tm [<6C5F> 10 <4E0A>] TJ 0 -30 TD <5C0F8A18> Tj ET",
            "0 0 30 30 re S",
            "BT /F 18 Tf 72 710 Td <5C0F8A18> Tj 0 -30 Td <D840DC003002> Tj ET",
        ],
        None,
        "Writer",
    );
    let parent = pdf.add_bookmark(Bookmark::new("江上".into(), [0.; 3], 0, pages[0]), None);
    for page in [pages[0], pages[2]] {
        pdf.add_bookmark(Bookmark::new("小記".into(), [0.; 3], 0, page), Some(parent));
    }
    save(&mut pdf, &path);
    let original = fs::read(&path).unwrap();
    let result = import_file(&path).unwrap();
    assert_eq!(result.document.title, "山居");
    assert_eq!(result.document.author, "林泉");
    assert_eq!(
        result.document.blocks,
        [
            Block::heading(1, "江上"),
            Block::heading(2, "小記"),
            Block::paragraph("青山"),
            Block::heading(2, "小記"),
            Block::paragraph("𠀀。"),
        ]
    );
    assert!(result.warnings.iter().any(|s| s.contains("页码：2")));
    assert!(result.warnings.iter().any(|s| s.contains("核对分栏")));
    assert_eq!(fs::read(&path).unwrap(), original);
}

#[test]
fn imprint_is_one_source_page_and_never_a_prefix_before_a_bookmark() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("山居.pdf");
    let notice = "BT /F 18 Tf 72 710 Td <724867439875> Tj 0 -30 Td <72486743624067093002> Tj ET";
    let mixed =
        format!("{notice} BT /F 18 Tf 72 610 Td <524d8a00> Tj 0 -30 Td <6c5f4e0a3002> Tj ET");
    let (mut pdf, pages) = document(&[notice, "0 0 30 30 re S", notice, &mixed], None, "");
    pdf.add_bookmark(Bookmark::new("前言".into(), [0.; 3], 0, pages[3]), None);
    save(&mut pdf, &path);
    let result = import_file(&path).unwrap();
    assert_eq!(result.copyright_ranges, [0..2, 2..4]);
    assert_eq!(result.document.blocks[4].text, "版权页");
    assert_eq!(result.document.blocks[6], Block::heading(1, "前言"));
    assert_eq!(result.document.blocks[7].text, "江上。");
}

#[test]
fn ordinary_pdf_index_is_not_another_copy_of_bookmarked_articles() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("溪山.pdf");
    let (mut pdf, pages) = document(
        &[
            "BT /F 18 Tf 72 710 Td <76ee9304> Tj 0 -30 Td <6c5f4e0a> Tj 0 -30 Td <5c715c45> Tj ET",
            "BT /F 18 Tf 72 710 Td <6c5f4e0a> Tj 0 -30 Td <98a83002> Tj ET",
            "BT /F 18 Tf 72 710 Td <5c715c45> Tj 0 -30 Td <96e83002> Tj ET",
        ],
        None,
        "Writer",
    );
    for (title, page) in [("江上", pages[1]), ("山居", pages[2])] {
        pdf.add_bookmark(Bookmark::new(title.into(), [0.; 3], 0, page), None);
    }
    save(&mut pdf, &path);
    let result = import_file(&path).unwrap();
    assert_eq!(
        result.document.blocks,
        [
            Block::heading(1, "江上"),
            Block::paragraph("風。"),
            Block::heading(1, "山居"),
            Block::paragraph("雨。"),
        ]
    );
}

#[test]
fn orders_vertical_forms_and_resolves_a_named_internal_destination() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("欄序.pdf");
    let (mut pdf, pages) = document(
        &["q 0 -1 1 0 400 700 cm /L Do Q q 0 -1 1 0 448 700 cm /R Do Q"],
        None,
        "Writer",
    );
    let mut forms = dictionary! {};
    for (name, code) in [("L", "6708"), ("R", "96F2")] {
        let form = pdf.add_object(Stream::new(
            dictionary! {
                "Type" => "XObject", "Subtype" => "Form",
                "BBox" => vec![0.into(), 0.into(), 100.into(), 40.into()]
            },
            format!("BT /F 20 Tf <{code}> Tj ET").into_bytes(),
        ));
        forms.set(name, form);
    }
    resources(&mut pdf, pages[0]).set("XObject", forms);
    let mark = pdf.add_object(dictionary! {
        "Title" => text_string("雲"), "A" => dictionary! {"S" => "GoTo", "D" => text_string("cloud")}
    });
    let catalog = pdf.catalog_mut().unwrap();
    catalog.set("Outlines", dictionary! { "First" => mark, "Last" => mark });
    catalog.set("Names", dictionary! {
        "Dests" => dictionary! { "Names" => vec![text_string("cloud"), vec![pages[0].into(), "Fit".into()].into()] }
    });
    pdf.save(&path).unwrap();
    assert_eq!(
        import_file(&path).unwrap().document.blocks,
        [Block::heading(1, "雲"), Block::paragraph("月")]
    );
}

#[test]
fn legacy_requires_a_linked_index_matching_lanes_and_a_real_body_heading() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("早期排本.pdf");
    let cmap = "begincmap 1 beginbfchar <01><6C5F> endbfchar
        2 beginbfrange <02><04>[<4E0A><D840DC00><3002>] <05><06><4E00> endbfrange endcmap";
    let (mut pdf, pages) = document(
        &[
            "BT /F 18 Tf <01> Tj ET",
            "q 0 -30 30 0 503 713 cm BT /F 1 Tf <0102> Tj ET Q
         q 0 -29 29 0 462 713 cm BT /F 1 Tf [<0304> 25 <0506>] TJ ET Q
         q 0 -13 13 0 49.75 262 cm BT /F 1 Tf <05> Tj ET Q",
        ],
        Some(cmap),
        "墨叶 · 古籍排印",
    );
    pdf.add_bookmark(Bookmark::new("目錄".into(), [0.; 3], 0, pages[0]), None);
    pdf.add_bookmark(Bookmark::new("江上".into(), [0.; 3], 0, pages[1]), None);
    save(&mut pdf, &path);
    assert!(import_file(&path)
        .unwrap_err()
        .to_string()
        .contains("无法可靠还原"));
    let link = pdf.add_object(dictionary! {
        "Subtype" => "Link", "Rect" => vec![440.into(), 56.into(), 482.into(), 722.into()],
        "Dest" => vec![pages[1].into(), "Fit".into()]
    });
    pdf.get_dictionary_mut(pages[0])
        .unwrap()
        .set("Annots", vec![link.into()]);
    pdf.save(&path).unwrap();
    let result = import_file(&path).unwrap();
    assert_eq!(
        result.document.blocks,
        [Block::heading(1, "江上"), Block::paragraph("𠀀。一丁")]
    );
    assert!(result.warnings.iter().any(|w| w.contains("1.0")));
    let ImportedFile::Manuscript(compatible) = open_file(&path, true).unwrap() else {
        panic!("1.0 must still use the dedicated lane reader")
    };
    assert_eq!(compatible.document, result.document);
}

#[test]
fn scanning_checks_the_snapshot_without_requiring_a_text_layer() {
    use moye_import::scan_pdf_pages;

    let mut bytes = vec![];
    let (mut pdf, _) = document(&["0 0 30 30 re S", ""], None, "");
    pdf.save_to(&mut bytes).unwrap();
    assert_eq!(scan_pdf_pages(&bytes).unwrap(), 2);
    pdf.catalog_mut()
        .unwrap()
        .set("MoyeEdition", dictionary! {});
    bytes.clear();
    pdf.save_to(&mut bytes).unwrap();
    assert!(matches!(
        scan_pdf_pages(&bytes),
        Err(ImportError::PdfEdition)
    ));
    for creator in ["墨叶 · 古籍排印 1.0", "墨叶 · Rust"] {
        let (mut pdf, _) = document(&[""], None, creator);
        bytes.clear();
        pdf.save_to(&mut bytes).unwrap();
        assert!(matches!(
            scan_pdf_pages(&bytes),
            Err(ImportError::PdfEdition)
        ));
    }
    let (mut pdf, _) = document(&[""], None, "");
    pdf.trailer.set("Encrypt", dictionary! {});
    bytes.clear();
    pdf.save_to(&mut bytes).unwrap();
    assert!(scan_pdf_pages(&bytes)
        .unwrap_err()
        .to_string()
        .contains("禁止复制"));
}

#[test]
fn does_not_reflow_moye_editions_or_read_restricted_or_unusable_pdfs() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("檢查.pdf");
    let text = "BT /F 12 Tf <6587> Tj ET";
    for creator in [
        "墨叶 · 古籍排印 1.1",
        "墨叶 · 古籍排印 1.5.2",
        "墨叶 · Rust",
    ] {
        let (mut pdf, _) = document(&[text], None, creator);
        save(&mut pdf, &path);
        assert!(matches!(import_file(&path), Err(ImportError::PdfEdition)));
        assert!(open_file(&path, true).is_err());
    }
    let (mut pdf, _) = document(&[text], None, "");
    pdf.trailer.set("Encrypt", dictionary! {});
    save(&mut pdf, &path);
    assert!(import_file(&path)
        .unwrap_err()
        .to_string()
        .contains("禁止复制"));
    assert!(matches!(
        open_file(&path, true),
        Err(ImportError::Invalid(_))
    ));
    let (mut pdf, _) = document(&["0 0 30 30 re S"], None, "");
    pdf.trailer.set(
        "Info",
        dictionary! { "Title" => Object::Null, "Author" => Object::Null },
    );
    save(&mut pdf, &path);
    assert!(matches!(import_file(&path), Err(ImportError::Empty)));
    let (mut pdf, _) = document(&[text, "BT /F 12 Tf (truncated"], None, "");
    save(&mut pdf, &path);
    assert!(import_file(&path).is_err());
    let (mut pdf, _) = document(
        &[text],
        Some("1 beginbfrange <00000000><FFFFFFFF><0000> endbfrange"),
        "",
    );
    save(&mut pdf, &path);
    assert!(matches!(import_file(&path), Err(ImportError::TooLarge)));
    fs::File::create(&path)
        .unwrap()
        .set_len(256 * 1024 * 1024 + 1)
        .unwrap();
    assert!(matches!(import_file(&path), Err(ImportError::TooLarge)));
}
