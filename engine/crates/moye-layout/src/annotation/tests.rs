use super::*;
use moye_model::{Document, Ink, LayoutOptions, Punctuation};
use AnnotationKind::*;

fn item(block: usize, start: usize, end: usize, kind: AnnotationKind, text: &str) -> Annotation {
    Annotation {
        range: SourceRange { block, start, end },
        kind,
        ink: Ink::Vermilion,
        text: text.into(),
    }
}

fn layout(blocks: Vec<Block>) -> LayoutSession {
    LayoutSession::new(
        Document {
            blocks,
            ..Default::default()
        },
        LayoutOptions::default(),
    )
    .unwrap()
}

#[test]
fn repeated_words_move_by_original_bytes_and_share_history_with_other_ink() {
    let mut book = layout(vec![
        Block::heading(1, "聽雨"),
        Block::paragraph("㓆聽雨，聽雨。"),
    ]);
    let mark = item(1, 12, 18, Circle, "");
    let brow = item(1, 3, 18, Brow, "三番聽雨，寫盡一生");
    book.mark_name(mark.range, "聽雨", true).unwrap();
    book.annotate(mark.clone(), "聽雨", false).unwrap();
    book.annotate(brow.clone(), "聽雨，聽雨", false).unwrap();
    let before = book.annotations().to_vec();
    book.replace(item(1, 3, 9, Dot, "").range, "聽雨", "看花落")
        .unwrap();
    assert_eq!(book.annotations()[1].range.start, 15);
    book.reconfigure(LayoutOptions {
        columns: 1,
        traditional: true,
        punctuation: Punctuation::Vermilion,
        ..Default::default()
    })
    .unwrap();
    let page = book.page(1).unwrap();
    let marks = book.annotation_layer(&page).marks;
    assert_eq!(marks.len(), 2);
    assert_eq!(page.glyphs.iter().filter(|g| g.name_line).count(), 2);
    for (g, m) in page.glyphs.iter().filter(|g| g.name_line).zip(marks) {
        assert_eq!(g.y + g.advance / 2., m.y);
    }
    book.remove(0, None).unwrap();
    assert_eq!(book.annotations()[1].range.block, 0);
    book.undo().unwrap();
    book.undo().unwrap();
    assert_eq!(book.annotations(), before);
    let mut change = item(1, 12, 15, Dot, "");
    change.ink = Ink::Black;
    book.annotate(change.clone(), "聽", false).unwrap();
    assert_eq!(book.annotations()[1].range, mark.range);
    assert_eq!(book.annotations()[1].ink, Ink::Black);
    book.annotate(change, "聽", true).unwrap();
    assert_eq!(book.annotations(), &[brow]);
    book.undo().unwrap();
    book.undo().unwrap();
    assert_eq!(book.annotations(), before);
    book.restore().unwrap();
    assert!(book.annotations().is_empty());
    assert!(!book.can_undo());
}

#[test]
fn a_reflowed_selection_spans_leaves_but_prints_its_brow_only_once() {
    let mut book = layout(vec![Block::paragraph("雨".repeat(70))]);
    let mark = item(0, 30, 105, Circle, "");
    let note = item(0, 30, 105, Brow, "一段，兩葉");
    book.load_annotations(vec![note.clone(), mark.clone()])
        .unwrap();
    book.reconfigure(LayoutOptions {
        columns: 1,
        ..Default::default()
    })
    .unwrap();
    let pages = book.pages().collect::<Vec<_>>();
    let layers: Vec<_> = pages.iter().map(|p| book.annotation_layer(p)).collect();
    assert_eq!(layers.iter().map(|l| l.marks.len()).sum::<usize>(), 25);
    assert!(!layers[0].marks.is_empty() && !layers[1].marks.is_empty());
    assert_eq!(layers[0].glyphs.len(), 5);
    assert!(layers[1..].iter().all(|l| l.glyphs.is_empty()));
    book.remove(1, None).unwrap();
    assert!(book.annotations().is_empty());
    book.undo().unwrap();
    assert_eq!(book.annotations(), &[mark, note]);
    assert!(!book.can_restore());
}

#[test]
fn loading_is_atomic_and_partial_or_stale_edits_do_not_consume_history() {
    let mut book = layout(vec![Block::paragraph("山\u{e0100}聽雨")]);
    let mark = item(0, 7, 10, Dot, "");
    book.load_annotations(vec![mark.clone()]).unwrap();
    for bad in [
        item(0, 0, 3, Circle, ""),
        item(0, 7, 13, Sideline, ""),
        item(0, 7, 10, Brow, "  "),
        item(0, 7, 13, Summary, "分\n行"),
        item(1, 0, 3, Dot, ""),
    ] {
        assert!(book.load_annotations(vec![mark.clone(), bad]).is_err());
    }
    assert_eq!(
        book.annotate(mark.clone(), "雨", true),
        Err(LayoutError::StaleSelection)
    );
    assert_eq!(
        book.replace(item(0, 7, 13, Dot, "").range, "聽雨", "夜"),
        Err(LayoutError::AnnotationConflict)
    );
    assert!(!book.can_undo());
    assert_eq!(book.annotations(), &[mark]);
    assert_eq!(book.source_document().blocks[0].text, "山\u{e0100}聽雨");
    book.replace(item(0, 7, 13, Dot, "").range, "聽雨", "𠗣雨")
        .unwrap();
    assert_eq!(book.annotations()[0].range.end, 11);
    book.undo().unwrap();
    assert_eq!(book.annotations()[0].range.end, 10);
}

#[test]
fn dense_margins_stay_outside_rules_and_summaries_follow_the_work_end() {
    let mut book = layout(vec![
        Block::heading(1, "題"),
        Block::paragraph("雨".repeat(600)),
        Block::heading(1, "新篇"),
    ]);
    book.reconfigure(LayoutOptions {
        top_margin: 50,
        bottom_margin: 50,
        half_rail: true,
        ..Default::default()
    })
    .unwrap();
    let first = book.page(0).unwrap();
    let last = book
        .locate_source(SourcePosition {
            block: 1,
            byte: 1797,
        })
        .unwrap();
    let frontier = book.progress();
    for i in 0..8 {
        book.annotate(
            item(1, i * 3, i * 3 + 3, Brow, "風雨如晦，雞鳴不已"),
            "雨",
            false,
        )
        .unwrap();
    }
    book.annotate(item(0, 0, 3, Summary, &"評".repeat(64)), "題", false)
        .unwrap();
    assert_eq!(book.page(0).unwrap(), first);
    assert_eq!(book.progress(), frontier);
    let top = book.annotation_layer(&first);
    assert_eq!(top.glyphs.len(), 72);
    for (i, a) in top.glyphs.iter().enumerate() {
        assert!(a.y >= 0. && a.y + a.font_size < 34.);
        for b in &top.glyphs[..i] {
            assert!((a.x - b.x).abs() >= a.font_size || (a.y - b.y).abs() >= a.font_size);
        }
    }
    let page = book.page(last).unwrap();
    let bottom = book.annotation_layer(&page);
    assert_eq!(bottom.glyphs.len(), 64);
    assert!(bottom
        .glyphs
        .iter()
        .all(|g| g.y > 744. && g.y + g.font_size < 778. && g.x > 0. && g.x < 550.));
    book.remove(0, None).unwrap();
    assert!(book.annotations().is_empty());
    book.undo().unwrap();
    assert_eq!(book.annotations().len(), 9);
    assert_eq!(
        book.annotations_at(item(1, 99, 102, Dot, "").range, "雨")
            .unwrap()[0]
            .kind,
        Summary
    );
}
