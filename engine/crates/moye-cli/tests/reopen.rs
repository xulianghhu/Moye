use lopdf::{dictionary, text_string, Document, Object, ObjectId};
use moye_export::{export_book_pdf, BookOptions};
use moye_import::{open_file, ImportedFile, PdfEdition};
use moye_layout::LayoutSession;
use moye_model::{Block, LayoutOptions, Punctuation};
use std::fs;
use std::path::{Path, PathBuf};
use tempfile::tempdir;

fn publish(dir: &Path) -> PathBuf {
    fs::write(
        dir.join("InkLeaf.ttf"),
        include_bytes!("../../../../resources/fonts/InkWood.ttf"),
    )
    .unwrap();
    let doc = moye_model::Document {
        title: "《溪橋集》".into(),
        author: "林泉".into(),
        blocks: vec![
            Block::heading(1, "溪上"),
            Block::heading(2, "春日"),
            Block::paragraph("江上微雨[1]。"),
            Block::paragraph("[1]舊作晴。"),
            Block::heading(2, "水色"),
            Block::paragraph("碧水連天。"),
            Block::heading(2, "靜夜"),
            Block::paragraph("一燈如豆。"),
            Block::heading(1, "橋南"),
            Block::heading(2, "暮景"),
            Block::paragraph("薄暮歸舟。"),
            Block::heading(2, "小橋"),
            Block::paragraph("溪橋如畫。"),
        ],
    };
    let layout = LayoutOptions {
        columns: 3,
        punctuation: Punctuation::Vermilion,
        ..Default::default()
    };
    let mut session = LayoutSession::new_with_chapter_flow(doc, layout, true).unwrap();
    let path = dir.join("初印.pdf");
    let book = BookOptions {
        title: Some("初印小集".into()),
        author: Some("舟客".into()),
        ..Default::default()
    };
    export_book_pdf(&mut session, &path, dir, &book).unwrap();
    path
}

fn read(path: &Path) -> PdfEdition {
    let ImportedFile::Edition(book) = open_file(path, true).unwrap() else {
        panic!("reflowed a finished book")
    };
    book
}

fn annotations(pdf: &Document, page: ObjectId) -> Vec<ObjectId> {
    pdf.get_dictionary(page)
        .unwrap()
        .get(b"Annots")
        .unwrap()
        .as_array()
        .unwrap()
        .iter()
        .map(|id| id.as_reference().unwrap())
        .collect()
}

#[test]
fn replacing_removing_and_restoring_a_slip_preserves_note_peers_and_body_objects() {
    let temp = tempdir().unwrap();
    let dir = temp.path();
    let path = publish(dir);
    let mut source = read(&path);
    let before = Document::load(&path).unwrap();
    let pages: Vec<_> = before.page_iter().skip(1).collect();
    let original = source.original().to_owned();
    let outline = source.outline().to_vec();
    assert_eq!((source.body_start(), pages.len()), (5, 9));
    assert_eq!(outline.len(), 8);
    assert!(!outline[2].is_printed());
    for (i, cover) in [true, false, true].into_iter().enumerate() {
        let book = BookOptions {
            cover,
            title: Some(format!("改題{i}")),
            ..Default::default()
        };
        let output = dir.join(format!("再印{i}.pdf"));
        moye_edition::export_pdf(&source, &output, dir, &book).unwrap();
        source = read(&output);
        assert_eq!((source.title(), source.author()), ("《溪橋集》", "林泉"));
        assert_eq!(source.outline(), outline);
        let start = usize::from(cover);
        assert_eq!(
            (source.contents_start(), source.body_start()),
            (start, start + 4)
        );
        let links = &source.links()[start..];
        assert_eq!(links[4][0].target, start + 5);
        assert_eq!(links[5][0].target, start + 4);
        let after = Document::load(output).unwrap();
        assert!(after.page_iter().skip(start).eq(pages.iter().copied()));
        for &page in &pages {
            assert_eq!(
                before.get_object(page).unwrap(),
                after.get_object(page).unwrap()
            );
            assert_eq!(
                before.get_page_content(page).unwrap(),
                after.get_page_content(page).unwrap()
            );
            for link in annotations(&before, page) {
                assert_eq!(
                    before.get_object(link).unwrap(),
                    after.get_object(link).unwrap()
                );
            }
        }
    }
    assert_eq!(fs::read(path).unwrap(), original);
}

#[test]
fn rejects_inconsistent_part_counts_pages_bookmarks_and_internal_targets() -> lopdf::Result<()> {
    let temp = tempdir().unwrap();
    let pdf = Document::load(publish(temp.path()))?;
    let path = temp.path().join("錯本.pdf");
    let reject = |mut bad: Document, key: &str| {
        bad.save(&path).unwrap();
        assert!(open_file(&path, true).is_err(), "accepted {key}");
        assert!(open_file(&path, false).is_err(), "reflowed {key}");
    };
    let root = pdf.trailer.get(b"Root")?.as_reference()?;
    let info = pdf.trailer.get(b"Info")?.as_reference()?;
    let pages: Vec<_> = pdf.page_iter().collect();
    let toc = annotations(&pdf, pages[1]);
    let body = annotations(&pdf, pages[5]);
    let first = |id| pdf.get_dictionary(id)?.get(b"First")?.as_reference();
    let next = |id| pdf.get_dictionary(id)?.get(b"Next")?.as_reference();
    let outlines = pdf.catalog()?.get(b"Outlines")?.as_reference()?;
    let mark = next(next(first(outlines)?)?)?;
    let spot = |id| -> lopdf::Result<Object> {
        let mut dest = pdf.get_dictionary(id)?.get(b"Dest")?.as_array()?.clone();
        assert_eq!(dest[1].as_name()?, b"XYZ");
        dest[2] = 10.into();
        Ok(Object::Array(dest))
    };
    let fit = |i: usize| Object::Array(vec![pages[i].into(), "Fit".into()]);
    for (id, key, value) in [
        (root, "Perms", dictionary! {}.into()),
        (info, "Creator", text_string("其他")),
        (info, "Title", text_string("另一本書")),
        (mark, "Title", text_string("另一卷")),
        (mark, "Count", 1.into()),
        (mark, "Dest", spot(mark)?),
        (first(first(mark)?)?, "MoyeBookmarkOnly", false.into()),
        (toc[0], "Dest", fit(4)),
        (toc[1], "Dest", fit(8)),
        (body[0], "Dest", spot(body[0])?),
        (body[2], "Dest", fit(1)),
        (
            pages[5],
            "Contents",
            pdf.get_dictionary(pages[6])?.get(b"Contents")?.clone(),
        ),
    ] {
        let mut bad = pdf.clone();
        bad.get_dictionary_mut(id)?.set(key, value);
        reject(bad, key);
    }
    for (key, value) in [
        ("Version", Object::Integer(2)),
        ("Columns", 11.into()),
        ("Contents", 3.into()),
        ("Body", 6.into()),
        ("Cover", pages[1].into()),
    ] {
        let mut bad = pdf.clone();
        bad.catalog_mut()?
            .get_mut(b"MoyeEdition")?
            .as_dict_mut()?
            .set(key, value);
        reject(bad, key);
    }
    for &page in &[pages[0], pages[1], pages[5]] {
        let mut bad = pdf.clone();
        let stream = bad.get_dictionary(page)?.get(b"Contents")?.as_reference()?;
        bad.get_object_mut(stream)?.as_stream_mut()?.content[4] ^= 1;
        reject(bad, "page stream");
    }
    let mut bad = pdf.clone();
    bad.catalog_mut()?.remove(b"MoyeEdition");
    reject(bad.clone(), "unmarked");
    bad.get_dictionary_mut(info)?
        .set("Creator", text_string("墨叶 · 古籍排印 1.5.2"));
    reject(bad.clone(), "relabelled early output");
    bad.trailer.remove(b"Info");
    reject(bad, "missing metadata");
    let mut signed = pdf.clone();
    signed.add_object(dictionary! { "Type" => "Sig", "ByteRange" => vec![0.into(), 1.into()] });
    reject(signed, "signature");
    let mut encrypted = pdf;
    encrypted.trailer.set("Encrypt", dictionary! {});
    reject(encrypted, "encrypted");
    Ok(())
}
