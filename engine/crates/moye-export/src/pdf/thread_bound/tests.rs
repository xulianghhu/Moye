use super::*;
use moye_model::{Block, Document};

#[test]
fn manual_rectos_follow_the_physical_fold_even_when_contents_parity_changes() {
    use moye_model::{FlowChoice, SourceRange, StartRule};
    let mut session = manuscript();
    session
        .set_flow(
            SourceRange {
                block: 2,
                start: 0,
                end: 3,
            },
            "甲",
            FlowChoice {
                start: StartRule::Leaf,
                ..Default::default()
            },
        )
        .unwrap();
    for verso in [false, true] {
        session.set_first_verso(verso);
        let plan = Plan::new(&mut session, &ExportControl::default()).unwrap();
        let mut read = String::new();
        for span in plan.starts.windows(2) {
            let sheet = pair(&mut session, span[0], span[1], BookPart::Body).unwrap();
            assert!(!sheet.page.glyphs.is_empty());
            for glyph in sheet.page.glyphs {
                if glyph.text == "甲" {
                    assert!(glyph.x > 0.);
                }
                read.push_str(&glyph.text);
            }
        }
        assert_eq!(read, "序卷一甲乙卷二丙卷三丁戊己庚");
    }
}

fn manuscript() -> LayoutSession {
    LayoutSession::new_with_chapter_flow(
        Document {
            blocks: vec![
                Block::paragraph("序"),
                Block::heading(1, "卷一"),
                Block::paragraph("甲"),
                Block::paragraph("乙"),
                Block::heading(1, "卷二"),
                Block::paragraph("丙"),
                Block::heading(1, "卷三"),
                Block::paragraph("丁"),
                Block::paragraph("戊"),
                Block::paragraph("己"),
                Block::paragraph("庚"),
            ],
            ..Default::default()
        },
        LayoutOptions {
            columns: 1,
            half_rail: true,
            ..Default::default()
        },
        true,
    )
    .unwrap()
}

#[test]
fn a_standalone_plate_clears_only_its_own_column_rules() {
    let mut session = manuscript();
    session
        .reconfigure(LayoutOptions {
            columns: 6,
            black_mouth: true,
            side_double: true,
            ..Default::default()
        })
        .unwrap();
    let image = include_bytes!("../../../../../../app/assets/papers/xuan.png");
    session
        .set_plate(
            moye_model::SourceRange {
                block: 0,
                start: 0,
                end: 3,
            },
            "序",
            Some((0, "圖".into(), Some(image))),
        )
        .unwrap();
    let plate = session.page(0).unwrap();
    let body = session.page(1).unwrap();
    for reverse in [false, true] {
        let (front, back) = if reverse {
            (body.clone(), plate.clone())
        } else {
            (plate.clone(), body.clone())
        };
        let sheet = leaf(&session, BookPart::Body, front, Some(back));
        let placed = &sheet.page.plates[0];
        assert_eq!(placed.x < 0., reverse);
        assert_eq!(placed.caption_x < 0., reverse);
        let rules = |back| {
            sheet
                .frame
                .as_ref()
                .unwrap()
                .rules
                .iter()
                .filter(|&&((x, _), _, w)| w == 0.45 && (x < 0.) == back)
                .count()
        };
        assert_eq!(rules(reverse), 1);
        assert_eq!(rules(!reverse), 6);
        assert_eq!(
            sheet
                .frame
                .as_ref()
                .unwrap()
                .rules
                .iter()
                .filter(|r| r.2 == 14.)
                .count(),
            2
        );
    }
    session
        .set_flow(
            moye_model::SourceRange {
                block: 0,
                start: 0,
                end: 3,
            },
            "序",
            moye_model::FlowChoice {
                start: moye_model::StartRule::Leaf,
                ..Default::default()
            },
        )
        .unwrap();
    session.set_first_verso(true);
    let plan = Plan::new(&mut session, &ExportControl::default()).unwrap();
    let opening = pair(&mut session, plan.starts[0], plan.starts[1], BookPart::Body).unwrap();
    assert_eq!(opening.page.plates.len(), 1);
    assert_eq!(opening.page.glyphs[0].text, "序");
}

#[test]
fn preface_and_odd_volumes_pad_left_without_stealing_the_next_recto() {
    let mut session = manuscript();
    let control = ExportControl::default();
    let plan = Plan::new(&mut session, &control).unwrap();
    assert_eq!(plan.starts, [0, 1, 3, 4, 6, 8, 10, 11]);
    let mut read = vec![];
    for span in plan.starts.windows(2) {
        let printed = pair(&mut session, span[0], span[1], BookPart::Body).unwrap();
        for back in [false, true] {
            read.push(
                printed
                    .page
                    .glyphs
                    .iter()
                    .filter(|g| (g.x < 0.) == back)
                    .map(|g| g.text.as_str())
                    .collect::<String>(),
            );
        }
    }
    assert_eq!(
        read,
        [
            "序", "", "卷一", "甲", "乙", "", "卷二", "丙", "卷三", "丁", "戊", "己", "庚", ""
        ]
    );
    let binding = Binding {
        paper: PrintPaper::A3,
        max_leaves: None,
        colophon: true,
    };
    let mut first = plan.next(0, binding, &control).unwrap();
    assert_eq!(first.body, 0..3);
    assert_eq!(first.leaves, 7);
    assert_eq!(first.targets, [(1, false), (2, false)]);
    assert_eq!(first.index_pages, 3);
    let toc = first.contents(2).unwrap();
    assert_eq!(
        toc.decorations
            .iter()
            .map(|g| g.text.as_str())
            .collect::<String>(),
        "二正"
    );
    assert!(toc.decorations.iter().all(|g| g.x > 0. && g.vermilion));
    assert_eq!(plan.next(3, binding, &control).unwrap().body, 3..4);
    assert_eq!(plan.next(4, binding, &control).unwrap().body, 4..7);
}

#[test]
fn thickness_includes_wrapped_contents_and_can_split_only_an_oversize_volume() {
    let control = ExportControl::default();
    let plan = Plan::new(&mut manuscript(), &control).unwrap();
    for (limit, colophon, expected) in [
        (7, false, vec![0..4, 4..7]),
        (7, true, vec![0..3, 3..4, 4..7]),
        (4, false, vec![0..1, 1..3, 3..4, 4..6, 6..7]),
        (4, true, (0..7).map(|i| i..i + 1).collect()),
    ] {
        let binding = Binding {
            paper: PrintPaper::A4,
            max_leaves: Some(limit),
            colophon,
        };
        let mut start = 0;
        let mut actual = vec![];
        while start + 1 < plan.starts.len() {
            let book = plan.next(start, binding, &control).unwrap();
            assert!(book.leaves <= usize::from(limit));
            start = book.body.end;
            actual.push(book.body);
        }
        assert_eq!(actual, expected);
    }
    assert_eq!(plan.volume_label(&(6..7)), "卷三（續）");
    assert_eq!(plan.volume_label(&(0..4)), "卷一至卷二");
}

#[test]
fn verso_title_repeats_neither_its_folio_nor_its_wrapped_label() {
    let control = ExportControl::default();
    let mut session = LayoutSession::new(
        Document {
            blocks: vec![
                Block::heading(1, "卷上"),
                Block::heading(1, "第一章".repeat(18)),
            ],
            ..Default::default()
        },
        LayoutOptions {
            columns: 1,
            ..Default::default()
        },
    )
    .unwrap();
    let plan = Plan::new(&mut session, &control).unwrap();
    let mut binding = Binding {
        paper: PrintPaper::A4,
        max_leaves: None,
        colophon: false,
    };
    let mut first = plan.next(0, binding, &control).unwrap();
    assert!(first.index_pages > 3);
    let mut red = String::new();
    for i in (0..first.index_pages).step_by(2) {
        let sheet = first.contents(i).unwrap();
        for g in sheet.decorations {
            red.push_str(&g.text);
        }
    }
    assert_eq!(red, "一正一背");
    binding.max_leaves = Some(3);
    assert!(matches!(
        plan.next(0, binding, &control),
        Err(ExportError::Invalid(_))
    ));
}

#[test]
fn a_continued_booklet_keeps_note_pitch_stamps_and_the_entire_original_body() {
    let mut session = LayoutSession::new_with_chapter_flow(
        Document {
            blocks: vec![
                Block::heading(1, "第一章"),
                Block::paragraph("青松〔5〕。"),
                Block::paragraph("〔5〕山南古樹。"),
                Block::paragraph("微雨【日暮初晴】。"),
                Block::paragraph("長風。".repeat(120)),
            ],
            ..Default::default()
        },
        LayoutOptions {
            columns: 1,
            ..Default::default()
        },
        true,
    )
    .unwrap();
    let original: Vec<_> = session.pages().flat_map(|page| page.glyphs).collect();
    let control = ExportControl::default();
    let plan = Plan::new(&mut session, &control).unwrap();
    let last = plan.starts.len() - 1;
    let mut binding = Binding {
        paper: PrintPaper::A4,
        max_leaves: None,
        colophon: false,
    };
    assert_eq!(plan.next(0, binding, &control).unwrap().body, 0..last);
    binding.max_leaves = Some(3);
    let mut printed = vec![];
    let mut markers = vec![];
    let mut stamps = vec![];
    for i in 0..last {
        let mut booklet = plan.next(i, binding, &control).unwrap();
        assert_eq!(booklet.body, i..i + 1);
        assert_eq!(booklet.targets, [(1, false)]);
        if i > 0 {
            assert!(booklet
                .contents(0)
                .unwrap()
                .page
                .glyphs
                .iter()
                .any(|g| g.text == "續"));
        }
        let sheet = pair(
            &mut session,
            plan.starts[i],
            plan.starts[i + 1],
            BookPart::Body,
        )
        .unwrap();
        printed.extend(sheet.page.glyphs);
        markers.extend(sheet.notes);
        stamps.extend(sheet.stamps);
    }
    assert_eq!(markers.len(), 2);
    assert!(markers[0].x < 0. && markers[1].x > 0.);
    assert_eq!(stamps.len(), 1);
    assert!(stamps[0].x > 0.);
    assert_eq!(printed.len(), original.len());
    for (mut imposed, source) in printed.into_iter().zip(original) {
        imposed.x = source.x;
        assert_eq!(imposed, source);
    }
}

#[test]
fn print_single_sided_with_an_empty_verso_and_no_edition_manifest() {
    let mut session = LayoutSession::new(
        Document {
            blocks: vec![Block::paragraph("雪落松間。")],
            ..Default::default()
        },
        Default::default(),
    )
    .unwrap();
    let front = session.page(0).unwrap();
    let sheet = leaf(&session, BookPart::Body, front, None);
    assert!(sheet.page.glyphs.iter().all(|g| g.x > 0.));
    let dir = tempfile::tempdir().unwrap();
    std::fs::write(
        dir.path().join("InkLeaf.ttf"),
        include_bytes!("../../../../../../resources/fonts/InkWood.ttf"),
    )
    .unwrap();
    let mut fonts = Fonts::new(dir.path(), Default::default()).unwrap();
    let mut bytes = Vec::new();
    let control = ExportControl::default();
    let mut press = Press::new(&mut bytes, &control, PrintPaper::A4).unwrap();
    press.bookmarks.push(Bookmark::front("試印", 0));
    press.print(&sheet, &mut fonts).unwrap();
    assert_eq!(press.finish(&fonts, &session).unwrap(), 1);
    let pdf = String::from_utf8_lossy(&bytes);
    assert!(pdf.contains("/Duplex /Simplex") && pdf.contains("/PrintScaling /None"));
    assert!(!pdf.contains("/MoyeEdition"));
    let bounds = pdf
        .split_once("/MediaBox [")
        .unwrap()
        .1
        .split_once(']')
        .unwrap()
        .0;
    let dims: Vec<f32> = bounds
        .split_whitespace()
        .map(|v| v.parse().unwrap())
        .collect();
    assert!((dims[2] - 841.89).abs() < 0.01 && (dims[3] - 595.28).abs() < 0.01);
}

#[test]
fn folding_left_under_right_preserves_the_two_reading_grids() {
    for half_rail in [false, true] {
        let mut session = LayoutSession::new(
            Document {
                blocks: ["甲", "乙", "丙", "丁", "戊", "己"]
                    .into_iter()
                    .flat_map(|name| [Block::heading(1, name), Block::paragraph("松泉")])
                    .collect(),
                ..Default::default()
            },
            LayoutOptions {
                columns: 2,
                half_rail,
                ..Default::default()
            },
        )
        .unwrap();
        for start in [0, 1] {
            let front = session.page(start).unwrap();
            let back = session.page(start + 1).unwrap();
            let sheet = leaf(&session, BookPart::Body, front, Some(back));
            let frame = sheet.frame.unwrap();
            assert_eq!(frame.fish[0][3].0, 0.);
            for paper in [PrintPaper::A4, PrintPaper::A3] {
                let (width, _) = paper.size();
                let [s, _, _, _, fold, _] = paper.transform();
                let mut text = String::new();
                for back in [false, true] {
                    let mut last_y = 0.;
                    let mut last = width;
                    for g in sheet.page.glyphs.iter().filter(|g| (g.x < 0.) == back) {
                        let printed = fold + g.x * s;
                        let folded = if back { width - printed } else { printed };
                        // Turn the folded leaf about the right-hand stitch line.
                        let read = if back { width - folded } else { folded };
                        if g.text == "泉" {
                            assert_eq!(read, last);
                            assert!(g.y > last_y);
                        } else {
                            assert!(read < last);
                        }
                        let edge = (if back { 527.25 } else { 473.75 })
                            - (0.5 + f32::from(g.column)) * 225.5;
                        let expected = if back { edge } else { 550. + edge };
                        assert!((read - (fold + (expected - 550.) * s)).abs() < 0.001);
                        last_y = g.y;
                        last = read;
                        text.push_str(&g.text);
                    }
                }
                assert_eq!(
                    text,
                    if start == 0 {
                        "甲松泉乙松泉"
                    } else {
                        "乙松泉丙松泉"
                    }
                );
                for &((x, _), (u, _), weight) in &frame.rules {
                    let ink = fold + (x.abs().max(u.abs()) + weight / 2.) * s;
                    assert!((width - ink) * 25.4 / 72. > 18.);
                }
            }
        }
    }
}
