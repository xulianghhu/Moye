use super::*;
use moye_model::{Document, Lane, LayoutOptions};

fn session(text: &[&str], columns: u16) -> LayoutSession {
    LayoutSession::new_with_chapter_flow(
        Document {
            blocks: text.iter().map(|s| Block::paragraph(*s)).collect(),
            ..Default::default()
        },
        LayoutOptions {
            columns,
            ..Default::default()
        },
        true,
    )
    .unwrap()
}

fn select(block: usize, start: usize, word: &str) -> SourceRange {
    SourceRange {
        block,
        start,
        end: start + word.len(),
    }
}

fn start(start: StartRule) -> FlowChoice {
    FlowChoice {
        start,
        ..Default::default()
    }
}

fn layer(layer: ReadingLayer) -> FlowChoice {
    FlowChoice {
        paragraph: ParagraphFlow {
            layer,
            keep_next: false,
        },
        ..Default::default()
    }
}

#[test]
fn stanza_aligns_after_conversion_replacement_reflow_and_undo() {
    let a = "㓆少年聽雨歌樓上，紅燭昏羅帳。壯年聽雨客舟中，江闊雲低斷雁叫西風。";
    let b = "而今聽雨僧廬下";
    let text = format!("{a}{b}。");
    let mut s = session(&[&text], 5);
    let range = select(0, a.len(), b);
    s.set_flow(range, b, start(StartRule::Column)).unwrap();
    for size in [29.5, 36., 14.] {
        s.reconfigure(LayoutOptions {
            font_size: size,
            traditional: true,
            ..s.options()
        })
        .unwrap();
        let p = s.page(0).unwrap();
        let g = p.glyphs.iter().find(|g| g.text == "而").unwrap();
        assert_ne!(g.column, 0);
        assert_eq!(p.glyphs[0].y, g.y);
        assert_eq!(s.source_range(g.source).start, a.len());
    }
    s.replace(select(0, 0, "㓆"), "㓆", "𠗣山").unwrap();
    assert_eq!(s.flow_settings().starts[0].0.byte, a.len() + 4);
    assert_eq!(
        s.replace(select(0, a.len() + 1, "。而"), "。而", "山"),
        Err(LayoutError::PartialFlow)
    );
    s.undo().unwrap();
    assert_eq!(s.source_document().blocks[0].text, text);
    s.set_flow(range, b, start(StartRule::Lower)).unwrap();
    let p = s.page(0).unwrap();
    let g = p.glyphs.iter().find(|g| g.text == "而").unwrap();
    assert_eq!(g.y, 65. + 2. * s.body_pitch());
    s.set_flow(range, b, FlowChoice::default()).unwrap();
    assert!(s.flow_settings().starts.is_empty());
    s.undo().unwrap();
    assert_eq!(s.flow_choice(range, b).unwrap().start, StartRule::Lower);
    s.restore().unwrap();
    assert_eq!(s.flow_settings(), &FlowSettings::default());
}

#[test]
fn lowered_gloss_respects_the_remaining_cells_of_a_short_grid() {
    let mut s = session(&[&"注".repeat(70)], 1);
    s.reconfigure(LayoutOptions {
        grid_rows: 10,
        top_margin: 79,
        bottom_margin: 99,
        ..s.options()
    })
    .unwrap();
    let mut choice = layer(ReadingLayer::Gloss);
    choice.start = StartRule::Lower;
    s.set_flow(select(0, 0, "注"), "注", choice).unwrap();
    let pages: Vec<_> = s.pages().take(4).collect();
    assert_eq!(pages.len(), 2);
    assert_eq!(pages[0].glyphs.len(), 32);
    assert_eq!(pages[0].glyphs[0].y, 199.0);
    assert_eq!(pages[1].glyphs[0].y, 79.0);
    assert_eq!(pages[1].glyphs.len(), 38);
    assert!(pages
        .iter()
        .flat_map(|p| &p.glyphs)
        .all(|g| g.y + g.advance <= 679.001));
}

#[test]
fn leaf_gaps_are_addressable_but_never_own_text() {
    let mut s = session(&["甲乙丙"], 2);
    let b = select(0, 3, "乙");
    s.set_flow(b, "乙", start(StartRule::Page)).unwrap();
    assert_eq!(s.page(1).unwrap().glyphs[0].text, "乙");
    s.set_flow(b, "乙", start(StartRule::Leaf)).unwrap();
    let at = SourcePosition { block: 0, byte: 3 };
    assert!(s.page(1).unwrap().glyphs.is_empty());
    assert_eq!(s.locate_if_ready(at), Ok(None));
    assert_eq!(s.locate_source(at), Ok(2));
    assert_eq!(s.locate_if_ready(at), Ok(Some(2)));
    assert!(s.page(1).unwrap().glyphs.is_empty());
    assert_eq!(s.remove(1, None), Err(LayoutError::EmptyFace));
    s.set_first_verso(true);
    assert_eq!(s.locate_source(at), Ok(1));
    s.set_flow(select(0, 0, "甲"), "甲", start(StartRule::Leaf))
        .unwrap();
    assert_eq!(s.locate_source(at), Ok(3));
    assert_eq!(
        s.pages()
            .flat_map(|p| p.glyphs)
            .map(|g| g.text)
            .collect::<String>(),
        "甲乙丙"
    );
}

#[test]
fn keep_probes_one_page_and_yields_to_explicit_breaks() {
    let mut s = session(&["前", "甲", "乙", "後"], 2);
    let mut choice = FlowChoice::default();
    choice.paragraph.keep_next = true;
    s.set_flow(select(1, 0, "甲"), "甲", choice).unwrap();
    assert_eq!(s.page(0).unwrap().glyphs.len(), 1);
    assert_eq!(s.page(1).unwrap().glyphs.len(), 2);
    s.set_flow(select(2, 0, "乙"), "乙", start(StartRule::Page))
        .unwrap();
    assert_eq!(s.page(0).unwrap().glyphs.len(), 2);
    s.set_flow(select(2, 0, "乙"), "乙", choice).unwrap();
    s.reconfigure(LayoutOptions {
        columns: 3,
        ..s.options()
    })
    .unwrap();
    assert_eq!(s.page(1).unwrap().glyphs.len(), 3);
    let mut s = session(&["前", &"甲".repeat(500), "乙"], 2);
    s.set_flow(select(1, 0, "甲"), "甲", choice).unwrap();
    assert!(s.page(0).unwrap().glyphs.len() > 1);
    assert_eq!(
        s.pages().take(50).map(|p| p.glyphs.len()).sum::<usize>(),
        502
    );
}

#[test]
fn long_double_rows_keep_links_and_never_split_the_marker() {
    let text = format!("[1]{}。", "山水".repeat(260));
    let mut s = session(&["甲[1]。", &text, "次"], 1);
    s.set_flow(select(1, 3, "山"), "山", layer(ReadingLayer::Gloss))
        .unwrap();
    let mut choice = layer(ReadingLayer::Gloss);
    choice.start = StartRule::Lower;
    s.set_flow(select(1, 9, "山"), "山", choice).unwrap();
    s.reconfigure(LayoutOptions {
        font_size: 36.,
        top_margin: 100,
        bottom_margin: 100,
        ..s.options()
    })
    .unwrap();
    let pages: Vec<_> = s.pages().take(40).collect();
    assert!(pages.len() > 5);
    assert_eq!(pages.iter().flat_map(|p| s.note_links(p)).count(), 2);
    let glyphs: Vec<_> = pages
        .iter()
        .flat_map(|p| &p.glyphs)
        .filter(|g| g.source.block == 1)
        .collect();
    assert_eq!(
        glyphs.iter().map(|g| g.text.as_str()).collect::<String>(),
        text
    );
    assert!(glyphs.iter().all(|g| g.y + g.advance <= 678.001));
    s.set_canon_only(true).unwrap();
    assert_eq!(s.note_pairs(), 0);
    s.set_canon_only(false).unwrap();
    assert_eq!(s.note_pairs(), 1);
}

#[test]
fn editing_cannot_leave_a_start_in_a_newly_formed_marker() {
    let mut s = session(&["甲[山1]。", "[1]乙。"], 4);
    s.set_flow(select(0, 4, "山"), "山", start(StartRule::Column))
        .unwrap();
    s.set_flow(select(0, 7, "1"), "1", start(StartRule::Column))
        .unwrap();
    let original = s.page(0).unwrap();
    assert_eq!(
        s.replace(select(0, 4, "山"), "山", "2"),
        Err(LayoutError::ProtectedMarker)
    );
    assert_eq!(s.remove(0, Some(1)), Err(LayoutError::ProtectedMarker));
    assert_eq!(s.page(0).unwrap(), original);
    s.undo().unwrap();
    assert_eq!(s.flow_settings().starts.len(), 1);
}

#[test]
fn manual_layers_override_inference_and_survive_hidden_deletion() {
    let mut s = session(&["經", "注文小字", "疏", "次經", "末"], 4);
    let raw = s.source_document().clone();
    for (i, (word, kind)) in [
        ("經", ReadingLayer::Canon),
        ("注", ReadingLayer::Gloss),
        ("疏", ReadingLayer::Commentary),
    ]
    .into_iter()
    .enumerate()
    {
        s.set_flow(select(i, 0, word), word, layer(kind)).unwrap();
    }
    let page = s.page(0).unwrap();
    assert_eq!(page.glyphs[0].font_size, 29.5);
    assert_eq!(page.glyphs[1].lane, Lane::GlossRight);
    assert_eq!(page.glyphs[4].lane, Lane::GlossLeft);
    assert_eq!(page.glyphs[4].font_size, 14.);
    assert_eq!(page.glyphs[5].column, 2);
    assert_eq!(page.glyphs[5].y, 65. + 2. * s.body_pitch());
    s.set_canon_only(true).unwrap();
    let hidden = SourcePosition { block: 1, byte: 0 };
    assert_eq!(s.locate_source(hidden), Err(LayoutError::HiddenSource));
    assert_eq!(s.locate_retained(hidden).unwrap().1.block, 3);
    let saved = s.flow_settings().clone();
    s.remove_columns((0, 0), (0, 1)).unwrap();
    assert_eq!(s.source_document().blocks[0].text, "注文小字");
    assert_eq!(s.document().blocks[0].text, "末");
    s.undo().unwrap();
    assert_eq!(s.flow_settings(), &saved);
    s.set_canon_only(false).unwrap();
    assert_eq!(s.page(0).unwrap(), page);
    assert_eq!(s.source_document(), &raw);
}

#[test]
fn invalid_or_conflicting_settings_are_atomic() {
    let mut s = session(&["山\u{e0100}水"], 1);
    let range = select(0, 7, "水");
    assert_eq!(
        s.set_flow(range, "木", start(StartRule::Leaf)),
        Err(LayoutError::StaleSelection)
    );
    let at = SourcePosition { block: 0, byte: 7 };
    let mut settings = FlowSettings {
        starts: vec![(at, StartRule::Leaf)],
        ..Default::default()
    };
    s.load_flow_settings(settings.clone()).unwrap();
    assert!(!s.can_undo());
    let page = s.page(0).unwrap();
    settings.starts.push((at, StartRule::Column));
    assert_eq!(
        s.load_flow_settings(settings.clone()),
        Err(LayoutError::InvalidFlow)
    );
    settings.starts.pop();
    settings.starts[0].0.byte = 3;
    assert_eq!(
        s.load_flow_settings(settings),
        Err(LayoutError::InvalidSource)
    );
    assert_eq!(s.page(0).unwrap(), page);
    s.set_flow(range, "水", layer(ReadingLayer::Gloss)).unwrap();
    assert_eq!(s.set_canon_only(true), Err(LayoutError::EmptyCanon));
    assert!(!s.flow_settings().canon_only);
}
