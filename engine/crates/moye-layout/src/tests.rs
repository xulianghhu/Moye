use super::*;
use moye_model::{Block, Glyph, Lane, Punctuation, SourceRange};
use unicode_segmentation::UnicodeSegmentation;

fn session(blocks: Vec<Block>, options: LayoutOptions) -> LayoutSession {
    LayoutSession::new(
        Document {
            blocks,
            ..Document::default()
        },
        options,
    )
    .unwrap()
}

fn edition(blocks: Vec<Block>, options: LayoutOptions) -> LayoutSession {
    LayoutSession::new_with_chapter_flow(
        Document {
            blocks,
            ..Document::default()
        },
        options,
        true,
    )
    .unwrap()
}

fn text<'a>(glyphs: impl Iterator<Item = &'a Glyph>) -> String {
    glyphs.map(|g| g.text.as_str()).collect()
}

fn near(a: f32, b: f32) {
    assert!((a - b).abs() < 0.001, "{a} != {b}");
}

#[test]
fn woodblock_grid_fills_the_first_column_and_tracks_original_bytes() {
    let source = format!("{}末", "山，川。".repeat(100));
    let options = LayoutOptions {
        columns: 10,
        grid_rows: 20,
        font_size: 24.0,
        punctuation: Punctuation::Plain,
        half_rail: true,
        ..Default::default()
    };
    let mut book = edition(vec![Block::paragraph(&source)], options);
    let first = book.page(0).unwrap();
    for column in 0..10 {
        let cells: Vec<_> = first
            .glyphs
            .iter()
            .filter(|g| g.column == column && !g.hidden)
            .collect();
        assert_eq!(cells.len(), 20);
        for (i, g) in cells.iter().enumerate() {
            near(g.x, 473.75 - (f32::from(column) + 0.5) * 45.1);
            near(g.y, 65.0 + i as f32 * 32.4);
            near(g.advance, 32.4);
            near(g.font_size, 24.0);
        }
    }
    let last = book.page(1).unwrap();
    assert_eq!(text(last.glyphs.iter()), "末");
    near(last.glyphs[0].x, 527.25 - 45.1 / 2.0);
    let anchor = SourcePosition {
        block: 0,
        byte: source.len() - "末".len(),
    };
    assert_eq!(book.locate(anchor), Ok(1));
    book.reconfigure(LayoutOptions {
        grid_rows: 0,
        ..options
    })
    .unwrap();
    assert_eq!(book.locate(anchor), Ok(0));
    assert_eq!(text(book.page(0).unwrap().glyphs.iter()), source);
}

#[test]
fn woodblock_glosses_reserve_whole_cells_and_dense_columns_do_not_drift() {
    let mut options = LayoutOptions {
        columns: 1,
        grid_rows: 20,
        punctuation: Punctuation::Plain,
        ..Default::default()
    };
    let mut book = session(vec![Block::paragraph("甲【天地玄黃宇】乙，丙")], options);
    let page = book.page(0).unwrap();
    let visible = |lane| {
        page.glyphs
            .iter()
            .filter(move |g| !g.hidden && g.lane == lane)
    };
    assert_eq!(text(visible(Lane::GlossRight)), "天地玄");
    assert_eq!(text(visible(Lane::GlossLeft)), "黃宇");
    near(visible(Lane::GlossLeft).next().unwrap().y, 65.0 + 32.4);
    near(
        visible(Lane::GlossRight).nth(2).unwrap().y,
        65.0 + 2.0 * 32.4,
    );
    near(visible(Lane::Main).nth(1).unwrap().y, 65.0 + 3.0 * 32.4);
    near(visible(Lane::Main).nth(2).unwrap().y, 65.0 + 4.0 * 32.4);

    for rows in 10..=46 {
        options.grid_rows = rows;
        options.top_margin = 95;
        options.bottom_margin = 100;
        let mut book = session(vec![Block::paragraph("日".repeat(47))], options);
        let page = book.page(0).unwrap();
        assert_eq!(page.glyphs.len(), usize::from(rows));
        let last = page.glyphs.last().unwrap();
        assert!(last.font_size < last.advance);
        near(last.y + last.advance, 678.0);
    }
    for rows in [9, 47] {
        options.grid_rows = rows;
        assert_eq!(book.reconfigure(options), Err(LayoutError::InvalidOptions));
    }
}

#[test]
fn woodblock_markers_share_a_cell_and_long_glosses_continue_on_the_grid() {
    let source = format!("水[1]月【{}】星", "注".repeat(83));
    let mut book = session(
        vec![Block::paragraph(&source), Block::paragraph("[1]釋文。")],
        LayoutOptions {
            columns: 1,
            grid_rows: 10,
            punctuation: Punctuation::Plain,
            ..Default::default()
        },
    );
    let pages: Vec<_> = book.pages().collect();
    let glyphs = || {
        pages
            .iter()
            .flat_map(|p| &p.glyphs)
            .filter(|g| g.source.block == 0)
    };
    assert_eq!(text(glyphs()), source);
    let link = book.note_links(&pages[0])[0];
    near(link.y + link.height, 65.0 + 2.0 * 64.8);
    near(
        glyphs().find(|g| g.text == "月").unwrap().y,
        link.y + link.height,
    );
    assert!(glyphs().all(|g| g.y + g.advance <= 713.001));
    for page in &pages[1..=2] {
        assert_eq!(page.glyphs.iter().filter(|g| !g.hidden).count(), 40);
        assert!(page.glyphs.iter().all(|g| g.lane != Lane::Main));
    }
    near(glyphs().next_back().unwrap().y, 65.0 + 64.8);
}

#[test]
fn original_grid_widths_and_forbidden_edges() {
    for (source, second) in [
        (format!("{}，月", "山".repeat(21)), "山，月"),
        (format!("{}《川》", "山".repeat(20)), "《川》"),
    ] {
        let page = session(vec![Block::paragraph(&source)], LayoutOptions::default())
            .page(0)
            .unwrap();
        assert_eq!(text(page.glyphs.iter()), source);
        assert_eq!(text(page.glyphs.iter().filter(|g| g.column == 1)), second);
        near(page.glyphs[0].x, 503.0);
        near(page.glyphs[0].y, 65.0);
        near(page.glyphs.last().unwrap().x, 462.0);
        if let Some(comma) = page.glyphs.iter().find(|g| g.text == "，") {
            near(comma.advance, 9.541406);
        }
    }
}

#[test]
fn title_waves_follow_only_the_work_across_columns_and_exclude_note_links() {
    let long = "江山".repeat(26);
    for punctuation in [
        Punctuation::Original,
        Punctuation::Vermilion,
        Punctuation::Plain,
    ] {
        let options = LayoutOptions {
            columns: 2,
            punctuation,
            ..Default::default()
        };
        let mut book = edition(
            vec![
                Block::heading(1, "卷一"),
                Block::heading(2, "卷一-二【山行】李白"),
                Block::paragraph("清晨發遠途。"),
                Block::heading(2, format!("{long}【又題】[1]")),
                Block::paragraph("山行江山。"),
                Block::paragraph("[1] 此為題注。"),
            ],
            options,
        );
        let before = book.pages().collect::<Vec<_>>();
        let outline = book.outline();
        assert_eq!(book.note_pairs(), 1);
        assert!(before.iter().flat_map(|p| &p.glyphs).all(|g| !g.wave));
        book.reconfigure(LayoutOptions {
            title_wave: true,
            ..options
        })
        .unwrap();
        let mut after = book.pages().collect::<Vec<_>>();
        let waves = text(after.iter().flat_map(|p| &p.glyphs).filter(|g| g.wave));
        assert_eq!(waves, format!("山行{long}"));
        assert_eq!(book.outline(), outline);
        for page in &mut after {
            for g in &mut page.glyphs {
                g.wave = false;
            }
        }
        assert_eq!(after, before);
    }
}

#[test]
fn explicit_names_survive_conversion_and_never_match_another_occurrence() {
    let raw = "㓆王維與王維，山\u{e0100}水";
    let options = LayoutOptions {
        traditional: true,
        omit_copyright: true,
        ..Default::default()
    };
    let mut book = LayoutSession::new_with_copyright_ranges(
        Document {
            blocks: vec![Block::paragraph("版權"), Block::paragraph(raw)],
            ..Default::default()
        },
        options,
        true,
        std::iter::once(0..1).collect(),
    )
    .unwrap();
    let before = book.page(0).unwrap();
    let anchor = SourceRange {
        block: 1,
        start: 3,
        end: 9,
    };
    let range = |start, end| SourceRange {
        block: 1,
        start,
        end,
    };
    book.set_name(anchor, true).unwrap();
    for invalid in [range(4, 9), range(3, 3), range(3, 21), range(21, 24)] {
        assert!(book.set_name(invalid, true).is_err());
    }
    let mut marked = book.page(0).unwrap();
    let names: Vec<_> = marked.glyphs.iter().filter(|g| g.name_line).collect();
    assert_eq!(names.len(), 2);
    assert_eq!(names[0].source.start, 4);
    assert_eq!(book.source_range(names[0].source).start, 3);
    for g in &mut marked.glyphs {
        g.name_line = false;
    }
    assert_eq!(marked, before);
    book.reconfigure(LayoutOptions::default()).unwrap();
    let plain = book.page(0).unwrap();
    assert_eq!(text(plain.glyphs.iter().filter(|g| g.name_line)), "王維");
    assert_eq!(book.source_document().blocks[1].text, raw);
    book.set_name(anchor, false).unwrap();
    assert!(book.page(0).unwrap().glyphs.iter().all(|g| !g.name_line));
}

#[test]
fn names_move_with_disjoint_page_cuts_and_undo_keeps_later_marks() {
    let mut book = session(
        vec![
            Block::paragraph("甲"),
            Block::paragraph(format!(
                "{}京{}洛{}川",
                "一".repeat(19),
                "二".repeat(20),
                "三".repeat(20)
            )),
            Block::paragraph("乙丙"),
        ],
        LayoutOptions {
            columns: 1,
            ..Default::default()
        },
    );
    let at = |block, start| SourceRange {
        block,
        start,
        end: start + 3,
    };
    for range in [at(0, 0), at(1, 57), at(1, 120), at(1, 183), at(2, 0)] {
        book.set_name(range, true).unwrap();
    }
    let marked = |book: &mut LayoutSession| {
        book.pages()
            .flat_map(|p| p.glyphs)
            .filter(|g| g.name_line)
            .map(|g| g.text)
            .collect::<String>()
    };
    assert_eq!(marked(&mut book), "甲京洛川乙");
    book.remove_pages([0..=1, 3..=3]).unwrap();
    assert_eq!(marked(&mut book), "洛乙");
    book.set_name(at(1, 0), false).unwrap();
    book.set_name(at(1, 3), true).unwrap();
    book.undo().unwrap();
    assert_eq!(marked(&mut book), "甲京洛川丙");
    book.remove(0, Some(0)).unwrap();
    book.remove(0, Some(0)).unwrap();
    assert_eq!(marked(&mut book), "洛川丙");
    book.restore().unwrap();
    assert_eq!(marked(&mut book), "甲京洛川丙");
}

#[test]
fn plain_body_hides_stops_without_losing_markers_or_verse_breaks() {
    let source = "客曰：「三」【注，見《甲》】值3.14[1]。";
    let mut book = session(
        vec![
            Block::paragraph(source),
            Block::paragraph("[1]釋文。"),
            Block::paragraph("山高雲未盡，水遠日初斜。松影落溪上，濤聲入客家。"),
        ],
        LayoutOptions {
            punctuation: Punctuation::Plain,
            ..Default::default()
        },
    );
    let page = book.page(0).unwrap();
    let first = || page.glyphs.iter().filter(|g| g.source.block == 0);
    assert_eq!(text(first()), source);
    assert_eq!(text(first().filter(|g| !g.hidden)), "客曰三注見甲值3.14[1]");
    assert!(first()
        .filter(|g| g.hidden)
        .all(|g| g.advance == 0.0 && !g.wave));
    assert_eq!(book.note_links(&page).len(), 2);
    let stops = book.proof_stops(&page);
    assert_eq!(
        text(
            stops
                .iter()
                .map(|&i| &page.glyphs[i])
                .filter(|g| g.source.block == 0)
        ),
        "：，。"
    );
    let verse = page.glyphs.iter().filter(|g| g.source.block == 2);
    let start = verse.clone().next().unwrap().column;
    assert_eq!(
        text(verse.filter(|g| g.column == start)),
        "山高雲未盡，水遠日初斜。"
    );
}

#[test]
fn custom_margins_follow_type_glosses_and_stamps_not_printed_contents() {
    let options = LayoutOptions {
        top_margin: 100,
        bottom_margin: 95,
        columns: 3,
        ..Default::default()
    };
    let mut book = edition(
        vec![
            Block::heading(1, "首篇"),
            Block::paragraph(format!("山【{}】{}", "注".repeat(127), "川".repeat(180))),
            Block::paragraph("注釋：校勘記。"),
        ],
        options,
    );
    let mut seals = 0;
    for page in book.pages().collect::<Vec<_>>() {
        for g in &page.glyphs {
            assert!(g.y >= 100.0 && g.y + g.advance <= 683.001);
        }
        for seal in book.stamps(&page) {
            near(seal.y, 100.0);
            seals += 1;
        }
    }
    assert_eq!(seals, 1);
    let first = book.page(0);
    assert_eq!(
        book.reconfigure(LayoutOptions {
            top_margin: 49,
            ..options
        }),
        Err(LayoutError::InvalidOptions)
    );
    assert_eq!(book.page(0), first);
    let mut contents = LayoutSession::new_contents(
        Document {
            blocks: vec![Block::paragraph("目錄")],
            ..Default::default()
        },
        options,
    )
    .unwrap();
    near(contents.page(0).unwrap().glyphs[0].y, 65.0);
}

#[test]
fn wood_quotes_are_searchable_but_do_not_move_text_or_color_decimals() {
    let options = LayoutOptions {
        punctuation: Punctuation::Vermilion,
        ..LayoutOptions::default()
    };
    let quoted = "客曰：「『山』、水」，“雲”。甲\"乙\"丙'丁'。He's與John’s，3.14。".repeat(12);
    let plain = "客曰：山、水，雲。甲乙丙丁。He's與John’s，3.14。".repeat(12);
    let render = |s: &str| {
        session(vec![Block::paragraph(s)], options)
            .pages()
            .flat_map(|p| p.glyphs)
            .collect::<Vec<_>>()
    };
    let glyphs = render(&quoted);
    assert_eq!(text(glyphs.iter()), quoted);
    assert!(glyphs.iter().filter(|g| g.hidden).all(|g| g.advance == 0.0));
    assert!(glyphs.iter().any(|g| g.text == "，" && g.vermilion));
    assert!(glyphs.iter().all(|g| g.text != "." || !g.vermilion));
    let visible = |v: Vec<Glyph>| {
        v.into_iter()
            .filter(|g| !g.hidden)
            .map(|g| (g.text, g.column, g.x, g.y, g.advance))
            .collect::<Vec<_>>()
    };
    assert_eq!(visible(glyphs), visible(render(&plain)));
}

#[test]
fn heading_and_paragraph_metrics_only_count_visible_ink() {
    let options = LayoutOptions {
        punctuation: Punctuation::Vermilion,
        ..LayoutOptions::default()
    };
    let title = format!("「{}【小記、附後】」", "山".repeat(18));
    let page = session(
        vec![
            Block::heading(2, &title),
            Block::heading(2, "雲山、記【12】"),
            Block::heading(2, "卷一【小記】"),
            Block::heading(2, "卷一-二【篇名】"),
            Block::paragraph(format!("{}(注，、、、)。", "山".repeat(19))),
        ],
        options,
    )
    .page(0)
    .unwrap();
    let block = |i| page.glyphs.iter().filter(move |g| g.source.block == i);
    assert_eq!(text(block(0)), title);
    assert_eq!(text(block(0).filter(|g| g.hidden)), "「【】」");
    near(block(0).find(|g| g.text == "山").unwrap().font_size, 28.0);
    let small = block(0).find(|g| g.text == "小").unwrap();
    near(small.font_size, 15.4);
    near(small.y, 617.64);
    near(block(0).next_back().unwrap().font_size, small.font_size);
    assert_eq!(text(block(0).filter(|g| g.vermilion)), "、");
    assert!(block(1).all(|g| !g.vermilion && !g.hidden));
    assert_eq!(text(block(2).filter(|g| g.hidden)), "【】");
    assert!(block(3).all(|g| !g.hidden && g.font_size == 28.0));
    near(block(4).next().unwrap().y, 65.0);
}

#[test]
fn wood_face_follows_the_measured_title_run_not_the_whole_heading() {
    let mut layout = session(
        vec![
            Block::heading(2, "《詩》"),
            Block::heading(2, "卷一-二【篇名】"),
            Block::heading(2, "題【見《詩》】"),
            Block::paragraph("《詩》，3.14。"),
        ],
        LayoutOptions {
            punctuation: Punctuation::Vermilion,
            ..LayoutOptions::default()
        },
    );
    let page = layout.page(0).unwrap();
    let glyphs = &page.glyphs;
    assert!(glyphs
        .iter()
        .filter(|g| g.source.block < 2)
        .all(|g| !g.wood));
    assert_eq!(text(glyphs.iter().filter(|g| g.wood)), "【《》】《》，。");
    assert_eq!(text(glyphs.iter().filter(|g| g.hidden)), "【】");
    assert_eq!(text(glyphs.iter().filter(|g| g.vermilion)), "，。");
    layout.reconfigure(LayoutOptions::default()).unwrap();
    assert!(layout.page(0).unwrap().glyphs.iter().all(|g| !g.wood));
}

#[test]
fn inferred_regular_verse_breaks_after_each_pair_even_at_a_semicolon() {
    let poem = "風起山雲動，石間泉水清；日斜林下靜，溪上晚舟明。";
    let page = session(
        vec![Block::paragraph(format!("「{poem}」"))],
        LayoutOptions {
            punctuation: Punctuation::Vermilion,
            ..LayoutOptions::default()
        },
    )
    .page(0)
    .unwrap();
    assert_eq!(
        text(page.glyphs.iter().filter(|g| g.column == 0)),
        "「風起山雲動，石間泉水清；"
    );
    assert_eq!(
        text(page.glyphs.iter().filter(|g| g.column == 1)),
        "日斜林下靜，溪上晚舟明。」"
    );
    assert!(page
        .glyphs
        .iter()
        .all(|g| g.kind == BlockKind::Verse && g.font_size == 29.5));
}

#[test]
fn short_gloss_keeps_both_lanes_and_trailing_stop_in_one_column() {
    for pair in [("【", "】"), ("（", "）"), ("(", ")"), ("〔", "〕")] {
        for count in 14..=23 {
            let source = format!(
                "{}{}此即舊，時渡口{}。忽有聲。",
                "柳".repeat(count),
                pair.0,
                pair.1
            );
            let options = LayoutOptions {
                punctuation: Punctuation::Vermilion,
                ..LayoutOptions::default()
            };
            let page = session(vec![Block::paragraph(&source)], options)
                .page(0)
                .unwrap();
            assert_eq!(text(page.glyphs.iter()), source);
            let small: Vec<_> = page
                .glyphs
                .iter()
                .filter(|g| g.lane != Lane::Main && !g.hidden)
                .collect();
            assert_eq!(
                text(small.iter().copied().filter(|g| g.lane == Lane::GlossRight)),
                "此即舊"
            );
            assert_eq!(
                text(small.iter().copied().filter(|g| g.lane == Lane::GlossLeft)),
                "時渡口"
            );
            let stop = page.glyphs.iter().find(|g| g.vermilion).unwrap();
            assert!(small.iter().all(|g| g.column == stop.column));
            near(small[0].x - stop.x, 8.1);
            near(stop.x - small[3].x, 8.1);
            near(small[0].y, small[3].y);
            near(stop.y, small[5].y + small[5].advance + 2.0);
        }
    }
}

#[test]
fn nested_and_multi_page_annotations_keep_wave_and_source_order() {
    let title = "山水、".repeat(88);
    let source = format!("亭（舊名（聽雨），今題《{title}》）臨水。");
    let mut options = LayoutOptions {
        columns: 1,
        punctuation: Punctuation::Vermilion,
        ..LayoutOptions::default()
    };
    let mut layout = session(vec![Block::paragraph(&source)], options);
    let second = layout.page(1).unwrap();
    assert!(second
        .glyphs
        .iter()
        .any(|g| g.wave && g.lane == Lane::GlossRight));
    assert!(second
        .glyphs
        .iter()
        .any(|g| g.wave && g.lane == Lane::GlossLeft));
    let all: Vec<_> = layout.pages().flat_map(|p| p.glyphs).collect();
    assert_eq!(text(all.iter()), source);
    assert_eq!(text(all.iter().filter(|g| g.wave)), "山水".repeat(88));
    assert_eq!(
        text(all.iter().filter(|g| !g.hidden)),
        format!("亭舊名聽雨今題{}臨水。", "山水".repeat(88))
    );
    options.punctuation = Punctuation::Original;
    layout.reconfigure(options).unwrap();
    assert!(layout
        .pages()
        .flat_map(|p| p.glyphs)
        .all(|g| !g.wave && !g.hidden));
}

#[test]
fn chapters_keep_headings_with_couplets_and_lyrics_start_new_stanzas() {
    let poem = "風起山雲動，石間泉水清。日斜林下靜，溪上晚舟明。";
    let mut layout = session(
        vec![
            Block::paragraph("引"),
            Block::heading(2, "題名"),
            Block::paragraph(poem),
            Block::heading(1, "詞"),
            Block::paragraph("遠岸斜陽。　小舟歸去。"),
            Block::heading(1, "後記"),
            Block::paragraph("尋常一段。"),
        ],
        LayoutOptions {
            columns: 3,
            ..LayoutOptions::default()
        },
    );
    assert_eq!(text(layout.page(0).unwrap().glyphs.iter()), "引");
    let page = layout.page(1).unwrap();
    let heading = &page.glyphs[0];
    near(heading.y, 96.0);
    near(heading.font_size, 28.0);
    assert_eq!(
        text(page.glyphs.iter().filter(|g| g.column == 1)),
        "風起山雲動，石間泉水清。"
    );
    assert!(page
        .glyphs
        .iter()
        .filter(|g| g.column > 0)
        .all(|g| g.kind == BlockKind::Verse));
    let lyric = layout.page(2).unwrap();
    let second = lyric.glyphs.iter().find(|g| g.text == "小").unwrap();
    assert_eq!((second.kind, second.column), (BlockKind::Lyric, 2));
    near(second.y, 104.0);
    let last = layout.page(3).unwrap();
    assert_eq!(last.glyphs.last().unwrap().kind, BlockKind::Paragraph);
    assert_eq!(layout.locate(SourcePosition { block: 3, byte: 0 }), Ok(2));
    assert_eq!(layout.document().outline().len(), 3);
    let explicit = Block {
        text: poem.into(),
        kind: BlockKind::Verse,
        level: 0,
    };
    let mut manual = session(
        vec![Block::paragraph(poem), explicit],
        LayoutOptions {
            smart: false,
            ..LayoutOptions::default()
        },
    );
    assert!(manual.has_poetry());
    let rendered = manual.page(0).unwrap();
    assert_eq!(rendered.glyphs[0].kind, BlockKind::Paragraph);
    assert_eq!(rendered.glyphs.last().unwrap().kind, BlockKind::Verse);
}

#[test]
fn poetry_query_follows_the_printed_view_without_advancing_it() {
    let mut options = LayoutOptions::default();
    let mut book = LayoutSession::new_with_copyright_ranges(
        Document {
            blocks: vec![
                Block::paragraph("溪山小記。"),
                Block::paragraph("「風起山雲動，石間泉水清。日斜林下靜，溪上晚舟明。」"),
            ],
            ..Default::default()
        },
        options,
        true,
        std::iter::once(1..2).collect(),
    )
    .unwrap();
    assert!(!book.has_poetry());
    options.punctuation = Punctuation::Vermilion;
    book.reconfigure(options).unwrap();
    assert!(book.has_poetry());
    assert_eq!(book.sample_pages().poetry.unwrap().source.block, 1);
    assert_eq!(book.progress().ready_pages, 0);
    options.omit_copyright = true;
    book.reconfigure(options).unwrap();
    assert!(!book.has_poetry());
    assert!(book.sample_pages().poetry.is_none());
    options.omit_copyright = false;
    options.smart = false;
    book.reconfigure(options).unwrap();
    assert!(!book.has_poetry());
    assert_eq!(book.progress().ready_pages, 0);
}

#[test]
fn sample_pages_probe_only_the_opening_and_include_measured_but_unrendered_pages() {
    let mut blocks = vec![Block::paragraph("正文。"); 12];
    blocks[7] = Block::paragraph("甲【異本】。");
    blocks[8] = Block {
        kind: BlockKind::Note,
        ..Block::paragraph("一本作乙。")
    };
    blocks[9] = Block {
        kind: BlockKind::Lyric,
        ..Block::paragraph("潮生江岸。")
    };
    let options = LayoutOptions {
        columns: 1,
        smart: false,
        ..Default::default()
    };
    let mut book = session(blocks.clone(), options);
    book.page(0).unwrap();
    let progress = book.progress();
    let opening = book.sample_pages();
    assert_eq!(opening.checked_pages, 8);
    let gloss = opening.gloss.unwrap();
    assert_eq!(gloss.index, 7);
    assert_eq!(book.locate_if_ready(gloss.source), Ok(None));
    assert_eq!((opening.notes, opening.poetry), (None, None));
    assert_eq!(book.remove(12, None), Err(LayoutError::InvalidPage));
    assert_eq!(book.sample_pages(), opening);
    assert_eq!(book.progress(), progress);

    book.page(10).unwrap();
    let found = book.sample_pages();
    assert_eq!(found.checked_pages, 11);
    assert_eq!(found.gloss, Some(gloss));
    for (hit, index) in [(found.notes, 8), (found.poetry, 9)] {
        let hit = hit.unwrap();
        assert_eq!(hit.index, index);
        assert_eq!(book.locate_if_ready(hit.source), Ok(Some(index)));
    }
    book.remove(7, None).unwrap();
    let cut = book.sample_pages();
    assert!(cut.gloss.is_none());
    assert_eq!(cut.notes.unwrap().source.block, 7);
    book.undo().unwrap();
    assert_eq!(book.sample_pages(), opening);
    let wide = LayoutOptions {
        columns: 2,
        ..options
    };
    book.reconfigure(wide).unwrap();
    let reflow = book.sample_pages();
    assert_eq!(reflow.gloss.unwrap().index, 3);
    assert_eq!(reflow.notes.unwrap().index, 4);
    assert_eq!(reflow.poetry.unwrap().index, 4);
    assert!(book.pages().eq(session(blocks, wide).pages()));
}

#[test]
fn sample_pages_distinguish_annotations_from_other_editorial_type_and_hidden_ink() {
    let options = LayoutOptions {
        columns: 1,
        font_size: 14.0,
        punctuation: Punctuation::Vermilion,
        ..Default::default()
    };
    let mut book = edition(
        vec![
            Block::heading(1, "舊題【小字】"),
            Block::paragraph("題序：其一。"),
            Block::paragraph("說明：故本。"),
            Block::paragraph("段意：續。"),
            Block::paragraph("集評：善。"),
            Block::paragraph("原注：異文。"),
            Block::paragraph("空【，】字"),
            Block::paragraph("「風起山雲動，石間泉水清。日斜林下靜，溪上晚舟明。」"),
        ],
        options,
    );
    let found = book.sample_pages();
    assert_eq!((found.notes, found.gloss), (None, None));
    let poem = found.poetry.unwrap();
    assert_eq!(poem.source, SourcePosition { block: 7, byte: 3 });
    let page = book.page(poem.index).unwrap();
    let first = page.glyphs.iter().find(|g| !g.hidden).unwrap();
    assert_eq!(
        (first.kind, first.source.start),
        (BlockKind::Verse, poem.source.byte)
    );
    book.reconfigure(LayoutOptions {
        smart: false,
        ..options
    })
    .unwrap();
    assert!(book.sample_pages().poetry.is_none());
}

#[test]
fn contents_fill_the_last_column_without_changing_body_keeps() {
    let document = Document {
        blocks: vec![
            Block::paragraph("目錄"),
            Block::heading(2, "篇一"),
            Block::heading(2, "篇二"),
            Block::heading(1, "次卷"),
        ],
        ..Default::default()
    };
    let options = LayoutOptions {
        columns: 2,
        ..Default::default()
    };
    let mut body = LayoutSession::new(document.clone(), options).unwrap();
    let mut contents = LayoutSession::new_contents(document, options).unwrap();
    assert_eq!(text(body.page(0).unwrap().glyphs.iter()), "目錄");
    assert_eq!(text(contents.page(0).unwrap().glyphs.iter()), "目錄篇一");
    assert_eq!(text(contents.page(1).unwrap().glyphs.iter()), "篇二");
    assert_eq!(text(contents.page(2).unwrap().glyphs.iter()), "次卷");
}

#[test]
fn flat_articles_flow_on_demand_without_changing_explicit_heading_breaks() {
    let document = Document {
        blocks: (1..=25)
            .flat_map(|n| {
                [
                    Block::heading(1, format!("第{n}章")),
                    Block::paragraph(format!("正文第{n}章。")),
                ]
            })
            .collect(),
        ..Document::default()
    };
    let options = LayoutOptions::default();
    let mut explicit = LayoutSession::new(document.clone(), options).unwrap();
    assert_eq!(explicit.pages().count(), 25);
    let mut preview =
        LayoutSession::new_with_chapter_flow(document.clone(), options, true).unwrap();
    assert_eq!(preview.progress().ready_pages, 0);
    let first = preview.page(0).unwrap();
    assert_eq!(
        preview.progress(),
        LayoutProgress {
            ready_pages: 1,
            total_pages: None
        }
    );
    assert_eq!(first.glyphs.last().unwrap().column, 9);
    assert_eq!(preview.locate(SourcePosition { block: 20, byte: 0 }), Ok(2));
    assert_eq!(preview.progress().ready_pages, 3);
    assert_eq!(preview.page(0).unwrap(), first);

    let mut export = LayoutSession::new_with_chapter_flow(document, options, true).unwrap();
    for page in export.pages() {
        assert_eq!(preview.page(page.index), Some(page));
    }
    assert_eq!(preview.progress().total_pages, Some(5));
    for block in 0..50 {
        assert_eq!(
            preview.locate(SourcePosition { block, byte: 0 }),
            Ok(block / 10)
        );
    }
}

#[test]
fn chapter_flow_respects_volume_boundaries_and_reindexes_nested_chapters_after_edits() {
    let layout = |blocks| {
        LayoutSession::new_with_chapter_flow(
            Document {
                blocks,
                ..Document::default()
            },
            LayoutOptions::default(),
            true,
        )
        .unwrap()
    };
    for (title, index) in [
        ("卷之上", 1),
        ("卷第二　山水", 1),
        ("第 １２ 卷：春集", 1),
        ("卷一·詩選", 1),
        ("卷首", 1),
        ("卷一 - 二【篇名】", 0),
        ("卷中記事", 0),
        ("第十章", 0),
    ] {
        let mut book = layout(vec![
            Block::paragraph("引"),
            Block::heading(1, title),
            Block::paragraph("山行。"),
        ]);
        assert_eq!(
            book.locate(SourcePosition { block: 1, byte: 0 }),
            Ok(index),
            "{title}"
        );
    }
    let mut book = layout(vec![
        Block::heading(1, "甲篇"),
        Block::paragraph("甲"),
        Block::heading(1, "乙篇"),
        Block::heading(2, "小題"),
        Block::paragraph("乙"),
    ]);
    let chapter = SourcePosition { block: 2, byte: 0 };
    assert_eq!(book.locate(chapter), Ok(1));
    book.remove(1, Some(1)).unwrap();
    assert_eq!(book.locate(chapter), Ok(0));
    book.restore().unwrap();
    assert_eq!(book.locate(chapter), Ok(1));
}

#[test]
fn chapter_flow_keeps_a_wrapped_title_with_its_opening_or_short_poem() {
    for (columns, opening) in [
        (3, "正文第一句。"),
        (4, "風起山雲動，石間泉水清。日斜林下靜，溪上晚舟明。"),
    ] {
        let title = "題".repeat(40);
        let mut book = LayoutSession::new_with_chapter_flow(
            Document {
                blocks: vec![
                    Block::paragraph("引"),
                    Block::heading(1, &title),
                    Block::paragraph(opening),
                ],
                ..Document::default()
            },
            LayoutOptions {
                columns,
                ..LayoutOptions::default()
            },
            true,
        )
        .unwrap();
        assert_eq!(text(book.page(0).unwrap().glyphs.iter()), "引");
        let page = book.page(1).unwrap();
        assert_eq!(text(page.glyphs.iter()), title + opening);
        assert_eq!(page.glyphs.last().unwrap().column, columns - 1);
        assert_eq!(book.progress().total_pages, Some(2));
    }
}

#[test]
fn volume_titles_hide_only_confirmed_identifiers_and_keep_both_kinds_of_credit() {
    let blocks = vec![
        Block::heading(1, "第十二卷"),
        Block::heading(2, "卷１２＿１０２【山居】"),
        Block::paragraph("沈小山"),
        Block::paragraph("日出遠山明。"),
        Block::heading(2, "卷十二-三【江夜】陳月"),
        Block::paragraph("雨初歇。"),
        Block::heading(2, "卷12_4【校語】非題。"),
        Block::heading(1, "後記"),
        Block::heading(2, "卷2_1【非卷中題】"),
    ];
    let red = LayoutOptions {
        punctuation: Punctuation::Vermilion,
        ..Default::default()
    };
    let mut layout = edition(blocks.clone(), red);
    let nav = layout.outline();
    assert_eq!(nav[1].title, "卷十二·一百零二　山居");
    assert_eq!(nav[2].title, "卷十二·三　江夜　陳月");
    assert_eq!(nav[3].title, blocks[6].text);
    assert_eq!(nav[5].title, blocks[8].text);
    assert_eq!(layout.progress().ready_pages, 0);
    let page = layout.page(0).unwrap();
    let entry = |c| page.glyphs.iter().filter(move |g| g.column == c);
    assert_eq!(text(entry(1)), blocks[1].text.clone() + "沈小山");
    assert_eq!(text(entry(1).filter(|g| !g.hidden)), "山居沈小山");
    assert_eq!(text(entry(3).filter(|g| !g.hidden)), "江夜陳月");
    assert_eq!(
        text(page.glyphs.iter().filter(|g| g.hidden)),
        "卷１２＿１０２【】卷十二-三【】"
    );
    near(entry(1).find(|g| !g.hidden).unwrap().y, 96.0);
    for column in [1, 3] {
        near(entry(column).next_back().unwrap().font_size, 17.0);
    }
    layout.remove(0, Some(1)).unwrap();
    assert_eq!(layout.document().blocks[1], blocks[3]);
    layout.undo().unwrap();
    assert_eq!(layout.document().blocks, blocks);
    assert_eq!(layout.page(0), Some(page));
    layout.reconfigure(LayoutOptions::default()).unwrap();
    assert_eq!(layout.outline(), layout.document().outline());
    let plain = layout.page(0).unwrap();
    assert!(plain.glyphs.iter().all(|g| !g.hidden));
    assert_eq!(
        text(plain.glyphs.iter().filter(|g| g.column == 1)),
        "卷１２＿１０２【山居】沈小山"
    );
    layout
        .reconfigure(LayoutOptions {
            smart: false,
            ..red
        })
        .unwrap();
    assert_eq!(
        layout.page(0),
        session(
            blocks,
            LayoutOptions {
                smart: false,
                ..red
            }
        )
        .page(0)
    );
    let mut ambiguous = edition(
        vec![
            Block::heading(1, "卷一"),
            Block::heading(2, "卷1_1【短歌】"),
            Block::paragraph("月上山"),
            Block::paragraph("遠山明。"),
        ],
        red,
    );
    assert_eq!(
        text(
            ambiguous
                .page(0)
                .unwrap()
                .glyphs
                .iter()
                .filter(|g| g.column == 2)
        ),
        "月上山"
    );
}

#[test]
fn measured_metrical_runs_distinguish_a_two_column_opening_from_a_long_work() {
    for (repeats, expected) in [(4, 1), (10, 0)] {
        let mut blocks = vec![
            Block::heading(1, "卷三"),
            Block::heading(2, "卷3_1【春日】"),
            Block::paragraph("春風過故園。"),
            Block::heading(2, "卷3_2【夏夜】"),
            Block::paragraph("小山"),
        ];
        blocks.extend((0..repeats).map(|_| Block::paragraph("明月照山川，清風過客船。")));
        blocks.push(Block::heading(1, "卷四"));
        let mut book = edition(
            blocks.clone(),
            LayoutOptions {
                columns: 5,
                ..Default::default()
            },
        );
        let first = book.page(0).unwrap();
        assert_eq!(book.progress().ready_pages, 1);
        assert_eq!(
            book.locate(SourcePosition { block: 3, byte: 0 }),
            Ok(expected)
        );
        if expected == 0 {
            let last = first.glyphs.last().unwrap().source;
            assert_eq!(last.block, 7);
            assert_eq!(last.end, "明".len());
            book.remove(0, Some(4)).unwrap();
            assert_eq!(book.document().blocks[5].text, "月照山川，清風過客船。");
            book.restore().unwrap();
            assert_eq!(book.page(0), Some(first));
        }
        let pages: Vec<_> = book.pages().collect();
        assert_eq!(
            text(pages.iter().flat_map(|p| &p.glyphs)),
            blocks.iter().map(|b| b.text.as_str()).collect::<String>()
        );
        for page in pages {
            for glyph in &page.glyphs {
                let s = glyph.source;
                assert_eq!(
                    book.locate(SourcePosition {
                        block: s.block,
                        byte: s.start
                    }),
                    Ok(page.index)
                );
            }
        }
    }
}

#[test]
fn genre_and_title_share_a_column_while_stanzas_and_credits_keep_source_anchors() {
    let blocks = vec![
        Block::heading(1, "詞"),
        Block::heading(2, "試調"),
        Block::paragraph("潮生江岸。　 春風拂柳。"),
        Block::heading(1, "詩"),
        Block::heading(1, "夜雨【有序】"),
        Block::paragraph("陶小溪"),
        Block::paragraph("山色浮青靄，江天共夕暉。白雲生遠岫，明月照柴扉。"),
    ];
    let mut book = edition(blocks, LayoutOptions::default());
    assert!(book.has_poetry());
    let lyric = book.page(0).unwrap();
    let column = |c| lyric.glyphs.iter().filter(move |g| g.column == c);
    assert_eq!(text(column(0)), "詞試調");
    assert!(column(0).next().unwrap().vermilion);
    near(column(0).nth(1).unwrap().y, 128.0);
    assert_eq!(text(column(1)), "潮生江岸。　 ");
    assert_eq!(text(column(2)), "春風拂柳。");
    near(column(2).next().unwrap().y, 104.0);
    assert_eq!(book.outline()[3].title, "夜雨【有序】·陶小溪");
    assert_eq!(book.outline()[3].level, 2);
    let verse = book.page(1).unwrap();
    assert_eq!(
        text(verse.glyphs.iter().filter(|g| g.column == 0)),
        "詩夜雨【有序】陶小溪"
    );
    assert!(verse
        .glyphs
        .iter()
        .filter(|g| g.column > 0)
        .all(|g| g.kind == BlockKind::Verse && g.font_size == 28.0));
    assert_eq!(verse.glyphs.last().unwrap().column, 2);
}

#[test]
fn rail_follows_the_annotated_article_but_only_labels_columns_on_this_page() {
    let mut book = edition(
        vec![
            Block::heading(1, "卷上"),
            Block::heading(2, "沿革【9】"),
            Block::paragraph(format!("見舊志[2]。[2]{}", "別本作史。".repeat(15))),
            Block::paragraph("本節考察出版制度。"),
            Block::paragraph("——府志"),
        ],
        LayoutOptions {
            columns: 1,
            punctuation: Punctuation::Vermilion,
            ..Default::default()
        },
    );
    let heading = book.page(1).unwrap();
    assert_eq!(book.rail(&heading), ("沿革【9】".into(), None));
    assert_eq!(book.progress().ready_pages, 2);
    let reference = book.page(2).unwrap();
    assert_eq!(book.rail(&reference).1, None);
    for i in [3, 4] {
        let note = book.page(i).unwrap();
        assert_eq!(book.rail(&note).1, Some("注釋"));
        assert_eq!(book.stamps(&note).is_empty(), i == 4);
    }
    let prose = book.locate(SourcePosition { block: 3, byte: 0 }).unwrap();
    let page = book.page(prose).unwrap();
    assert_eq!(book.rail(&page).1, None);
    let source = book.page(prose + 1).unwrap();
    assert_eq!(book.rail(&source).1, Some("出處"));
    assert!(book.stamps(&source).is_empty());
    book.remove(2, None).unwrap();
    let page = book.page(1).unwrap();
    assert_eq!(book.rail(&page).0, "卷上");
    book.undo().unwrap();
    let page = book.page(1).unwrap();
    assert_eq!(book.rail(&page).0, "沿革【9】");
}

#[test]
fn editorial_landmarks_use_exact_definition_offsets_and_move_with_an_imposed_page() {
    let prefix = "山𠀀[4]。";
    let mut layout = edition(
        vec![
            Block::heading(1, "雜記"),
            Block::paragraph(format!("{prefix}[4]別本作川。")),
            Block::paragraph("說明：見舊抄本。"),
            Block::paragraph("集評：善。"),
        ],
        LayoutOptions {
            columns: 1,
            ..Default::default()
        },
    );
    let outline = layout.outline();
    let mark = &outline[1];
    assert_eq!(
        (mark.title.as_str(), mark.level, mark.block, mark.byte),
        ("注釋", 2, 1, prefix.len())
    );
    assert!(outline[1..].iter().all(|e| e.bookmark_only));
    let target = SourcePosition {
        block: 1,
        byte: prefix.len(),
    };
    assert_eq!(layout.locate(target), Ok(2));
    let mut page = layout.page(2).unwrap();
    assert_eq!(text(page.glyphs.iter()), "[4]別本作川。");
    let before = &layout.stamps(&page)[0];
    assert_eq!(text(before.glyphs.iter()), "注釋");
    near(before.x + before.width * 0.5, page.glyphs.last().unwrap().x);
    assert!(before.y + before.height < page.glyphs[0].y);
    for g in &mut page.glyphs {
        g.x += 53.5;
    }
    near(layout.stamps(&page)[0].x, before.x + 53.5);
    layout.remove(2, None).unwrap();
    assert_eq!(layout.document().blocks[1].text, prefix);
    assert_eq!(layout.note_pairs(), 0);
    assert_eq!(layout.outline()[1].title, "說明");
    layout.restore().unwrap();
    assert_eq!(layout.outline(), outline);
    assert_eq!(layout.note_pairs(), 1);
}

#[test]
fn book_lines_require_balanced_pairs_outside_the_main_heading_and_keep_their_pitch() {
    let blocks = vec![
        Block::heading(1, "《江南》【據《吳志》】"),
        Block::paragraph("讀《春秋》、見《山水【注】》與《甲《乙》丙》。"),
        Block::paragraph("《未閉"),
        Block::paragraph("誤合》"),
    ];
    let red = LayoutOptions {
        smart: false,
        punctuation: Punctuation::Vermilion,
        ..Default::default()
    };
    let mut book = edition(blocks.clone(), red);
    let legacy = session(blocks, red).page(0).unwrap();
    let page = book.page(0).unwrap();
    assert_eq!(text(page.glyphs.iter().filter(|g| g.wave)), "吳志春秋");
    let marks = page
        .glyphs
        .iter()
        .filter(|g| g.hidden && "《》".contains(&g.text));
    assert_eq!(text(marks.clone()), "《》《》");
    assert!(marks
        .into_iter()
        .all(|g| g.wood && !g.vermilion && g.advance > 0.0));
    for (g, old) in page.glyphs.iter().zip(&legacy.glyphs) {
        assert_eq!((g.source, g.y, g.advance), (old.source, old.y, old.advance));
    }
}

#[test]
fn paired_notes_prefer_their_own_article_and_ignore_ambiguous_or_reversed_hits() {
    let blocks = vec![
        Block::heading(1, "詞"),
        Block::heading(2, "試調[1]"),
        Block::paragraph("春風早[2]。"),
        Block::paragraph("[1]詞調。[2]春風。"),
        Block::heading(2, "新調[1]"),
        Block::paragraph("[1]又名。"),
        Block::heading(1, "雜記"),
        Block::paragraph("又見[3]、[3]與[4]。"),
        Block::paragraph("[3]重號不連。"),
        Block::paragraph("[5]義一。"),
        Block::paragraph("[5]義二。"),
        Block::paragraph("[6]先有釋。後有文[6]。"),
        Block::paragraph("文[7]，文[7]。"),
        Block::paragraph("文[8]。"),
        Block::heading(1, "另一章"),
        Block::paragraph("[8]不跨無關章節。"),
    ];
    let mut book = session(blocks.clone(), LayoutOptions::default());
    assert_eq!(book.note_pairs(), 3);
    let pages: Vec<_> = book.pages().collect();
    let links: Vec<_> = pages.iter().flat_map(|p| book.note_links(p)).collect();
    assert_eq!(
        links
            .iter()
            .map(|l| (l.source.block, l.target.block))
            .collect::<Vec<_>>(),
        [(1, 3), (2, 3), (3, 1), (3, 2), (4, 5), (5, 4)]
    );
    assert_eq!(links[1].target.byte, "[1]詞調。".len());
    assert_eq!(
        text(pages.iter().flat_map(|p| &p.glyphs)),
        blocks.iter().map(|b| b.text.as_str()).collect::<String>()
    );
    assert!(!pages.last().unwrap().glyphs.iter().any(|g| g.vermilion));
}

#[test]
fn sentence_markers_use_the_later_note_run_and_keep_manuscript_anchors() {
    let body = "㓆。〔12〕客曰：「善！」〔13〕遂歸。";
    let definitions = "〔12〕小注。〔13〕另一注。";
    let blocks = vec![
        Block::paragraph(body),
        Block {
            kind: BlockKind::Note,
            ..Block::paragraph(definitions)
        },
    ];
    let options = LayoutOptions {
        punctuation: Punctuation::Vermilion,
        traditional: true,
        ..Default::default()
    };
    let mut layout = edition(blocks.clone(), options);
    assert_eq!(layout.note_pairs(), 2);
    let page = layout.page(0).unwrap();
    let links = layout.note_links(&page);
    assert_eq!(links.len(), 4);
    for (i, label) in ["〔12〕", "〔13〕"].iter().enumerate() {
        let reference = links[i];
        let definition = links[i + 2];
        assert!(!reference.definition && definition.definition);
        for (here, peer) in [(reference, definition), (definition, reference)] {
            let at = layout.source_range(here.source);
            assert_eq!(at.start, blocks[at.block].text.find(label).unwrap());
            assert_eq!(
                layout.source_position(peer.target),
                SourcePosition {
                    block: at.block,
                    byte: at.start,
                }
            );
            let glyphs: Vec<_> = page
                .glyphs
                .iter()
                .filter(|g| {
                    g.source.block == here.source.block
                        && g.source.start >= here.source.start
                        && g.source.end <= here.source.end
                })
                .collect();
            assert_eq!(text(glyphs.iter().copied()), *label);
            assert!(glyphs
                .iter()
                .all(|g| g.vermilion && g.y == here.y && g.column == glyphs[0].column));
            assert!(glyphs.windows(2).all(|w| w[0].x < w[1].x));
        }
    }
    layout.remove(0, Some(page.glyphs[0].column)).unwrap();
    assert_eq!(layout.note_pairs(), 0);
    layout.undo().unwrap();
    assert_eq!(layout.page(0), Some(page));
    layout
        .reconfigure(LayoutOptions {
            smart: false,
            traditional: false,
            ..options
        })
        .unwrap();
    assert_eq!(layout.note_pairs(), 0);
    let off = layout.page(0).unwrap();
    assert_eq!(text(off.glyphs.iter()), format!("{body}{definitions}"));
    assert!(layout.note_links(&off).is_empty());
}

#[test]
fn ambiguous_sentence_markers_do_not_turn_definitions_or_lists_into_references() {
    let note = |s| Block {
        kind: BlockKind::Note,
        ..Block::paragraph(s)
    };
    let blocks = vec![
        Block::paragraph("甲。[1]下一句。"),
        Block::paragraph("[1]另一行。"),
        Block::paragraph("例。（2）甲。"),
        Block::paragraph("（2）乙。"),
        Block::paragraph("[3]首注。[4]次注。"),
        note("[4]重號。"),
        note("[5]釋義。[6]又釋。"),
        note("[6]重號。"),
        Block::paragraph("甲。[7]乙。"),
        Block::paragraph("丙。[7]丁。"),
        note("[7]重號。"),
        Block::paragraph("歸來。[10]次日。"),
        note("[10]，"),
        Block::paragraph("路[11]，轉彎。（12）乙項。[13]另一項。"),
        Block::paragraph("[13]順序不合。"),
        Block::paragraph("[11]小路。"),
        Block::paragraph("（12）甲項。"),
        Block::paragraph("甲。[8]乙。[9]孤號。"),
        Block::heading(1, "次篇"),
        note("[8]別篇。"),
    ];
    let book = edition(blocks, LayoutOptions::default());
    assert_eq!(book.note_pairs(), 1);
    let sources: Vec<_> = book
        .notes
        .in_blocks(0..book.document().blocks.len())
        .iter()
        .map(|e| {
            let s = e.source;
            &book.document().blocks[s.block].text[s.start..s.end]
        })
        .collect();
    assert_eq!(sources, ["[11]", "[11]"]);
}

#[test]
fn bracket_forms_are_atomic_source_anchors_and_boxes_follow_the_supplied_page() {
    for name in ["[1]", "(01)", "〔123〕", "［2］", "（3）", "【4】"] {
        let source = format!("{}𠀀{name}。", "山".repeat(20));
        let mut book = session(
            vec![
                Block::paragraph(&source),
                Block::paragraph(format!("{name}異文。")),
            ],
            LayoutOptions {
                columns: 1,
                punctuation: Punctuation::Vermilion,
                ..LayoutOptions::default()
            },
        );
        assert_eq!(book.note_pairs(), 1);
        let at = SourcePosition {
            block: 0,
            byte: source.find(name).unwrap(),
        };
        let index = book.locate(at).unwrap();
        let mut page = book.page(index).unwrap();
        assert!(page.glyphs.iter().any(|g| g.text == "𠀀"));
        let links = book.note_links(&page);
        assert_eq!(links.len(), 1);
        let link = links[0];
        assert_eq!(&source[link.source.start..link.source.end], name);
        assert!(!link.definition);
        let mark = page.glyphs.iter().filter(|g| g.vermilion && !g.wood);
        assert_eq!(text(mark.clone()), name);
        for g in mark.clone() {
            assert_eq!(g.upright, "()（）〔〕【】".contains(&g.text));
        }
        assert!(mark.clone().all(|g| !g.hidden
            && g.lane == Lane::Main
            && g.x > link.x
            && g.x < link.x + link.width
            && g.y == link.y
            && g.advance == link.height));
        for g in &mut page.glyphs {
            g.x += 53.5;
        }
        near(book.note_links(&page)[0].x, link.x + 53.5);
        let destination = book.locate(link.target).unwrap();
        let page = book.page(destination).unwrap();
        assert_eq!(
            text(page.glyphs.iter().filter(|g| g.upright)),
            name.chars()
                .filter(|c| "()（）〔〕【】".contains(*c))
                .collect::<String>()
        );
        let back = book.note_links(&page)[0];
        assert!(back.definition);
        assert_eq!(back.target, at);
        assert_eq!(book.locate(back.target), Ok(index));
    }
}

#[test]
fn endnotes_are_unique_within_a_family_and_smart_reconfiguration_rebuilds_the_index() {
    let mut book = session(
        vec![
            Block::heading(1, "序"),
            Block::heading(2, "前節"),
            Block::paragraph("甲[1]、乙[2]與丙[3]。"),
            Block::heading(2, "後節"),
            Block::paragraph("[1]節間可達。"),
            Block::paragraph("重號[2]。"),
            Block::heading(1, "尾注"),
            Block::paragraph("[2]無唯一引用。"),
            Block::paragraph("[3]跨章尾注。"),
        ],
        LayoutOptions::default(),
    );
    assert_eq!(book.note_pairs(), 2);
    let first = book.page(0).unwrap();
    let links = book.note_links(&first);
    assert_eq!(
        links.iter().map(|l| l.target.block).collect::<Vec<_>>(),
        [4, 8, 2]
    );
    book.reconfigure(LayoutOptions {
        smart: false,
        ..LayoutOptions::default()
    })
    .unwrap();
    assert_eq!(book.note_pairs(), 0);
    let off = book.page(0).unwrap();
    assert!(book.note_links(&off).is_empty());
    assert!(!off.glyphs.iter().any(|g| g.vermilion));
    book.reconfigure(LayoutOptions::default()).unwrap();
    assert_eq!(book.page(0), Some(first));
    book.remove(0, Some(5)).unwrap();
    assert_eq!(book.note_pairs(), 3);
    book.undo().unwrap();
    assert_eq!(book.note_pairs(), 2);
    book.remove_pages(std::iter::once(1..=1)).unwrap();
    assert_eq!(book.note_pairs(), 1);
    book.restore().unwrap();
    assert_eq!(book.note_pairs(), 2);
}

#[test]
fn interrupted_location_keeps_only_complete_page_boundaries() {
    let mut layout = session(
        (0..6)
            .map(|i| Block::heading(1, format!("卷{i}")))
            .collect(),
        LayoutOptions::default(),
    );
    let target = SourcePosition { block: 5, byte: 0 };
    let mut budget = 2;
    let result = layout.locate_with(target, || -> Result<(), Box<dyn std::error::Error>> {
        if budget == 0 {
            return Err("stop".into());
        }
        budget -= 1;
        Ok(())
    });
    assert_eq!(result.unwrap_err().to_string(), "stop");
    assert_eq!(layout.progress().ready_pages, 2);
    assert_eq!(layout.locate_if_ready(target), Ok(None));
    assert_eq!(layout.locate(target), Ok(5));
    assert_eq!(layout.page(5).unwrap().glyphs[0].source.block, 5);
}

#[test]
fn incremental_preview_replays_exact_export_and_recovers_utf8_anchors() {
    let source = "風𠀀e\u{301}月\u{e0100}，天【舊注】地。".repeat(1000);
    let original = LayoutOptions {
        half_rail: true,
        ..LayoutOptions::default()
    };
    let mut preview = session(vec![Block::paragraph(&source)], original);
    let first = preview.page(0).unwrap();
    near(first.glyphs[0].x, 453.25);
    let last = first.glyphs.last().unwrap().source;
    let at = |byte| SourcePosition { block: 0, byte };
    assert_eq!(preview.locate_if_ready(at(last.start)), Ok(Some(0)));
    assert_eq!(preview.locate_if_ready(at(last.end)), Ok(None));
    assert_eq!(
        preview.locate_if_ready(at(1)),
        Err(LayoutError::InvalidSource)
    );
    assert_eq!(
        preview.progress(),
        LayoutProgress {
            ready_pages: 1,
            total_pages: None
        }
    );
    let later = preview.page(13).unwrap();
    near(later.glyphs[0].x, 506.75);
    assert_eq!(preview.locate_if_ready(at(last.end)), Ok(Some(1)));
    let anchor = SourcePosition {
        block: 0,
        byte: later.glyphs[0].source.start,
    };
    assert_eq!(preview.locate(anchor), Ok(13));
    assert_eq!(
        preview.locate(SourcePosition { block: 0, byte: 1 }),
        Err(LayoutError::InvalidSource)
    );
    assert_eq!(preview.progress().ready_pages, 14);
    let invalid = LayoutOptions {
        font_size: f32::NAN,
        ..original
    };
    assert_eq!(
        preview.reconfigure(invalid),
        Err(LayoutError::InvalidOptions)
    );
    assert_eq!(preview.page(0), Some(first));
    let mut export = session(vec![Block::paragraph(&source)], original);
    for page in export.pages() {
        assert_eq!(preview.page(page.index).unwrap(), page);
    }
    let count = export.progress().total_pages.unwrap();
    assert_eq!(preview.progress().total_pages, Some(count));
    assert_eq!(preview.page(count), None);
    preview
        .reconfigure(LayoutOptions {
            columns: 4,
            font_size: 36.0,
            ..original
        })
        .unwrap();
    assert_eq!(preview.progress().ready_pages, 0);
    assert_eq!(preview.locate_if_ready(anchor), Ok(None));
    let target = preview.locate(anchor).unwrap();
    assert_eq!(preview.locate_if_ready(anchor), Ok(Some(target)));
    assert!(target > 13);
    assert!(preview
        .page(target)
        .unwrap()
        .glyphs
        .iter()
        .any(|g| g.source == later.glyphs[0].source));
}

#[test]
fn traditional_phrases_and_glosses_keep_original_grapheme_boundaries() {
    let source =
        "皇后、后记；发展头发。看后台干活，干杯。意大利面，分布式。风\u{e0100}𠀀e\u{301}【旧书说明词】㓆周𫖮";
    let printed =
        "皇后、後記；發展頭髮。看後臺幹活，乾杯。意大利面，分佈式。風\u{e0100}𠀀e\u{301}【舊書說明詞】𠗣周顗";
    let mut layout = session(
        vec![Block::paragraph(source)],
        LayoutOptions {
            traditional: true,
            smart: false,
            columns: 1,
            ..Default::default()
        },
    );
    assert_eq!(layout.document().blocks[0].text, printed);
    assert_eq!(layout.source_document().blocks[0].text, source);
    assert_eq!(layout.progress().ready_pages, 0);
    let pages: Vec<_> = layout.pages().collect();
    let glyphs = pages.iter().flat_map(|p| &p.glyphs);
    assert_eq!(text(glyphs.clone()), printed);
    assert_eq!(
        text(glyphs.filter(|g| g.lane != Lane::Main)),
        "【舊書說明詞】"
    );
    let mut originals = source.grapheme_indices(true);
    for page in pages {
        for g in page.glyphs {
            let (start, cluster) = originals.next().unwrap();
            let span = layout.source_range(g.source);
            assert_eq!(
                (span.block, span.start, span.end),
                (0, start, start + cluster.len())
            );
            for (byte, _) in cluster.char_indices() {
                assert_eq!(
                    layout.locate_source(SourcePosition {
                        block: 0,
                        byte: start + byte
                    }),
                    Ok(page.index)
                );
            }
        }
    }
    assert_eq!(originals.next(), None);
}

#[test]
fn converted_cross_page_cuts_rejoin_words_and_restore_original_edits() {
    let raw = format!("{}干{}杯后记𫖮", "山".repeat(19), "㓆".repeat(42));
    let blocks = vec![Block::paragraph("删前"), Block::paragraph(&raw)];
    let plain = LayoutOptions {
        columns: 1,
        smart: false,
        ..Default::default()
    };
    let traditional = LayoutOptions {
        traditional: true,
        ..plain
    };
    let mut layout = session(blocks.clone(), plain);
    layout.remove(0, None).unwrap();
    layout.reconfigure(traditional).unwrap();
    let first = layout.page(0).unwrap();
    assert_eq!(first.glyphs.last().unwrap().text, "幹");
    let end = SourcePosition {
        block: 0,
        byte: raw.find('杯').unwrap(),
    };
    assert_eq!(layout.locate_source(end), Ok(3));
    layout.remove_columns((2, 0), (1, 0)).unwrap();
    assert_eq!(
        layout.document().blocks[0].text,
        format!("{}乾杯後記顗", "山".repeat(19))
    );
    let cut = format!("{}干杯后记𫖮", "山".repeat(19));
    assert_eq!(layout.source_document().blocks[0].text, cut);
    layout.reconfigure(plain).unwrap();
    assert_eq!(layout.document().blocks[0].text, cut);
    layout.undo().unwrap();
    assert_eq!(layout.document().blocks, blocks[1..]);
    layout.reconfigure(traditional).unwrap();
    assert_eq!(layout.page(0), Some(first));
    layout.remove_pages(std::iter::once(1..=2)).unwrap();
    assert_eq!(layout.source_document().blocks[0].text, cut);
    layout.restore().unwrap();
    assert_eq!(layout.document().blocks[0].text, "刪前");
    layout.reconfigure(plain).unwrap();
    assert_eq!(layout.document().blocks, blocks);
    assert!(!layout.can_restore());
}

#[test]
fn filtering_and_conversion_keep_edited_source_anchors_and_skip_hidden_units_in_cuts() {
    let original = Document {
        title: "云桥".into(),
        author: "孙云".into(),
        blocks: vec![
            Block::paragraph("删前"),
            Block::heading(1, "版权信息"),
            Block::paragraph("第一单元"),
            Block::paragraph("早春"),
            Block::paragraph("第二单元"),
            Block::paragraph("第三单元"),
            Block::paragraph("㓆后"),
            Block::paragraph("本章论版权与出版制度"),
        ],
    };
    let plain = LayoutOptions {
        columns: 1,
        smart: false,
        ..Default::default()
    };
    let filtered = LayoutOptions {
        omit_copyright: true,
        ..plain
    };
    let both = LayoutOptions {
        traditional: true,
        ..filtered
    };
    let mut layout = LayoutSession::new_with_copyright_ranges(
        original.clone(),
        plain,
        false,
        vec![1..3, 4..5, 5..6],
    )
    .unwrap();
    assert_eq!(layout.document(), &original);
    assert_eq!(layout.skipped_copyright_units(), 0);
    layout.remove(0, None).unwrap();
    layout.reconfigure(both).unwrap();
    assert_eq!(layout.skipped_copyright_units(), 3);
    assert_eq!(layout.document().title, "雲橋");
    assert!(layout.outline().is_empty());
    assert_eq!(
        layout.locate_source(SourcePosition::default()),
        Err(LayoutError::HiddenSource)
    );
    assert_eq!(
        layout.locate_source(SourcePosition { block: 0, byte: 1 }),
        Err(LayoutError::InvalidSource)
    );
    assert_eq!(layout.progress().ready_pages, 0);
    let target = SourcePosition { block: 5, byte: 3 };
    assert_eq!(
        layout.locate_retained(SourcePosition { block: 3, byte: 1 }),
        Err(LayoutError::InvalidSource)
    );
    assert_eq!(layout.progress().ready_pages, 0);
    assert_eq!(
        layout.locate_retained(SourcePosition { block: 3, byte: 3 }),
        Ok((1, SourcePosition { block: 5, byte: 0 }))
    );
    assert_eq!(layout.locate_retained(target), Ok((1, target)));
    assert_eq!(layout.locate_source(target), Ok(1));
    let page = layout.page(1).unwrap();
    assert_eq!(text(page.glyphs.iter()), "𠗣後");
    assert_eq!(
        layout.source_position(SourcePosition { block: 1, byte: 4 }),
        target
    );
    let span = layout.source_range(page.glyphs[0].source);
    assert_eq!((span.block, span.start, span.end), (5, 0, 3));
    layout.remove_columns((1, 0), (0, 0)).unwrap();
    assert_eq!(layout.document().blocks.len(), 1);
    assert_eq!(layout.skipped_copyright_units(), 3);
    assert_eq!(layout.remove(0, None), Err(LayoutError::WouldEmptyDocument));
    layout.reconfigure(plain).unwrap();
    let kept = [1, 2, 4, 5, 7].map(|i| original.blocks[i].clone());
    assert_eq!(layout.document().blocks, kept);
    layout.undo().unwrap();
    assert_eq!(layout.document().blocks, original.blocks[1..]);
    layout.reconfigure(filtered).unwrap();
    layout.remove_pages(std::iter::once(0..=1)).unwrap();
    assert_eq!(layout.source_document().blocks, kept);
    assert_eq!(layout.document().blocks, original.blocks[7..]);
    layout.restore().unwrap();
    assert_eq!(layout.source_document(), &original);
    assert_eq!(layout.skipped_copyright_units(), 3);
    assert_eq!(layout.document().blocks.len(), 4);
    layout.reconfigure(plain).unwrap();
    assert_eq!(layout.document(), &original);
}

#[test]
fn rejecting_bad_units_or_an_empty_view_preserves_edits_and_pagination() {
    let doc = Document {
        blocks: vec![
            Block::paragraph("甲"),
            Block::paragraph("乙"),
            Block::paragraph("丙"),
        ],
        ..Default::default()
    };
    let plain = LayoutOptions {
        columns: 1,
        ..Default::default()
    };
    let filtered = LayoutOptions {
        omit_copyright: true,
        ..plain
    };
    let open = |ranges| LayoutSession::new_with_copyright_ranges(doc.clone(), plain, true, ranges);
    for invalid in [
        vec![0..2, 1..2],
        vec![2..3, 0..1],
        vec![0..1, 1..1],
        vec![1..4, 4..5],
    ] {
        assert!(matches!(
            open(invalid),
            Err(LayoutError::InvalidCopyrightRanges)
        ));
    }
    let mut layout = open(vec![0..1, 1..2]).unwrap();
    layout.remove(2, None).unwrap();
    let page = layout.page(1);
    let progress = layout.progress();
    assert_eq!(
        layout.reconfigure(filtered),
        Err(LayoutError::NoVisibleContent)
    );
    assert_eq!(layout.options(), plain);
    assert_eq!(layout.progress(), progress);
    assert_eq!(layout.page(1), page);
    layout.undo().unwrap();
    layout.remove(0, None).unwrap();
    layout.reconfigure(filtered).unwrap();
    assert_eq!(layout.skipped_copyright_units(), 1);
    assert_eq!(layout.document().blocks, doc.blocks[2..]);
    layout.undo().unwrap();
    assert_eq!(layout.skipped_copyright_units(), 2);
    assert_eq!(layout.source_document(), &doc);
}

#[test]
fn removing_a_column_keeps_hidden_text_and_gloss_lanes_in_the_same_edit() {
    let options = LayoutOptions {
        columns: 3,
        punctuation: Punctuation::Vermilion,
        ..LayoutOptions::default()
    };
    let middle = "「𠀀e\u{301}月\u{e0100}【舊，見《詩》文】。」";
    let mut layout = session(
        vec![
            Block::paragraph("甲"),
            Block::paragraph(middle),
            Block::paragraph("乙"),
        ],
        options,
    );
    let original = layout.page(0).unwrap();
    let column = || original.glyphs.iter().filter(|g| g.column == 1);
    assert_eq!(text(column()), middle);
    assert!(column().any(|g| g.hidden));
    assert!(column().any(|g| g.lane == Lane::GlossLeft));
    layout.remove(0, Some(1)).unwrap();
    assert!(layout.can_undo());
    assert_eq!(layout.progress().ready_pages, 0);
    assert_eq!(text(layout.page(0).unwrap().glyphs.iter()), "甲乙");
    assert_eq!(layout.remove(0, Some(2)), Err(LayoutError::InvalidColumn));
    assert_eq!(layout.remove(0, None), Err(LayoutError::WouldEmptyDocument));
    layout.undo().unwrap();
    assert_eq!(layout.page(0), Some(original));
    assert!(!layout.can_undo());
    assert_eq!(layout.undo(), Err(LayoutError::NothingToUndo));
}

#[test]
fn page_edit_across_partial_blocks_rebuilds_the_outline_and_undo_uses_current_options() {
    let options = LayoutOptions {
        columns: 4,
        ..LayoutOptions::default()
    };
    let start = "山".repeat(100);
    let end = "𠀀e\u{301}".repeat(38);
    let blocks = vec![
        Block::paragraph(&start),
        Block::heading(2, "小題"),
        Block::paragraph(&end),
        Block::heading(1, "後記"),
    ];
    let mut layout = session(blocks.clone(), options);
    let page = layout.page(1).unwrap();
    let from = page.glyphs.first().unwrap().source;
    let to = page.glyphs.last().unwrap().source;
    assert_eq!((from.block, to.block), (0, 2));
    assert!(from.start > 0 && to.end < end.len());
    layout.remove(1, None).unwrap();
    let mut expected = session(
        vec![
            Block::paragraph(&start[..from.start]),
            Block::paragraph(&end[to.end..]),
            Block::heading(1, "後記"),
        ],
        options,
    );
    assert_eq!(layout.document().outline(), expected.document().outline());
    assert!(layout.pages().eq(expected.pages()));
    let changed = LayoutOptions {
        columns: 2,
        font_size: 34.0,
        ..options
    };
    layout.reconfigure(changed).unwrap();
    layout.undo().unwrap();
    assert_eq!(layout.options(), changed);
    assert!(layout.pages().eq(session(blocks, changed).pages()));
}

#[test]
fn removing_the_last_page_and_rejecting_bad_ranges_preserve_one_step_undo() {
    let mut layout = session(
        vec![
            Block::paragraph("甲"),
            Block::paragraph("𠀀"),
            Block::paragraph("丙"),
        ],
        LayoutOptions {
            columns: 1,
            ..LayoutOptions::default()
        },
    );
    layout.remove(2, None).unwrap();
    assert!(layout.page(2).is_none());
    assert_eq!(layout.progress().total_pages, Some(2));
    layout.remove(1, Some(0)).unwrap();
    let before = layout.progress();
    assert_eq!(layout.remove(4, None), Err(LayoutError::InvalidPage));
    assert_eq!(layout.remove(0, Some(1)), Err(LayoutError::InvalidColumn));
    assert_eq!(layout.remove(0, None), Err(LayoutError::WouldEmptyDocument));
    assert_eq!(layout.progress(), before);
    assert_eq!(layout.document().blocks, [Block::paragraph("甲")]);
    layout.undo().unwrap();
    assert_eq!(
        layout.document().blocks,
        [Block::paragraph("甲"), Block::paragraph("𠀀")]
    );
    assert_eq!(layout.undo(), Err(LayoutError::NothingToUndo));
}

#[test]
fn a_column_in_a_long_gloss_removes_only_its_own_source_bytes() {
    let source = format!("題【{}】末", "𠀀，異文".repeat(90));
    let mut layout = session(
        vec![Block::paragraph(&source)],
        LayoutOptions {
            columns: 2,
            punctuation: Punctuation::Vermilion,
            ..LayoutOptions::default()
        },
    );
    let page = layout.page(1).unwrap();
    let mut range = page.glyphs.iter().filter(|g| g.column == 0);
    assert!(range.clone().all(|g| g.lane != Lane::Main));
    let mut expected = source.clone();
    let first = range.clone().next().unwrap().source.start;
    let last = range.next_back().unwrap().source.end;
    expected.replace_range(first..last, "");
    layout.remove(1, Some(0)).unwrap();
    assert_eq!(layout.document().blocks[0].text, expected);
    layout.undo().unwrap();
    assert_eq!(layout.document().blocks[0].text, source);
    assert_eq!(layout.page(1), Some(page));
}

#[test]
fn column_endpoints_include_hidden_marks_and_both_gloss_lanes_in_either_direction() {
    let blocks = vec![
        Block::paragraph("首"),
        Block::paragraph("「𠀀e\u{301}月\u{e0100}【舊，見《詩》文】。」"),
        Block::paragraph("中"),
        Block::heading(2, "小題"),
        Block::paragraph("『乙【兩行夾注】』"),
        Block::paragraph("尾"),
    ];
    let options = LayoutOptions {
        columns: 3,
        punctuation: Punctuation::Vermilion,
        ..LayoutOptions::default()
    };
    let mut layout = session(blocks.clone(), options);
    for (start, end) in [((0, 1), (1, 1)), ((1, 1), (0, 1))] {
        layout.remove_columns(start, end).unwrap();
        assert_eq!(layout.progress().ready_pages, 0);
        assert_eq!(
            layout.document().blocks,
            [blocks[0].clone(), blocks[5].clone()]
        );
        assert!(layout.document().outline().is_empty());
        layout.undo().unwrap();
        assert_eq!(layout.document().blocks, blocks);
        assert!(!layout.can_restore());
    }
    layout.remove_columns((0, 1), (0, 1)).unwrap();
    let mut single = session(blocks, options);
    single.remove(0, Some(1)).unwrap();
    assert!(layout.pages().eq(single.pages()));
}

#[test]
fn disjoint_pages_in_one_block_use_original_offsets_and_restore_all_edits() {
    let source: String = (0x20000..0x20100)
        .map(|i| char::from_u32(i).unwrap())
        .collect();
    let blocks = vec![Block::paragraph(&source), Block::heading(1, "附錄")];
    let options = LayoutOptions {
        columns: 1,
        ..LayoutOptions::default()
    };
    let mut layout = session(blocks.clone(), options);
    let pages: Vec<_> = layout.pages().collect();
    let expected: String = pages
        .iter()
        .filter(|p| !matches!(p.index, 0 | 2 | 4..=7))
        .flat_map(|p| p.glyphs.iter())
        .filter(|g| g.source.block == 0)
        .map(|g| g.text.as_str())
        .collect();
    let ranges = [5..=7, 2..=2, 4..=6, 0..=0, 2..=2];
    layout.remove_pages(ranges.clone()).unwrap();
    assert_eq!(layout.document().blocks[0].text, expected);
    layout.undo().unwrap();
    assert_eq!(layout.document().blocks, blocks);

    layout.remove_pages(ranges).unwrap();
    layout.remove(0, Some(0)).unwrap();
    let changed = layout.document().clone();
    let last = layout.pages().last().unwrap().index;
    layout.remove_pages([last..=last, 0..=0]).unwrap();
    assert!(layout.document().outline().is_empty());
    layout.reconfigure(LayoutOptions::default()).unwrap();
    layout.undo().unwrap();
    assert_eq!(layout.document(), &changed);
    assert_eq!(layout.undo(), Err(LayoutError::NothingToUndo));
    assert!(layout.can_restore());
    layout.restore().unwrap();
    assert!(!layout.can_undo());
    assert!(!layout.can_restore());
    assert_eq!(layout.restore(), Err(LayoutError::NothingToRestore));
    assert_eq!(layout.document().blocks, blocks);
    assert!(layout
        .pages()
        .eq(session(blocks, LayoutOptions::default()).pages()));
}

#[test]
fn bad_batch_endpoints_preserve_progress_and_the_last_transaction() {
    let blocks: Vec<_> = ["甲", "「」", "乙", "丙", "丁", "戊"]
        .into_iter()
        .map(Block::paragraph)
        .collect();
    let mut layout = session(
        blocks.clone(),
        LayoutOptions {
            columns: 2,
            punctuation: Punctuation::Vermilion,
            ..LayoutOptions::default()
        },
    );
    layout.remove(1, Some(0)).unwrap();
    let before = layout.document().clone();
    let page = layout.page(0).unwrap();
    let progress = layout.progress();
    assert_eq!(layout.remove_pages([]), Err(LayoutError::InvalidPageRange));
    let reversed = std::ops::RangeInclusive::new(2, 1);
    assert_eq!(
        layout.remove_pages([0..=0, reversed]),
        Err(LayoutError::InvalidPageRange)
    );
    assert_eq!(
        layout.remove_pages([0..=0, 2..=usize::MAX]),
        Err(LayoutError::InvalidPage)
    );
    assert_eq!(
        layout.remove_pages([1..=2, 0..=1]),
        Err(LayoutError::WouldEmptyDocument)
    );
    assert_eq!(
        layout.remove_columns((0, 0), (2, 0)),
        Err(LayoutError::WouldEmptyDocument)
    );
    assert_eq!(
        layout.remove_columns((2, 1), (0, 0)),
        Err(LayoutError::InvalidColumn)
    );
    assert_eq!(
        layout.remove_columns((0, 1), (1, 0)),
        Err(LayoutError::InvalidColumn)
    );
    assert_eq!(
        layout.remove_columns((0, 0), (3, 0)),
        Err(LayoutError::InvalidPage)
    );
    assert_eq!(layout.progress(), progress);
    assert_eq!(layout.document(), &before);
    assert_eq!(layout.page(0), Some(page));
    layout.undo().unwrap();
    assert_eq!(layout.document().blocks, blocks);
}

#[test]
fn whitespace_between_selected_pages_cannot_leave_an_empty_document() {
    let block = Block::paragraph(format!(
        "{}{}{}",
        "甲".repeat(20),
        "　".repeat(21),
        "乙".repeat(21)
    ));
    let options = LayoutOptions {
        columns: 1,
        ..LayoutOptions::default()
    };
    let ranges = [0..=0, 2..=2];
    let mut layout = session(vec![block.clone()], options);
    assert!(text(layout.page(1).unwrap().glyphs.iter())
        .trim()
        .is_empty());
    assert_eq!(
        layout.remove_pages(ranges.clone()),
        Err(LayoutError::WouldEmptyDocument)
    );
    let blocks = vec![block, Block::paragraph("留")];
    let mut layout = session(blocks.clone(), options);
    layout.remove_pages(ranges).unwrap();
    assert_eq!(layout.document().blocks, [Block::paragraph("留")]);
    layout.restore().unwrap();
    assert_eq!(layout.document().blocks, blocks);
}

#[test]
fn edge_cases_always_advance_without_splitting_or_losing_graphemes() {
    let source = format!(
        "{}《{}山【……】水👨‍👩‍👧‍👦𠀀e\u{301}（未閉合",
        "。".repeat(300),
        "（舊（又作水））".repeat(125)
    );
    for (columns, font_size) in [(1, 36.0), (11, 29.5), (16, 12.0)] {
        for punctuation in [Punctuation::Original, Punctuation::Vermilion] {
            let mut layout = session(
                vec![Block::paragraph(&source)],
                LayoutOptions {
                    columns,
                    font_size,
                    punctuation,
                    ..LayoutOptions::default()
                },
            );
            let mut expected = source.grapheme_indices(true);
            for page in layout.pages() {
                assert!(!page.glyphs.is_empty());
                for g in page.glyphs {
                    let (start, cluster) = expected.next().unwrap();
                    assert_eq!((g.source.start, g.text.as_str()), (start, cluster));
                    assert_eq!(g.source.end, start + cluster.len());
                    assert!(g.y >= 65.0 && g.y + g.advance <= 713.001);
                    assert!(g.x > 0.0 && g.x < page.width);
                }
            }
            assert_eq!(expected.next(), None);
        }
    }
}
