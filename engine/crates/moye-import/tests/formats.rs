use moye_import::{import_file, ImportError};
use moye_layout::LayoutSession;
use moye_model::{Block, BlockKind, LayoutOptions, Punctuation, SourcePosition};
use std::fs::{self, File};
use std::io::Write;
use std::path::Path;
use tempfile::tempdir;
use zip::{write::SimpleFileOptions, ZipWriter};

fn archive(path: &Path, parts: &[(&str, &str)]) {
    let mut zip = ZipWriter::new(File::create(path).unwrap());
    for (name, xml) in parts {
        zip.start_file(*name, SimpleFileOptions::default()).unwrap();
        zip.write_all(xml.as_bytes()).unwrap();
    }
    zip.finish().unwrap();
}

#[test]
fn txt_preserves_unicode_and_heading_depth_in_all_supported_encodings() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("詩集.TXT");
    let txt = "\u{feff}# 春\r\n\n 卷一　山水 \r卷一_二【詩】\n### 其一\u{2028}風𠀀【舊注】。\n";
    for bytes in [
        txt.as_bytes().to_vec(),
        txt.encode_utf16().flat_map(u16::to_le_bytes).collect(),
        txt.encode_utf16().flat_map(u16::to_be_bytes).collect(),
    ] {
        fs::write(&path, &bytes).unwrap();
        let result = import_file(&path).unwrap();
        assert!(result.warnings.is_empty());
        assert_eq!(result.document.title, "詩集");
        assert_eq!(
            result.document.blocks,
            [
                Block::heading(1, "春"),
                Block::heading(1, "卷一　山水"),
                Block::heading(2, "卷一_二【詩】"),
                Block::heading(3, "其一"),
                Block::paragraph("風𠀀【舊注】。"),
            ]
        );
        LayoutSession::new(result.document, Default::default()).unwrap();
        assert_eq!(fs::read(&path).unwrap(), bytes);
    }
}

#[test]
fn split_numbered_titles_preserve_source_spelling_credits_and_page_boundaries() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("詩稿.txt");
    for (number, label) in [
        ("卷7_20", "卷七·二十"),
        ("卷７＿２１", "卷七·二十一"),
        ("卷七 - 二十二", "卷七·二十二"),
        ("卷7－23", "卷七·二十三"),
    ] {
        let prefix = format!("{number}【過山亭，");
        let title = format!("{prefix}與故人同遊】");
        let source = format!(
            "第七卷\n{prefix}\n與故人同遊】\n林小山\n清溪照遠山。\n\
             卷七_三十【殘題，\u{c}另頁】\n沈言\n風起。"
        );
        fs::write(&path, &source).unwrap();
        let book = import_file(&path).unwrap();
        let blocks = &book.document.blocks;
        assert_eq!(blocks[1], Block::heading(2, &title));
        assert_eq!(blocks[2], Block::paragraph("林小山"));
        assert_eq!(blocks[3], Block::paragraph("清溪照遠山。"));
        assert_eq!(blocks[4].text, "卷七_三十【殘題，");
        assert_eq!(blocks[5].text, "另頁】");
        let red = LayoutOptions {
            punctuation: Punctuation::Vermilion,
            ..Default::default()
        };
        let mut session = LayoutSession::new_with_chapter_flow(book.document, red, true).unwrap();
        assert_eq!(
            session.outline()[1].title,
            format!("{label}　過山亭，與故人同遊")
        );
        let source = SourcePosition {
            block: 1,
            byte: prefix.len(),
        };
        let index = session.locate_source(source).unwrap();
        let page = session.page(index).unwrap();
        assert!(page.glyphs.iter().any(|g| g.source.block == source.block
            && g.source.start == source.byte
            && g.kind == BlockKind::Heading
            && g.text == "與"));
        for options in [
            LayoutOptions::default(),
            LayoutOptions {
                smart: false,
                ..red
            },
        ] {
            session.reconfigure(options).unwrap();
            assert_eq!(session.outline()[1].title, title);
        }
    }
}

#[test]
fn txt_uses_only_unambiguous_front_credits_and_keeps_the_source() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("選讀.txt");
    let text = "# 古文選讀\n作者 ： 王羲之等\n## 蘭亭集序\n永和九年。";
    fs::write(&path, text).unwrap();
    let result = import_file(&path).unwrap();
    assert_eq!(result.document.author, "王羲之等");
    assert_eq!(result.document.blocks[1].text, "作者 ： 王羲之等");
    assert_eq!(fs::read_to_string(&path).unwrap(), text);
    let lines = "\u{feff}作者: 林 小 山\r\n選注\r\n作者：林小山選注";
    let bytes = lines
        .encode_utf16()
        .flat_map(u16::to_le_bytes)
        .collect::<Vec<_>>();
    fs::write(&path, bytes).unwrap();
    assert_eq!(import_file(&path).unwrap().document.author, "林小山選注");
    for input in [
        "作者：佚名",
        "作者：李白\n作者：杜甫",
        "作者：長安人，字太白。",
        "原作者：李白",
        &format!("{}作者：李白", "序\n".repeat(20)),
    ] {
        fs::write(&path, input).unwrap();
        assert_eq!(import_file(&path).unwrap().document.author, "", "{input}");
    }
}

#[test]
fn txt_omits_only_a_complete_ordered_index_followed_by_real_headings() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("遊記.txt");
    let start = "卷首小記。\n# 目 錄\n春溪……1\n小橋  ２\n松徑\n";
    for (names, duplicate) in [
        (["春溪", "小橋", "松徑"], true),
        (["春溪", "小橋", "竹林"], false),
        (["春溪", "松徑", "小橋"], false),
    ] {
        let body = names.map(|name| format!("# {name}\n景物如畫。\n")).concat();
        fs::write(&path, format!("{start}{body}")).unwrap();
        let doc = import_file(&path).unwrap().document;
        assert_eq!(doc.blocks[0].text, "卷首小記。");
        assert_eq!(doc.outline().len(), if duplicate { 3 } else { 4 });
        assert_eq!(doc.blocks[1].text, if duplicate { "春溪" } else { "目 錄" });
        assert_eq!(doc.blocks.last().unwrap().text, "景物如畫。");
    }
    fs::write(
        &path,
        "目錄\n卷一\n卷二\n卷三\n卷一\n春。\n卷二\n夏。\n卷三\n秋。",
    )
    .unwrap();
    let doc = import_file(&path).unwrap().document;
    assert_eq!(doc.blocks.len(), 6);
    assert_eq!(doc.blocks[0], Block::heading(1, "卷一"));
}

#[test]
fn txt_maps_separate_pages_and_chapters_through_a_removed_index() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("溪亭.txt");
    let txt = "\u{feff}小引。\u{c}# 目錄\n版權頁\n前言\u{c}# 版權頁\n版權所有，侵權必究。\
        \u{c}\u{c}# Copyright\nAll rights reserved.\n# 前言\n這段正文提到版权，不应删除。";
    for bytes in [
        txt.as_bytes().to_vec(),
        txt.encode_utf16().flat_map(u16::to_le_bytes).collect(),
    ] {
        fs::write(&path, &bytes).unwrap();
        let result = import_file(&path).unwrap();
        assert_eq!(result.copyright_ranges, [1..3, 3..5]);
        assert_eq!(
            result.document.blocks,
            [
                Block::paragraph("小引。"),
                Block::heading(1, "版權頁"),
                Block::paragraph("版權所有，侵權必究。"),
                Block::heading(1, "Copyright"),
                Block::paragraph("All rights reserved."),
                Block::heading(1, "前言"),
                Block::paragraph("這段正文提到版权，不应删除。"),
            ]
        );
        assert!(result.warnings.is_empty());
        assert_eq!(fs::read(&path).unwrap(), bytes);
    }
}

#[test]
fn printed_lists_follow_source_order_not_the_last_occurrence_of_a_title() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("山行集.txt");
    let preface = "序中有言。\n".repeat(32);
    let body = "# 卷一\n## 溪行\n春水初生。\n## 晚渡\n暮鐘。\n\
                # 卷二\n## 溪行\n秋風再起。\n## 林居\n竹滿庭。\n# 跋\n記於卷末。";
    let text = format!(
        "# 原序\n{preface}山行集 總 目\n卷一\n溪行……２\n晚渡\n\u{c}卷二\n溪行\n林居\n{body}"
    );
    fs::write(&path, &text).unwrap();
    let result = import_file(&path).unwrap();
    fs::write(&path, format!("# 原序\n{preface}{body}")).unwrap();
    assert_eq!(result.document, import_file(&path).unwrap().document);
    assert_eq!(
        result
            .document
            .outline()
            .iter()
            .filter(|e| e.title == "溪行")
            .map(|e| result.document.blocks[e.block + 1].text.as_str())
            .collect::<Vec<_>>(),
        ["春水初生。", "秋風再起。"]
    );
}

#[test]
fn separate_volume_lists_preserve_volume_heads_and_imprint_boundaries() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("湖上集.txt");
    fs::write(&path, "# 卷一\n湖上集卷一目錄\n尋梅\n登臺\n## 尋梅\n歲暮。\n## 登臺\n風起。\n\
        \u{c}# 版权页\n版权所有。\u{c}# 卷二\n## 訪友\n## 歸舟\n\u{c}## 訪友\n友至。\n## 歸舟\n日暮。").unwrap();
    let result = import_file(&path).unwrap();
    assert_eq!(result.copyright_ranges, vec![5..7]);
    assert_eq!(
        result
            .document
            .blocks
            .iter()
            .map(|b| b.text.as_str())
            .collect::<Vec<_>>(),
        [
            "卷一",
            "尋梅",
            "歲暮。",
            "登臺",
            "風起。",
            "版权页",
            "版权所有。",
            "卷二",
            "訪友",
            "友至。",
            "歸舟",
            "日暮。"
        ]
    );
}

#[test]
fn references_poetry_and_incomplete_or_ambiguous_lists_are_not_indexes() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("松風.txt");
    for front in [
        "# 目錄學\n山行\n松風",
        "# 舊籍考目錄\n山行\n松風",
        "# 松風總目\n山行\n正文夾記。\n松風",
        "# 目录\n山行\n未收篇\n松風",
        "# 目录\n山行\n山行",
        "# 目录\n松風\n山行",
        "# 目录\n山行",
        "# 卷一\n山行\n松風",
        "# 目录\n松風過故林\n湖上有歸人\n松風過故林\n湖上有歸人",
    ] {
        let input = format!("{front}\n# 山行\n原文。\n# 松風\n清夜。");
        fs::write(&path, &input).unwrap();
        let result = import_file(&path).unwrap();
        assert_eq!(
            result.document.blocks.len(),
            input.lines().count(),
            "{front}"
        );
    }
}

#[test]
fn per_volume_contents_pages_do_not_swallow_a_preface_or_borrow_from_another_volume() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("湖上集.txt");
    let prose =
        "# 卷一\n## 訪友\n友至。\n## 溪行\n春水。\n# 卷二\n## 歸舟\n日暮。\n## 溪行\n霜降。";
    for front in [
        "《湖上集》卷一目錄\n訪友\n溪行\n",
        "湖上集總目\n卷一目錄\n訪友\n溪行\n\u{c}卷二目錄\n歸舟\n溪行\n\u{c}# 原序\n記於湖上。\n",
    ] {
        fs::write(&path, format!("{front}{prose}")).unwrap();
        let doc = import_file(&path).unwrap().document;
        let start = if front.contains("原序") {
            assert_eq!(doc.blocks[0], Block::heading(1, "原序"));
            assert_eq!(doc.blocks[1], Block::paragraph("記於湖上。"));
            2
        } else {
            0
        };
        assert_eq!(doc.blocks[start], Block::heading(1, "卷一"));
        assert_eq!(doc.blocks.len(), start + 10);
    }
    let uncertain = "卷一目錄\n訪友\n歸舟\n# 訪友\n友至。\n# 卷二\n## 歸舟\n日暮。";
    fs::write(&path, uncertain).unwrap();
    assert_eq!(
        import_file(&path).unwrap().document.blocks.len(),
        uncertain.lines().count()
    );
}

#[test]
fn unranked_plain_titles_need_independent_units_opening_prose() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("小集.txt");
    for separator in ["\n", "\u{c}"] {
        let input =
            format!("目錄\n山中\n溪上{separator}山中\n山中有泉。{separator}溪上\n溪上見舟。");
        fs::write(&path, input).unwrap();
        let doc = import_file(&path).unwrap().document;
        if separator == "\n" {
            assert_eq!(doc.blocks.len(), 7);
            assert!(doc.outline().is_empty());
        } else {
            assert_eq!(
                doc.blocks,
                [
                    Block::heading(1, "山中"),
                    Block::paragraph("山中有泉。"),
                    Block::heading(1, "溪上"),
                    Block::paragraph("溪上見舟。")
                ]
            );
        }
    }
}

#[test]
fn txt_requires_a_complete_imprint_and_keeps_even_an_imprint_only_book() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("版权页.txt");
    for txt in [
        "# 版权页",
        "ISBN 978-7-1234-5678-9",
        "版权所有。",
        "版权页\n版权所有。\n本章考察古代出版制度。",
        "著作权如何流转？\n版权页\n版权所有。",
        "# 版权声明\n版权所有。\n这是正文中讨论版权的一段话。\n# 正文",
    ] {
        fs::write(&path, txt).unwrap();
        assert!(
            import_file(&path).unwrap().copyright_ranges.is_empty(),
            "{txt}"
        );
    }
    fs::write(&path, "版权所有。\nISBN 978-7-1234-5678-9").unwrap();
    let result = import_file(&path).unwrap();
    assert_eq!(result.copyright_ranges.len(), 1);
    assert_eq!(result.copyright_ranges[0], 0..2);
    assert_eq!(result.document.blocks.len(), 2);
    assert!(!result.warnings.iter().any(|s| s.contains("跳过")));
}

#[test]
fn a_copyright_heading_does_not_turn_quoted_terms_or_a_preface_into_a_notice() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("小集.txt");
    for (heading, line) in [
        ("版权", "未经许可不得翻印一语，始见于何年，仍待考。"),
        ("版權頁", "未經作者許可，禁止轉載是原版的用語。"),
        ("版权声明", "未经许可，不得翻印。序言从这里开始。"),
        ("版权", "未经许可，不得擅自登船。"),
        ("版權", "© 2020 序言　是年春，余歸故里。"),
        ("版权", "©2020年首见于序中"),
        ("版权", "©2020年我走访了江村出版社。"),
        ("版权", "Copyright 2019 一句出自何处。"),
        (
            "Copyright",
            "Copyright © 2009 by Lee. Preface to the new edition.",
        ),
        (
            "Copyright",
            "Copyright © 2026 Vale Press. Preface: I saw the river.",
        ),
        ("Copyright", "Copyright by Lee was quoted in several books."),
    ] {
        let txt = format!("# {heading}\n{line}\n# 后记\n山雨初收。");
        fs::write(&path, &txt).unwrap();
        let result = import_file(&path).unwrap();
        assert!(result.copyright_ranges.is_empty(), "{line}");
        assert_eq!(
            result.document.blocks,
            [
                Block::heading(1, heading),
                Block::paragraph(line),
                Block::heading(1, "后记"),
                Block::paragraph("山雨初收。"),
            ]
        );
    }
}

#[test]
fn complete_notices_identify_only_the_separate_chapter() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("小集.txt");
    for line in [
        "未经许可不得翻印。",
        "未經作者許可，禁止轉載、複製本書內容。",
        "未经出版社授权，严禁以任何形式翻印，违者必究。",
        "© 2020 江村出版社",
        "©2020. All rights reserved.",
        "Copyright © 2026 Vale Press.",
        "Copyright © 2009 by Lee",
        "Copyright 2020 by John Smith. All rights reserved.",
    ] {
        fs::write(&path, format!("# 版權\n{line}\n# 后记\n山雨初收。")).unwrap();
        let result = import_file(&path).unwrap();
        assert_eq!(result.copyright_ranges.len(), 1, "{line}");
        assert_eq!(result.copyright_ranges[0], 0..2);
    }
}

#[test]
fn utf16_surrogate_pairs_can_span_input_buffers() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("長篇.txt");
    let line = format!("{}𠀀", "雲".repeat(4094));
    let input = format!("\u{feff}{line}\n末。");
    let bytes: Vec<_> = input.encode_utf16().flat_map(u16::to_le_bytes).collect();
    fs::write(&path, bytes).unwrap();
    assert_eq!(
        import_file(&path).unwrap().document.blocks,
        [Block::paragraph(line), Block::paragraph("末。")]
    );
}

#[test]
fn rejects_empty_binary_or_truncated_input_instead_of_replacing_characters() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("bad.txt");
    for bytes in [
        b"  \n".as_slice(),
        b"abc\0def",
        b"\xff\xfe\x01",
        b"\xfe\xff\xd8\0",
        b"\x80",
    ] {
        fs::write(&path, bytes).unwrap();
        assert!(import_file(&path).is_err());
    }
    let path = dir.path().join("bad.docx");
    archive(
        &path,
        &[(
            "word/document.xml",
            "<document><body><p><t>不能截断</t></p>",
        )],
    );
    assert!(import_file(&path).is_err());
}

#[test]
fn docx_combines_runs_in_reading_order_and_resolves_styles_and_notes() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("文稿.docx");
    archive(
        &path,
        &[
            (
                "docProps/core.xml",
                r#"<core xmlns:dc="urn:dc"><dc:title>文&amp;集</dc:title><dc:creator>某人</dc:creator></core>"#,
            ),
            (
                "word/styles.xml",
                r#"<w:styles xmlns:w="urn:w"><w:style w:styleId="custom"><w:basedOn w:val="base"/></w:style><w:style w:styleId="base"><w:name w:val="標題 3"/></w:style></w:styles>"#,
            ),
            (
                "word/footnotes.xml",
                r#"<w:footnotes xmlns:w="urn:w"><w:footnote w:id="3"><w:p><w:r><w:t>舊</w:t><w:t>注</w:t></w:r></w:p></w:footnote></w:footnotes>"#,
            ),
            (
                "word/document.xml",
                r#"<w:document xmlns:w="urn:w"><w:body>
        <w:p><w:pPr><w:pStyle w:val="custom"/></w:pPr><w:r><w:t>古</w:t></w:r><w:r><w:t>文</w:t></w:r></w:p>
        <w:p><w:r><w:t>甲&amp;&#x4E59;</w:t><w:footnoteReference w:id="3"/><w:br/></w:r>
        <w:del><w:r><w:t>刪</w:t></w:r></w:del><w:r><w:t>丙</w:t><w:tab/><w:t>丁</w:t>
        <w:drawing><w:p><w:r><w:t>圖</w:t></w:r></w:p></w:drawing><w:endnoteReference w:id="8"/></w:r></w:p>
        <w:p><w:pPr><w:outlineLvl w:val="7"/></w:pPr><w:r><w:t>尾</w:t></w:r></w:p>
        </w:body></w:document>"#,
            ),
        ],
    );
    let result = import_file(&path).unwrap();
    assert_eq!(result.document.title, "文&集");
    assert_eq!(result.document.author, "某人");
    assert_eq!(
        result.document.blocks,
        [
            Block::heading(3, "古文"),
            Block::paragraph("甲&乙【舊注】"),
            Block::paragraph("丙 丁"),
            Block::heading(6, "尾"),
        ]
    );
    for warning in ["嵌入对象", "脚注", "六级"] {
        assert!(result.warnings.iter().any(|w| w.contains(warning)));
    }
}

#[test]
fn docx_reads_across_buffers_until_the_end_of_the_part() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("長篇.docx");
    let runs = "<r><t>風𠀀</t></r>".repeat(4096);
    let xml = format!("<document><body><p>{runs}</p><p><r><t>末</t></r></p></body></document>");
    archive(&path, &[("word/document.xml", &xml)]);
    let result = import_file(&path).unwrap();
    assert_eq!(result.document.blocks.len(), 2);
    assert_eq!(result.document.blocks[0].text, "風𠀀".repeat(4096));
    assert_eq!(result.document.blocks[1].text, "末");
}

#[test]
fn docx_only_explicit_page_breaks_isolate_a_notice_from_prose() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("小集.docx");
    for (before, after, found) in [
        (r#"<w:br w:type="page"/>"#, "<w:pageBreakBefore/>", true),
        ("<w:br/>", "<w:pageBreakBefore/>", false),
        (
            r#"<w:br w:type="page"/>"#,
            r#"<w:pageBreakBefore w:val="off"/>"#,
            false,
        ),
        (
            r#"<w:br w:type="page"/>"#,
            "<w:lastRenderedPageBreak/>",
            false,
        ),
    ] {
        let xml = format!(
            r#"<w:document xmlns:w="urn:w"><w:body>
            <w:p><w:r><w:t>卷首。</w:t>{before}<w:t>版权页</w:t><w:br/><w:t>版权所有。</w:t></w:r></w:p>
            <w:p><w:pPr>{after}<w:outlineLvl w:val="0"/></w:pPr><w:r><w:t>前言</w:t></w:r></w:p>
            <w:p><w:r><w:t>此处讨论版权。</w:t></w:r></w:p>
            </w:body></w:document>"#
        );
        archive(&path, &[("word/document.xml", &xml)]);
        let result = import_file(&path).unwrap();
        assert_eq!(result.document.blocks.len(), 5);
        assert_eq!(result.document.blocks[3], Block::heading(1, "前言"));
        assert_eq!(result.copyright_ranges.len(), usize::from(found));
        if found {
            assert_eq!(result.copyright_ranges[0], 1..3);
        }
    }
}

#[test]
fn docx_does_not_print_the_original_index_as_another_set_of_articles() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("晨遊.docx");
    let xml = r#"<document><body>
        <p><t>晨遊目录</t></p><p><t>山路</t><tab/><t>……1</t></p><p><t>溪聲</t></p>
        <p><pPr><outlineLvl val="1"/></pPr><t>山路</t></p><p><t>雲起。</t></p>
        <p><pPr><outlineLvl val="1"/></pPr><t>溪聲</t></p><p><t>水清。</t></p>
        </body></document>"#;
    archive(&path, &[("word/document.xml", xml)]);
    assert_eq!(
        import_file(&path).unwrap().document.blocks,
        [
            Block::heading(2, "山路"),
            Block::paragraph("雲起。"),
            Block::heading(2, "溪聲"),
            Block::paragraph("水清。"),
        ]
    );
}

const CONTAINER: (&str, &str) = (
    "META-INF/container.xml",
    r#"<container><rootfiles><rootfile full-path="OEBPS/package.opf"/></rootfiles></container>"#,
);
const OPF: (&str, &str) = (
    "OEBPS/package.opf",
    r#"<package xmlns:dc="urn:dc">
    <metadata><dc:title>詩集</dc:title><dc:creator>唐人</dc:creator></metadata>
    <manifest><item id="b" href="章二.xhtml"/><item id="a" href="Text/one%20A.xhtml"/>
    <item id="n" properties="nav" href="nav.xhtml"/><item id="ncx" href="toc.ncx" media-type="application/x-dtbncx+xml"/></manifest>
    <spine><itemref idref="n"/><itemref idref="a"/><itemref idref="b"/></spine></package>"#,
);

fn imported_layout(input: moye_import::ImportResult, options: LayoutOptions) -> LayoutSession {
    LayoutSession::new_imported_with_notes(
        input.document,
        options,
        true,
        input.copyright_ranges,
        input.s2t_applied,
        input.note_anchors,
    )
    .unwrap()
}

fn opening_epub(label: &str, body: &str, extra_nav: &str) -> moye_import::ImportResult {
    let dir = tempdir().unwrap();
    let path = dir.path().join("山林集.epub");
    archive(
        &path,
        &[
            CONTAINER,
            OPF,
            ("OEBPS/toc.ncx", "<ncx/>"),
            (
                "OEBPS/nav.xhtml",
                &format!(
                    r#"<html><body><nav role="doc-toc"><ol>
                <li><a href="Text/one%20A.xhtml">{label}</a>{extra_nav}</li>
                <li><a href="章二.xhtml">曉霧</a></li></ol></nav></body></html>"#
                ),
            ),
            (
                "OEBPS/Text/one A.xhtml",
                &format!("<html><body>{body}</body></html>"),
            ),
            (
                "OEBPS/章二.xhtml",
                "<html><body><h2>曉霧</h2><p>山中。</p></body></html>",
            ),
        ],
    );
    import_file(&path).unwrap()
}

#[test]
fn epub_opening_title_notes_stay_in_the_work_and_out_of_the_printed_outline() {
    for (label, body, heading, title, note) in [
        (
            "山行(07)",
            r##"<div><h2><b><a id="r" href="#r">(</a></b><a id="r" href="#r">07)</a></h2></div>
            <div> </div><div><h2><span id="work">山行</span></h2></div>
            <p>路遠。</p><p>(07) 山路。</p>"##,
            "山行(07)",
            "山行",
            2,
        ),
        (
            "晨曲",
            r##"<div><h2><span style="font-size: 21px">晨曲<sup><a role="doc-noteref" href="#n">[3]</a></sup></span></h2></div>
            <div/><div><h2><span style="font-size:18px"><b>曉霧</b></span></h2></div>
            <p>溪聲。</p><aside role="doc-footnote" id="n">[3] 曲名。</aside>"##,
            "晨曲[3]",
            "晨曲",
            3,
        ),
    ] {
        let input = opening_epub(label, body, "");
        let document = &input.document;
        assert_eq!(document.blocks[0], Block::heading(1, heading));
        if note == 3 {
            assert_eq!(document.blocks[1], Block::paragraph("曉霧"));
        }
        let mut layout = imported_layout(input, Default::default());
        let outline = layout.outline();
        let entries: Vec<_> = outline
            .iter()
            .filter(|e| !e.bookmark_only)
            .map(|e| (e.title.as_str(), e.level, e.block))
            .collect();
        assert_eq!(entries, [(title, 1, 0), ("曉霧", 1, note + 1)]);
        let pages: Vec<_> = layout.pages().collect();
        let links: Vec<_> = pages
            .iter()
            .flat_map(|p| layout.note_links(p))
            .map(|l| {
                (
                    l.source.block,
                    l.source.start,
                    l.target.block,
                    l.target.byte,
                )
            })
            .collect();
        assert_eq!(
            links,
            [(0, title.len(), note, 0), (note, 0, 0, title.len())]
        );
    }
}

#[test]
fn epub_opening_keeps_real_numbers_targets_and_sections() {
    let head = r##"<h2 style="font-size:20px">晨曲<a role="doc-noteref" href="#n">[3]</a></h2>"##;
    for (next, nav) in [
        (r#"<h3 style="font-size:16px">小節</h3>"#, ""),
        (r#"<h2 style="font-size:20px">同級</h2>"#, ""),
        (
            r#"<h2 style="font-size:16px" id="s">另篇</h2>"#,
            r#"<ol><li><a href="Text/one%20A.xhtml#s">另篇</a></li></ol>"#,
        ),
        (r#"<h2 style="font-size:16px">（三）</h2>"#, ""),
        (r#"<h2 style="font-size:16px">三</h2>"#, ""),
        (r#"<h2 style="font-size:16px">第二章</h2>"#, ""),
        (r#"<hr/><h2 style="font-size:16px">另章</h2>"#, ""),
    ] {
        let book = opening_epub(
            "晨曲",
            &format!(r#"{head}{next}<aside id="n" role="doc-footnote">[3] 曲名。</aside>"#),
            nav,
        );
        assert_eq!(book.document.blocks[1].kind, BlockKind::Heading, "{next}");
    }
    for (label, first, rest) in [
        ("山行(2)", "(2)", "<p>(2) 林下。</p>"),
        (
            "山行(2)",
            r##"<a id="r" href="#r">(2)</a>"##,
            "<p>林下。</p>",
        ),
        (
            "別集",
            r##"<a id="r" href="#r">(2)</a>"##,
            "<p>(2) 林下。</p>",
        ),
    ] {
        let book = opening_epub(label, &format!("<h2>{first}</h2><h2>山行</h2>{rest}"), "");
        assert_eq!(book.document.blocks[0], Block::heading(1, "(2)"));
        assert_eq!(book.document.blocks[1], Block::heading(2, "山行"));
    }
}

#[test]
fn epub_s2t_requires_matching_metadata_and_only_marked_positioned_text() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("校本.epub");
    let head = r##"<package xmlns="http://www.idpf.org/2007/opf" version="3.0" prefix="moye: https://github.com/xulianghhu/Moye#">
        <metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:title>萬里</dc:title><dc:language>zh-Hant</dc:language>
        <meta property="rendition:layout">pre-paginated</meta>"##;
    let page = r#"<html xmlns="http://www.w3.org/1999/xhtml"><body>
        <svg xmlns="http://www.w3.org/2000/svg" class="moye-s2t"><g class="moye-block" id="b0">
        <text transform="translate(503 65) rotate(90)">萬</text><text transform="translate(503 95) rotate(90)">里</text>
        </g></svg></body></html>"#;
    let read = |header: &str, body: &str, checked: &str| {
        let mut check = flate2::Crc::new();
        check.update(head.as_bytes());
        check.update(checked.as_bytes());
        let opf = format!(
            r#"{header}<meta property="moye:conversion">s2t-v1:{:08x}</meta></metadata>
            <manifest><item id="p" href="page.xhtml"/></manifest><spine><itemref idref="p"/></spine></package>"#,
            check.sum()
        );
        archive(
            &path,
            &[CONTAINER, (OPF.0, &opf), ("OEBPS/page.xhtml", body)],
        );
        import_file(&path).unwrap()
    };
    assert!(read(head, page, page).s2t_applied);
    assert!(!read(&head.replace("萬里", "万里"), page, page).s2t_applied);
    assert!(!read(head, &page.replace('萬', "万"), page).s2t_applied);
    // Even a matching checksum must not opt old pages or ordinary XHTML out of conversion.
    for body in [
        page.replace(r#" class="moye-s2t""#, ""),
        page.replace("503 65", "NaN 65"),
        page.replace("</body>", "<p>万里</p></body>"),
        "<html><body><p>万里</p></body></html>".into(),
    ] {
        let input = read(head, &body, &body);
        assert!(!input.s2t_applied);
        assert!(input.warnings.iter().any(|w| w.contains("简转繁标记")));
    }
}

#[test]
fn epub_checks_spine_units_and_semantic_sections_not_filenames_or_links() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("版權頁.epub");
    archive(
        &path,
        &[
            CONTAINER,
            (
                OPF.0,
                r#"<package><manifest><item id="a" href="copyright"/><item id="b" href="b"/><item id="c" href="c"/>
            </manifest><spine><itemref idref="a"/><itemref idref="b"/><itemref idref="c"/></spine></package>"#,
            ),
            (
                "OEBPS/copyright",
                "<html><body><p>版權所有。</p></body></html>",
            ),
            (
                "OEBPS/b",
                r#"<html><body role="doc-copyright"><p><a href="c">版權所有。</a></p></body></html>"#,
            ),
            (
                "OEBPS/c",
                r#"<html xmlns:epub="urn:epub"><body><p>書名。</p>
            <section epub:type="frontmatter copyright-page"><p>保留所有權利。</p></section>
            <article role="doc-copyright"><p>版權所有。</p></article>
            <section epub:type="copyright-page"><h1>版權頁</h1><p>版權所有。</p><h1>序</h1><p>原序。</p></section>
            </body></html>"#,
            ),
        ],
    );
    let result = import_file(&path).unwrap();
    assert_eq!(result.copyright_ranges, [3..4, 4..5]);
    assert_eq!(result.document.blocks.len(), 9);
    assert_eq!(result.document.blocks[8].text, "原序。");
}

#[test]
fn epub_requires_complete_cip_and_translation_records_and_keeps_mixed_pages() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("合編.epub");
    let cip = "<p>图书在版编目（CIP）数据</p><p>山水集/林小山著.—北京：示例出版社，2020</p>
        <p>ISBN 978-7-1234-5678-9</p><p>中国版本图书馆CIP数据核字（2020）第123456号</p>
        <p>责任编辑　甲</p><p>出版发行　示例出版社</p>";
    let translation = "<h1>版权信息</h1><p>River Village by Lee</p><p>Copyright © 2009 by Lee</p>
        <p>著作权合同登记号：图字01-2020-123号</p><p>书　名　江村志</p><p>译　者　李某</p>
        <p>ISBN 978-7-1234-5678-9</p><p>意见反馈微信：river</p>";
    for (a, b, found) in [
        (cip.to_owned(), translation.to_owned(), true),
        (
            cip.replace("<p>中国版本图书馆CIP数据核字（2020）第123456号</p>", ""),
            translation.replace("<p>译　者　李某</p>", ""),
            false,
        ),
        (
            format!("{cip}<p>本章考察古代出版制度。</p>"),
            format!("{translation}<p>本节专论旧籍出版。</p>"),
            false,
        ),
    ] {
        archive(
            &path,
            &[
                CONTAINER,
                (
                    OPF.0,
                    r#"<package><manifest><item id="a" href="a"/><item id="b" href="b"/></manifest>
                <spine><itemref idref="a"/><itemref idref="b"/></spine></package>"#,
                ),
                (
                    "OEBPS/a",
                    &format!("<html><head><title>版权页</title></head><body>{a}</body></html>"),
                ),
                ("OEBPS/b", &format!("<html><body>{b}</body></html>")),
            ],
        );
        let result = import_file(&path).unwrap();
        if found {
            assert_eq!(result.copyright_ranges, [0..6, 6..14]);
        } else {
            assert!(result.copyright_ranges.is_empty());
        }
    }
}

#[test]
fn epub_uses_spine_order_and_combines_nav_fragments_with_ncx_and_inline_glosses() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("book.epub");
    archive(
        &path,
        &[
            CONTAINER,
            OPF,
            (
                "OEBPS/章二.xhtml",
                "<html><body><p>終篇</p><p>正文。</p></body></html>",
            ),
            (
                "OEBPS/toc.ncx",
                r#"<ncx><navMap><navPoint><navLabel><text>終篇</text></navLabel><content src="章二.xhtml"/></navPoint></navMap></ncx>"#,
            ),
            (
                "OEBPS/nav.xhtml",
                r#"<!DOCTYPE html><html xmlns:epub="urn:epub"><body><nav epub:type="toc"><ol><li>
        <a href="Text/one%20A.xhtml">開篇</a><ol><li><a href="Text/one%20A.xhtml#s">小題</a></li></ol>
        </li></ol></nav></body></html>"#,
            ),
            (
                "OEBPS/Text/one A.xhtml",
                r#"<html><head><title>不入正文</title></head><body>
        <h1>開篇</h1><p>小題<span id="s" class="text-1">見《詩》</span></p>
        <p>甲<ruby>乙<rt>音</rt></ruby><br/>丙<span class="note">舊注</span></p>
        <aside role="doc-footnote"><p>注文</p></aside><img src="missing.png"/><script>不执行</script>
        <p hidden="hidden">隐藏</p></body></html>"#,
            ),
        ],
    );
    let result = import_file(&path).unwrap();
    assert_eq!(result.document.title, "詩集");
    assert_eq!(result.document.author, "唐人");
    let blocks = &result.document.blocks;
    assert_eq!(blocks.len(), 7);
    assert_eq!(blocks[0], Block::heading(1, "開篇"));
    assert_eq!(blocks[1], Block::heading(2, "小題見《詩》"));
    assert_eq!(blocks[2].text, "甲乙【音】");
    assert_eq!(blocks[3].text, "丙【舊注】");
    assert_eq!(blocks[4].kind, BlockKind::Note);
    assert_eq!(blocks[5], Block::heading(1, "終篇"));
    assert_eq!(blocks[6].text, "正文。");
    assert_eq!(result.warnings.len(), 1);
}

#[test]
fn epub_suppresses_only_the_caption_immediately_before_the_toc() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("别集.epub");
    let nav = r#"<h1>目錄</h1>
        <nav epub:type="toc"><ol><li><a href="Text/one%20A.xhtml#q">清晨</a>
          <ol><li><a href="Text/one%20A.xhtml#p">晨景</a></li></ol>
        </li><li><a href="章二.xhtml">暮色</a></li></ol></nav>"#;
    for (before, after) in [("", ""), ("<h1>目錄</h1><p>序言。</p>", "<p>跋。</p>")] {
        let body =
            format!(r#"<html xmlns:epub="urn:epub"><body>{before}{nav}{after}</body></html>"#);
        archive(
            &path,
            &[
                CONTAINER,
                OPF,
                ("OEBPS/nav.xhtml", &body),
                ("OEBPS/toc.ncx", "<ncx/>"),
                (
                    "OEBPS/Text/one A.xhtml",
                    r#"<html><body><div id="q">清晨</div><p><span id="p">晨景</span></p><p>山雨初晴</p></body></html>"#,
                ),
                (
                    "OEBPS/章二.xhtml",
                    "<html><body><h1>暮色</h1><p>晚霞映水</p></body></html>",
                ),
            ],
        );
        let book = import_file(&path).unwrap();
        assert!(book.warnings.is_empty());
        let mut expected = vec![
            Block::heading(1, "清晨"),
            Block::heading(2, "晨景"),
            Block::paragraph("山雨初晴"),
            Block::heading(1, "暮色"),
            Block::paragraph("晚霞映水"),
        ];
        if !before.is_empty() {
            expected.splice(
                0..0,
                [
                    Block::heading(1, "目錄"),
                    Block::paragraph("序言。"),
                    Block::paragraph("跋。"),
                ],
            );
        }
        assert_eq!(book.document.blocks, expected);
    }
}

#[test]
fn epub_omits_whole_line_contents_links_but_keeps_prose_and_same_file_chapters() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("江村志.epub");
    let opf = r#"<package><manifest><item id="i" href="i"/><item id="a" href="a"/><item id="b" href="b"/>
        <item id="n" href="toc.ncx" media-type="application/x-dtbncx+xml"/></manifest>
        <spine><itemref idref="i"/><itemref idref="a"/><itemref idref="b"/></spine>
        <guide><reference type="toc" href="i#start"/></guide></package>"#;
    let index = r#"<html><body><ul><li id="start"><a href="a#pref">前言</a>
        <ul><li><a href="b#river">江上<span>一篇</span></a></li></ul></li></ul></body></html>"#;
    let a = r##"<html><body><p>卷首。</p><h1>目录</h1><p>CONTENTS</p>
        <p><a href="#pref">序</a></p><p><a href="#main">目录学</a></p>
        <h1 id="pref">序</h1><p>岁时有记。</p><h1 id="main">目录学</h1><p>校记。</p></body></html>"##;
    let b = r#"<html><head><title>目录</title></head><body><h1 id="river">江上</h1>
        <p>此为<a href="a#pref">原序</a></p><p>另见<a href="a#main">正文</a></p></body></html>"#;
    archive(
        &path,
        &[
            CONTAINER,
            (OPF.0, opf),
            ("OEBPS/i", index),
            ("OEBPS/a", a),
            ("OEBPS/b", b),
            (
                "OEBPS/toc.ncx",
                r#"<ncx><navPoint><navLabel>目录</navLabel><content src="i"/></navPoint></ncx>"#,
            ),
        ],
    );
    let result = import_file(&path).unwrap();
    assert!(result.warnings.is_empty());
    assert_eq!(
        result.document.blocks,
        [
            Block::paragraph("卷首。"),
            Block::heading(1, "序"),
            Block::paragraph("岁时有记。"),
            Block::heading(1, "目录学"),
            Block::paragraph("校记。"),
            Block::heading(1, "江上"),
            Block::paragraph("此为原序"),
            Block::paragraph("另见正文"),
        ]
    );
}

#[test]
fn epub_verifies_a_dedicated_long_title_list_without_adding_fragment_headings() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("長題.epub");
    let long = format!("{}。並記所見", "溪山雨後與友同遊".repeat(13));
    let opf = r#"<package><manifest><item id="i" href="i"/><item id="a" href="a"/>
        <item id="b" href="b"/><item id="n" href="n" media-type="application/x-dtbncx+xml"/></manifest>
        <spine><itemref idref="i"/><itemref idref="a"/><itemref idref="b"/></spine>
        <guide><reference type="toc" href="i"/></guide></package>"#;
    let read = |more: &str, label: &str, href: &str| {
        let index = format!(
            r#"<html><head><title>目錄</title></head><body>
            <ul><li><a href="./a#intro">引言</a><ol><li><a href="{href}"><span>{label}</span></a></li>
            <li><a href="b#post">跋</a></li></ol></li></ul>{more}</body></html>"#
        );
        let ncx = format!(
            r#"<ncx><navPoint><navLabel>目錄</navLabel><content src="i"/></navPoint>
            <navPoint><navLabel>引言</navLabel><content src="a"/>
            <navPoint><navLabel>{long}</navLabel><content src="b"/></navPoint>
            <navPoint><navLabel>跋</navLabel><content src="b#post"/></navPoint></navPoint></ncx>"#
        );
        let work = format!(
            r##"<html><body><h2 id="real">{long}<a id="r" href="#d"><sup>[1]</sup></a></h2>
            <p>小序：雨霽。</p><p class="note"><a id="d" href="#r">[1]</a>題注。</p>
            <h2 id="post">跋</h2><p>書末。</p></body></html>"##
        );
        archive(
            &path,
            &[
                CONTAINER,
                (OPF.0, opf),
                ("OEBPS/n", &ncx),
                ("OEBPS/i", &index),
                (
                    "OEBPS/a",
                    r#"<html><body><h1 id="intro">引言</h1><p>凡例。</p></body></html>"#,
                ),
                ("OEBPS/b", &work),
            ],
        );
        import_file(&path).unwrap()
    };
    let input = read("", &long, "b#real");
    assert!(input.warnings.is_empty(), "{:?}", input.warnings);
    let blocks = &input.document.blocks;
    assert_eq!(blocks.len(), 7);
    assert_eq!(blocks[0], Block::heading(1, "引言"));
    assert_eq!(blocks[1], Block::paragraph("凡例。"));
    assert_eq!(blocks[2], Block::heading(2, format!("{long}[1]")));
    assert_eq!(blocks[3], Block::paragraph("小序：雨霽。"));
    assert_eq!(blocks[5], Block::heading(2, "跋"));
    let layout = imported_layout(input, Default::default());
    assert_eq!(layout.note_pairs(), 1);
    assert_eq!(layout.outline()[1].title, long);

    for (more, label, href) in [
        ("<p>同頁序文。</p>", long.as_str(), "b#real"),
        ("同頁序文。", &long, "b#real"),
        ("", "一段很長的正文。並不是篇名。", "b#real"),
        ("", &long, "absent#real"),
        ("", &long, "b#post"),
    ] {
        let mixed = read(more, label, href);
        assert!(mixed.document.blocks.iter().any(|b| b.text == label));
        if !more.is_empty() {
            assert!(mixed.document.blocks.iter().any(|b| b.text == "同頁序文。"));
        }
        assert!(mixed
            .document
            .blocks
            .iter()
            .any(|b| b.text == format!("{long}[1]")));
    }
}

#[test]
fn epub_retargets_misplaced_navigation_across_unlinked_spine_pages() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("溪山小集.epub");
    let opf = r#"<package><manifest><item id="a" href="a"/><item id="b" href="b"/>
        <item id="c" href="c"/><item id="n" href="nav" properties="nav"/></manifest>
        <spine><itemref idref="a"/><itemref idref="b"/><itemref idref="c"/></spine></package>"#;
    let nav = r#"<html><body><nav role="doc-toc"><ol>
        <li><a href="a#v">卷一</a><ol><li><a href="a#x">溪行</a></li><li><a href="a#y">晚渡</a></li></ol></li>
        <li><a href="b#v">卷二</a><ol><li><a href="b#x">溪行</a></li><li><a href="b#y">林居</a></li></ol></li>
        </ol></nav></body></html>"#;
    let a = r#"<html><body><h1>原序</h1><p>山中所見。</p><h1>溪山小集總目</h1>
        <p id="v">卷一</p><p id="x">溪行</p><p id="y">晚渡</p></body></html>"#;
    let b = r#"<html><body><p id="v">卷二</p><p id="x">溪行</p><p id="y">林居</p></body></html>"#;
    let c = r#"<html><body><h1>卷一</h1><p>溪行</p><p>春水。</p><h3>晚渡</h3><p>暮鐘。</p>
        <h1>卷二</h1><p>溪行</p><p>秋風。</p><p>林居</p><p>竹聲。</p>
        <h1>跋</h1><p>見<a href="a#x">溪行</a>二篇。</p></body></html>"#;
    archive(
        &path,
        &[
            CONTAINER,
            (OPF.0, opf),
            ("OEBPS/nav", nav),
            ("OEBPS/a", a),
            ("OEBPS/b", b),
            ("OEBPS/c", c),
        ],
    );
    let result = import_file(&path).unwrap();
    assert!(result.warnings.is_empty());
    assert_eq!(
        result.document.blocks,
        [
            Block::heading(1, "原序"),
            Block::paragraph("山中所見。"),
            Block::heading(1, "卷一"),
            Block::heading(2, "溪行"),
            Block::paragraph("春水。"),
            Block::heading(3, "晚渡"),
            Block::paragraph("暮鐘。"),
            Block::heading(1, "卷二"),
            Block::heading(2, "溪行"),
            Block::paragraph("秋風。"),
            Block::heading(2, "林居"),
            Block::paragraph("竹聲。"),
            Block::heading(1, "跋"),
            Block::paragraph("見溪行二篇。"),
        ]
    );
}

#[test]
fn epub_named_linked_list_keeps_adjacent_prose_and_the_real_fragment_targets() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("小橋集.epub");
    let opf = r#"<package><manifest><item id="a" href="a"/><item id="n" href="nav" properties="nav"/></manifest>
        <spine><itemref idref="a"/></spine></package>"#;
    let nav = r#"<html><body><nav role="doc-toc"><a href="a#list">小橋集目錄</a><a href="a#row">秋山</a></nav></body></html>"#;
    let a = r##"<html><body><h1 id="list">小橋集 目 錄</h1><p><a href="#a">春水</a></p>
        <p id="row"><a href="#b">秋山</a></p><p>序中見<a href="#a">春水</a>一篇。</p>
        <p id="a">春水</p><p>舟泛溪頭。</p><p id="b">秋山</p><p>紅葉照窗。</p></body></html>"##;
    archive(
        &path,
        &[CONTAINER, (OPF.0, opf), ("OEBPS/nav", nav), ("OEBPS/a", a)],
    );
    let result = import_file(&path).unwrap();
    assert!(result.warnings.is_empty(), "{:?}", result.warnings);
    assert_eq!(
        result.document.blocks,
        [
            Block::paragraph("序中見春水一篇。"),
            Block::heading(1, "春水"),
            Block::paragraph("舟泛溪頭。"),
            Block::heading(1, "秋山"),
            Block::paragraph("紅葉照窗。"),
        ]
    );
}

fn annotated_epub(first: &str, second: &str) -> moye_import::ImportResult {
    let dir = tempdir().unwrap();
    let path = dir.path().join("注本.epub");
    let page = |body: &str| {
        format!(
            r#"<html><head><link rel="stylesheet" href="book.css"/></head><body>{body}</body></html>"#
        )
    };
    archive(
        &path,
        &[
            CONTAINER,
            (
                OPF.0,
                r#"<package><manifest><item id="a" href="a"/><item id="b" href="b"/></manifest>
                <spine><itemref idref="a"/><itemref idref="b"/></spine></package>"#,
            ),
            ("OEBPS/a", &page(first)),
            ("OEBPS/b", &page(second)),
            ("OEBPS/book.css", ".ref,.ref2{font-size:smaller}"),
        ],
    );
    import_file(&path).unwrap()
}

#[test]
fn epub_rejoins_one_title_paragraph_even_after_a_full_stop() {
    let input = annotated_epub(
        r#"<h1>卷四</h1><p>卷4_8【溪上初霽，</p><p>與客過橋】</p><p>作者：何雲</p><p>雨歇。</p>
        <p>卷4_9【昨夜舟行。行至江口。</p><p>登臨有懷，因作此篇】</p>
        <p></p><p>林清江</p><p>江水入長天。</p>
        <section role="doc-copyright"><p>版權所有。</p></section>"#,
        "<p>卷4_10【山中，</p><p>寺後清泉出石罅中，聞隔嶺鐘聲遙應，遂攜茶登高看月】</p>
         <p>何雲</p><p>暮鐘遠。</p>",
    );
    let blocks = &input.document.blocks;
    assert_eq!(blocks[1], Block::heading(2, "卷4_8【溪上初霽，與客過橋】"));
    assert_eq!(blocks[2], Block::paragraph("作者：何雲"));
    assert_eq!(blocks[3], Block::paragraph("雨歇。"));
    assert_eq!(
        blocks[4],
        Block::heading(2, "卷4_9【昨夜舟行。行至江口。登臨有懷，因作此篇】")
    );
    assert_eq!(blocks[5], Block::paragraph("林清江"));
    assert_eq!(blocks[6], Block::paragraph("江水入長天。"));
    assert_eq!(input.copyright_ranges.len(), 1);
    assert_eq!(input.copyright_ranges[0], 7..8);
    assert_eq!(
        blocks[8],
        Block::heading(
            2,
            "卷4_10【山中，寺後清泉出石罅中，聞隔嶺鐘聲遙應，遂攜茶登高看月】"
        )
    );
}

#[test]
fn epub_full_navigation_label_is_not_inserted_before_its_split_heading() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("溪行.epub");
    let nav = r#"<html><body><nav role="doc-toc"><ol><li><a href="Text/one%20A.xhtml">卷一</a>
        <ol><li><a href="Text/one%20A.xhtml#first">卷1_8【溪流新漲。復過南橋】</a></li>
        <li><a href="Text/one%20A.xhtml#second">又題</a></li></ol></li></ol></nav></body></html>"#;
    let body = r#"<html><body><h1>卷一</h1><p id="first">卷1_8【溪流新漲。</p>
        <p>復過南橋】</p><p>林江</p><p>春水初生。</p><p id="second">又題</p><p>隔岸人家。</p></body></html>"#;
    archive(
        &path,
        &[
            CONTAINER,
            OPF,
            ("OEBPS/nav.xhtml", nav),
            ("OEBPS/toc.ncx", "<ncx/>"),
            ("OEBPS/Text/one A.xhtml", body),
            ("OEBPS/章二.xhtml", "<html><body/></html>"),
        ],
    );
    let input = import_file(&path).unwrap();
    assert!(input.warnings.is_empty());
    assert_eq!(
        input.document.blocks,
        [
            Block::heading(1, "卷一"),
            Block::heading(2, "卷1_8【溪流新漲。復過南橋】"),
            Block::paragraph("林江"),
            Block::paragraph("春水初生。"),
            Block::heading(2, "又題"),
            Block::paragraph("隔岸人家。"),
        ]
    );
}

#[test]
fn epub_keeps_separately_addressed_paragraphs_after_an_open_title() {
    for attribute in ["id", "name"] {
        let body = format!(
            r##"<h1>卷五</h1><p>卷5_1【行至橋頭，</p>
            <p {attribute}="tail">續遊有作】</p><p>周海</p><p>參看<a href="#tail">續篇</a>。</p>"##
        );
        let doc = annotated_epub(&body, "").document;
        assert_eq!(doc.blocks[1], Block::heading(2, "卷5_1【行至橋頭，"));
        assert_eq!(doc.blocks[2], Block::paragraph("續遊有作】"));
        assert_eq!(doc.blocks[4], Block::paragraph("參看續篇。"));
    }
}

#[test]
fn epub_does_not_complete_a_damaged_title_with_unrelated_text() {
    for second in [
        "<p>正文第一句。</p><p>後文】</p>",
        "<p>卷九</p><p>另卷】</p>",
        "<p>卷首】</p>",
        "<p>卷8_6【另一篇】</p>",
        "<h2>獨立小題】</h2>",
        "<p>題注：另本作江亭】</p>",
        "<p>異名【舊題】</p>",
        "<p>有注（另名）】</p>",
        "<p>晚雲遮小徑，暮色入溪流】</p>",
        "<p>未閉合</p>",
        "<p>後半】首句。</p>",
        "<p>後半】</p><p>無另署作者。</p>",
        "<hr/><p>分隔後】</p>",
        "<p>後半】</p><p/><hr/>",
        "<section><p>另節】</p></section>",
        r##"<p><a href="#other">另有連結】</a></p>"##,
        r#"<p class="note">校記】</p>"#,
        r#"<p class="annotation">舊題】</p>"#,
        r#"<p class="verse">清溪明月照】</p>"#,
        r#"<p role="doc-copyright">版權所有】</p>"#,
        r#"<section role="doc-copyright"><p>版權所有】</p></section>"#,
    ] {
        let first =
            format!("<h1>卷八</h1><p>卷8_5【未完，</p>{second}<p>張舟</p><p>山中有客。</p>");
        let doc = annotated_epub(&first, "").document;
        assert_eq!(doc.blocks[1].text, "卷8_5【未完，", "{second}");
        assert_eq!(doc.blocks.last().unwrap().text, "山中有客。");
    }
    let doc = annotated_epub(
        "<h1>卷八</h1><p>卷8_5【未完，</p>",
        "<p>來卷文字】</p><p>張舟</p><p>山中有客。</p>",
    )
    .document;
    assert_eq!(doc.blocks[1].text, "卷8_5【未完，");
    assert_eq!(doc.blocks[2].text, "來卷文字】");
    for first in [
        "卷8_6【題【別本，",
        "卷8_6【題】補注，",
        "卷8一_6【未完，",
        "卷8_12345【未完，",
        "卷8_6【孤舟過山下，",
        "海上行【題記，",
    ] {
        let body = format!("<h1>卷八</h1><p>{first}</p><p>暮色入溪流】</p><p>張舟</p>");
        let doc = annotated_epub(&body, "").document;
        assert_eq!(doc.blocks[1].text, first);
        assert_eq!(doc.blocks[2].text, "暮色入溪流】");
    }
}

#[test]
fn epub_unlinked_volume_heads_can_group_links_to_individual_works() {
    let first = r#"<h1>總目</h1><h2>卷一</h2><p><a href="b#a">暮雪</a></p>
        <h2>卷二</h2><p><a href="b#b">曉雨</a></p>"#;
    let second = r#"<h1>卷一</h1><p id="a">暮雪</p><p>一夜白。</p>
        <h1>卷二</h1><p id="b">曉雨</p><p>晨光清。</p>"#;
    let book = annotated_epub(first, second);
    assert!(book.warnings.is_empty());
    assert_eq!(
        book.document.blocks,
        [
            Block::heading(1, "卷一"),
            Block::heading(2, "暮雪"),
            Block::paragraph("一夜白。"),
            Block::heading(1, "卷二"),
            Block::heading(2, "曉雨"),
            Block::paragraph("晨光清。"),
        ]
    );
}

#[test]
fn epub_keeps_verse_and_fixed_source_blocks_even_if_the_lines_recur_as_headings() {
    let prose = "<h2>江上</h2><p>春水。</p><h2>山居</h2><p>新竹。</p>";
    let first = r#"<h1>目錄</h1><p class="verse">江上</p><p class="verse">山居</p>"#;
    let doc = annotated_epub(first, prose).document;
    assert_eq!(doc.blocks.len(), 7);
    assert_eq!(doc.blocks[1].kind, BlockKind::Verse);
    let page = |start: usize, lines: &[&str]| {
        let mut svg = String::from(r#"<svg xmlns="http://www.w3.org/2000/svg">"#);
        for (i, text) in lines.iter().enumerate() {
            let level = if text.ends_with('。') {
                ""
            } else {
                r#" role="heading" aria-level="1""#
            };
            svg.push_str(&format!(
                r#"<g class="moye-block" id="b{}"{level}><text>{text}</text></g>"#,
                i + start
            ));
        }
        svg + "</svg>"
    };
    let doc = annotated_epub(
        &page(0, &["目錄", "江上", "山居"]),
        &page(3, &["江上", "春水。", "山居", "新竹。"]),
    )
    .document;
    assert_eq!(doc.blocks.len(), 7);
    assert_eq!(doc.blocks[0], Block::heading(1, "目錄"));
}

#[test]
fn epub_sentence_superscripts_pair_with_separate_footnotes() {
    let input = annotated_epub(
        r#"<h1>溪橋記</h1><p>霧散。<a id="a" href="b#x"><sup>[27]</sup></a>舟行。
        「渡乎？」<sup><a id="b" href="b#y">[28]</a></sup>答曰可。</p>"#,
        r#"<p class="note"><a id="x" href="a#a">[27]</a> ，舊渡。</p>
        <aside role="doc-footnote"><p><a id="y" href="a#b">[28]</a>異文。</p></aside>"#,
    );
    let mut layout = imported_layout(input, Default::default());
    let page = layout.page(0).unwrap();
    let links = layout.note_links(&page);
    assert_eq!(
        links
            .iter()
            .map(|l| (l.source.block, l.target.block, l.definition))
            .collect::<Vec<_>>(),
        [(1, 2, false), (1, 3, false), (2, 1, true), (3, 1, true)]
    );
}

#[test]
fn epub_reused_fragments_follow_each_spine_path_not_nearby_numbers() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("重號.epub");
    archive(
        &path,
        &[
            CONTAINER,
            (
                OPF.0,
                r#"<package><manifest>
        <item id="a" href="A/body%201"/><item id="b" href="B/body%201"/>
        <item id="c" href="B/end"/><item id="d" href="A/end"/>
        </manifest><spine><itemref idref="a"/><itemref idref="b"/>
        <itemref idref="c"/><itemref idref="d"/></spine></package>"#,
            ),
            (
                "OEBPS/A/body 1",
                r#"<html><body><h1>㓆[9]<a id="ref"/> <a href="./end#n%31"><sup>[26]</sup></a></h1>
        <p>[26]只是例句。</p></body></html>"#,
            ),
            (
                "OEBPS/B/body 1",
                r#"<html><body><h1>秋集</h1><p>　溪<span class="text-1">見《山志》</span>。
        <sup><a id="ref" href="../B/end#n1">[26]</a></sup>雨。</p></body></html>"#,
            ),
            (
                "OEBPS/B/end",
                r#"<html><body><h1>附錄乙</h1>
        <aside id="n1" role="doc-endnote"><p><a href="body%201#ref">[26]</a>乙說。</p></aside></body></html>"#,
            ),
            (
                "OEBPS/A/end",
                r#"<html><body><h1>附錄甲</h1>
        <p class="note"><a name="n1"/><a href="body%201#ref">[26]</a>甲說。</p></body></html>"#,
            ),
        ],
    );
    let options = LayoutOptions {
        traditional: true,
        columns: 1,
        punctuation: Punctuation::Vermilion,
        ..Default::default()
    };
    let mut layout = imported_layout(import_file(&path).unwrap(), options);
    assert_eq!(layout.source_document().blocks[0].text, "㓆[9] [26]");
    assert_eq!(layout.note_pairs(), 2);
    assert_eq!(layout.outline()[0].title, "𠗣[9]");
    let first = layout.page(0).unwrap();
    assert_eq!(layout.progress().ready_pages, 1);
    assert_eq!(layout.rail(&first).0, "𠗣[9]");
    assert_eq!(layout.note_links(&first)[0].target.block, 7);
    let pages: Vec<_> = layout.pages().collect();
    let mut positions = Vec::new();
    for page in pages {
        for link in layout.note_links(&page) {
            let s = layout.source_range(link.source);
            let t = layout.source_position(link.target);
            positions.push((s.block, s.start, t.block, t.byte));
            let glyphs: Vec<_> = page
                .glyphs
                .iter()
                .filter(|g| {
                    g.source.block == link.source.block
                        && g.source.start >= link.source.start
                        && g.source.end <= link.source.end
                })
                .collect();
            assert_eq!(glyphs.len(), 4);
            assert!(glyphs
                .iter()
                .all(|g| g.vermilion && !g.hidden && g.font_size < 15.0 && g.y == link.y));
            assert!(glyphs.windows(2).all(|w| w[0].x < w[1].x));
        }
    }
    let a = "㓆[9] ".len();
    let b = "溪【見《山志》】。".len();
    assert_eq!(
        positions,
        [(0, a, 7, 0), (3, b, 5, 0), (5, 0, 3, b), (7, 0, 0, a)]
    );
    layout
        .reconfigure(LayoutOptions {
            smart: false,
            ..options
        })
        .unwrap();
    assert_eq!(layout.note_pairs(), 0);
    assert_eq!(layout.outline()[0].title, "𠗣[9] [26]");
    layout.reconfigure(options).unwrap();
    let last = layout
        .locate_source(SourcePosition { block: 7, byte: 0 })
        .unwrap();
    layout.remove(last, None).unwrap();
    assert_eq!(layout.note_pairs(), 1);
    assert!(layout.outline()[0].title.ends_with("[26]"));
    layout.undo().unwrap();
    assert_eq!(layout.page(0).unwrap(), first);
    assert_eq!(layout.note_pairs(), 2);
}

#[test]
fn epub_semantics_and_local_text_can_coexist_but_bad_links_never_guess() {
    let input = annotated_epub(
        r##"<h1>行記[99]<a href="#d" role="doc-noteref">[1]</a></h1>
        <aside role="doc-footnote" id="d">[1]異文。</aside>
        <p>風起(1)。</p><p>(1)舊說。</p>
        <h2>山<a id="r" href="#n"><sup>[2]</sup></a></h2>
        <p class="note"><a id="n" href="#r">[2]</a>山名。</p>
        <h2>圖<a href="https://example.invalid/#[3]">[3]</a><a href="#gone"><sup>[4]</sup></a>
        <a id="u" href="#v">[5]</a><a href="#two" role="doc-noteref">[6]</a>
        <a id="s" href="#z"><sup>[7]</sup></a><a href="#p"><sup>[08]</sup></a></h2>
        <p>[3]索引。</p><p>[4]失效。</p><p><a id="v" href="#u">[5]</a>互見。</p>
        <aside id="two" role="doc-footnote">[6]重號。</aside><span id="two"/>
        <p class="note"><a id="z" href="#wrong">[7]</a>回鏈不符。</p>
        <p class="note" id="p">[8]前導零不同。</p>
        <p>甲<a href="#shared" role="doc-noteref">[9]</a>乙<a href="#shared" role="doc-noteref">[9]</a></p>
        <aside id="shared" role="doc-footnote">[9]多引。</aside>"##,
        "<p>尾聲。</p>",
    );
    let layout = imported_layout(input, Default::default());
    let titles: Vec<_> = layout
        .outline()
        .into_iter()
        .filter(|e| !e.bookmark_only)
        .map(|e| e.title)
        .collect();
    assert_eq!(titles, ["行記[99]", "山", "圖[3][4][5][6][7][08]"]);
    assert_eq!(layout.note_pairs(), 3);
}

#[test]
fn epub_link_offsets_follow_hidden_blocks_partial_cuts_and_restore() {
    let input = annotated_epub(
        &format!(
            r#"<p>留。</p><p>{}㓆<a id="r" href="b#n"><sup>[3]</sup></a>。</p>"#,
            "山".repeat(42)
        ),
        r#"<h1>補記</h1><p class="note"><a id="n" href="a#r">[3]</a>字義。</p>"#,
    );
    let options = LayoutOptions {
        columns: 1,
        traditional: true,
        omit_copyright: true,
        ..Default::default()
    };
    let mut layout = LayoutSession::new_imported_with_notes(
        input.document,
        options,
        true,
        std::iter::once(0..1).collect(),
        false,
        input.note_anchors,
    )
    .unwrap();
    let verify = |layout: &mut LayoutSession| {
        let byte = layout.source_document().blocks[1].text.find("[3]").unwrap();
        let original = SourcePosition { block: 1, byte };
        let at = layout.locate_source(original).unwrap();
        let page = layout.page(at).unwrap();
        let link = layout.note_links(&page)[0];
        assert_eq!(layout.source_range(link.source).start, byte);
        assert_eq!(
            layout.source_position(link.target),
            SourcePosition { block: 3, byte: 0 }
        );
        let at = layout.locate(link.target).unwrap();
        let end = layout.page(at).unwrap();
        assert_eq!(
            layout.source_position(layout.note_links(&end)[0].target),
            original
        );
    };
    verify(&mut layout);
    layout.remove(0, Some(0)).unwrap();
    verify(&mut layout);
    layout
        .reconfigure(LayoutOptions {
            omit_copyright: false,
            ..options
        })
        .unwrap();
    layout.remove(0, None).unwrap();
    assert_eq!(layout.note_pairs(), 1);
    layout.restore().unwrap();
    verify(&mut layout);
}

#[test]
fn epub_reciprocal_labels_must_disambiguate_both_ends_after_contents_removal() {
    let mut input = annotated_epub(
        r##"<h1>目錄</h1><p>溪上</p><p>秋日</p>
        <h1>溪上</h1><p>甲<sup><a id="r" href="#d">[1]</a></sup>。
        乙<sup><a id="r" href="#d">[2]</a></sup>。</p>
        <aside id="d" role="doc-footnote"><a href="#r">[2]</a>乙說。</aside>
        <aside id="d" role="doc-footnote"><a href="#r">[1]</a>甲說。</aside>
        <h1>秋日</h1><p>丙<a href="#dup" id="r3"><sup>[3]</sup></a>。</p>
        <p class="note"><a id="dup" href="#r3">[3]</a>重。</p>
        <p class="note"><a id="dup" href="#r3">[3]</a>重。</p>"##,
        "<p>末。</p>",
    );
    assert_eq!(input.document.blocks[0].text, "溪上");
    input.copyright_ranges.push(2..3);
    let mut layout = imported_layout(input, Default::default());
    let first = layout.page(0).unwrap();
    let targets = layout
        .note_links(&first)
        .into_iter()
        .filter(|l| !l.definition)
        .map(|l| l.target.block)
        .collect::<Vec<_>>();
    assert_eq!(targets, [3, 2]);
    assert_eq!(layout.note_pairs(), 2);
    layout
        .reconfigure(LayoutOptions {
            omit_copyright: true,
            ..Default::default()
        })
        .unwrap();
    assert_eq!(layout.note_pairs(), 1);
    let first = layout.page(0).unwrap();
    assert_eq!(
        layout
            .source_position(layout.note_links(&first)[0].target)
            .block,
        3
    );
}

#[test]
fn txt_sentence_references_need_corroboration_and_restart_in_each_article() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("湖畔筆記.txt");
    fs::write(
        &path,
        "# 春水\n橋〔3〕，舟過。〔4〕天晴。\n〔3〕舊橋。\n〔4〕小舟。\n\
        # 秋山\n風起！〔4〕客至〔5〕。\n〔4〕山風。\n〔5〕訪客。\n\
        # 冬夜\n霜［7］已降。［8］月出。\n［7］白霜。［8］又作落。\n\
        # 歲末\n明年何往？【09】未定。\n# 尾注\n【09】來年。",
    )
    .unwrap();
    let mut layout =
        LayoutSession::new(import_file(&path).unwrap().document, Default::default()).unwrap();
    let pages: Vec<_> = layout.pages().collect();
    let references: Vec<_> = pages
        .iter()
        .flat_map(|p| layout.note_links(p))
        .filter(|l| !l.definition)
        .map(|l| (l.source.block, l.target.block))
        .collect();
    assert_eq!(
        references,
        [(1, 2), (1, 3), (5, 6), (5, 7), (9, 10), (9, 10), (12, 14)]
    );
}

#[test]
fn epub_restarted_superscripts_identify_notes_without_inventing_links() {
    let input = annotated_epub(
        r##"<h1>目录学</h1><p>甲<span class="sup">[1]</span>。</p><p>[1] 溪畔。</p>
        <p>乙<sup><a href="#missing">[1]</a></sup>。</p><p>[1] 桥边。</p>
        <p>丙<sup>①</sup>。</p><p>①集解。</p><p class="note">校记。</p><p>舟过山前。</p>"##,
        "<p>另见正文。</p>",
    );
    let note = |s| Block {
        kind: BlockKind::Note,
        ..Block::paragraph(s)
    };
    assert_eq!(
        input.document.blocks,
        [
            Block::heading(1, "目录学"),
            Block::paragraph("甲[1]。"),
            note("[1] 溪畔。"),
            Block::paragraph("乙[1]。"),
            note("[1] 桥边。"),
            Block::paragraph("丙①。"),
            note("①集解。"),
            note("校记。"),
            Block::paragraph("舟过山前。"),
            Block::paragraph("另见正文。"),
        ]
    );
    let mut layout = imported_layout(input, Default::default());
    assert_eq!(layout.note_pairs(), 0);
    assert_eq!(layout.sample_pages().notes.unwrap().source.block, 2);
    assert_eq!(layout.outline()[1].block, 2);
}

#[test]
fn epub_requires_visible_exact_superscripts_and_stops_at_paragraph_boundaries() {
    let input = annotated_epub(
        r#"<h1>前言</h1>
        <p>甲<span class="small sup">[01]</span>。</p>
        <p class="z-first-np"><b>[01]</b> 初。</p><p class="z-np">续。</p>
        <p class="z-last-np">末。</p><p class="z-np">已完。</p>
        <p>原文[1]。</p><p>[1] 非上标。</p>
        <p>甲<sup>[1]</sup>。</p><p>[01] 号不同。</p>
        <p>乙<sup>[1234]</sup>。</p><p>[1234] 过长。</p>
        <p>丙<sup hidden="hidden">①</sup>。</p><p>①隐文。</p>
        <p>丁<sup>①甲</sup>。</p><p>①并非单号。</p>
        <p>戊<sup>③</sup>。</p><p>插入正文。</p><p>③不相邻。</p>
        <p>己<sup>④</sup>。</p><p>④</p>
        <p>并见<sup>[7]</sup>。</p><p>[7]。没有释文。</p>
        <p>庚<sup>⑤</sup>。</p><p role="heading">⑤标题</p><p>⑤章外。</p>
        <p>辛<sup>⑥</sup>。</p><p class="z-first-np">⑥另注。</p><h2>小题</h2>
        <p class="z-np">不能续。</p>
        <p>壬<sup>⑳</sup>。</p><p class="z-first-np">⑳卷末。</p>"#,
        r#"<p class="z-np">另卷。</p><p>新章<sup>⑦</sup>。</p><hr/><p>⑦不跨界。</p>"#,
    );
    let notes: Vec<_> = input
        .document
        .blocks
        .iter()
        .filter(|b| b.kind == BlockKind::Note)
        .map(|b| b.text.as_str())
        .collect();
    assert_eq!(notes, ["[01] 初。", "续。", "末。", "⑥另注。", "⑳卷末。"]);
}

#[test]
fn epub_commentary_classes_do_not_override_titles_or_leak_to_other_chapters() {
    let input = annotated_epub(
        r#"<h1 class="heading-01">卷上<span class="text-1">原题</span></h1>
        <div class="ref"><p>注文。</p></div><div class="ref2">又注。</div>
        <p>【集解】旧说。</p><p>【索隱】别说。</p><p>【正义】按语。</p>
        <h1>【集解】新题</h1><div class="ref">普通引用。</div>
        <p role="heading">【正義】另一题</p><p>【索隐】</p><p>文中【集解】。</p>
        <p>卷末<sup>①</sup>。</p>"#,
        r#"<p>①不连上卷。</p><div class="ref2">普通段落。</div>
        <p>又<span class="text-1">一段</span>。</p>"#,
    );
    let blocks = input.document.blocks;
    assert_eq!(blocks[0], Block::heading(1, "卷上原题"));
    assert!(blocks[1..6].iter().all(|b| b.kind == BlockKind::Note));
    assert_eq!(blocks[6], Block::heading(1, "【集解】新题"));
    assert_eq!(blocks[8], Block::heading(1, "【正義】另一题"));
    assert!(blocks[6..].iter().all(|b| b.kind != BlockKind::Note));
    assert_eq!(blocks.last().unwrap().text, "又一段。");
}

#[test]
fn epub_text_1_glosses_keep_their_source_and_adjacent_note_numbers() {
    let input = annotated_epub(
        r#"<h1>山記</h1>
        <p>　碑文<span class="text-1">見《山志》</span>續<sup>[7]</sup>。</p>
        <p>[7]水<span class="text-1">詳《水經》</span>。</p>
        <p>甲<sup>①</sup>。</p><p class="a-first-np">①校。</p>
        <p class="a-last-np">又<span class="text-1">按：別本</span>。</p>"#,
        r#"<p>溪<span class="text-1">旧注：江</span>桥<span class="text-1">详《郡志》</span>。</p>"#,
    );
    let blocks = &input.document.blocks;
    assert_eq!(blocks[1], Block::paragraph("碑文【見《山志》】續[7]。"));
    assert_eq!(blocks[2].text, "[7]水詳《水經》。");
    assert_eq!(blocks[5].text, "又按：別本。");
    assert!([2, 4, 5].iter().all(|&i| blocks[i].kind == BlockKind::Note));
    assert_eq!(blocks[6].text, "溪【旧注：江】桥【详《郡志》】。");
    let mut layout =
        LayoutSession::new_with_chapter_flow(input.document, Default::default(), true).unwrap();
    let gloss = layout.sample_pages().gloss.unwrap().source;
    assert_eq!((gloss.block, gloss.byte), (1, "碑文".len()));
    let page = layout.page(0).unwrap();
    let links = layout.note_links(&page);
    assert_eq!(links.len(), 2);
    assert_eq!(links[0].source.start, "碑文【見《山志》】續".len());
    assert_eq!(links[1].target.byte, links[0].source.start);
}

#[test]
fn epub_text_1_requires_a_direct_leaf_in_unbracketed_body_text() {
    let input = annotated_epub(
        r#"<p>志<span class="text-1">舊注：外篇</span>。</p>
        <p>　<span class="text-1">見《甲》</span>首。<br/><span class="text-1">按：乙</span>。</p>
        <p>丙<span class="text-1">详《<b>丁</b>》</span>戊<b><span class="text-1">按：己</span></b>。</p>
        <p>庚【<span class="text-1">按：辛</span>】<span class="text-1">〔旧注：壬〕</span>。</p>
        <p role="heading">题<span class="text-1">见《癸》</span></p>
        <p>卷三<span class="text-1">按：别题</span></p>"#,
        r#"<p class="note">校<span class="text-1">按：不套</span>。</p>
        <p>文<span class="text-1">一般文字</span><span class="text-10">见《子》</span>。</p>
        <p>文[<span class="text-1">按：甲</span>]［<span class="text-1">詳《乙》</span>］
        又<span class="text-1">按：丙</span>見<span class="text-1">詳《丁》</span>。</p>"#,
    );
    let blocks = &input.document.blocks;
    assert_eq!(blocks[0].text, "志【舊注：外篇】。");
    assert_eq!(blocks[1].text, "見《甲》首。");
    assert_eq!(blocks[2].text, "按：乙。");
    assert_eq!(blocks[3].text, "丙详《丁》戊按：己。");
    assert_eq!(blocks[4].text, "庚【按：辛】〔旧注：壬〕。");
    assert_eq!(blocks[5], Block::heading(1, "题见《癸》"));
    assert_eq!(blocks[6], Block::heading(1, "卷三按：别题"));
    assert_eq!(blocks[7].text, "校按：不套。");
    assert_eq!(blocks[8].text, "文一般文字见《子》。");
    assert_eq!(
        blocks[9].text,
        "文[按：甲]［詳《乙》］ 又【按：丙】見【詳《丁》】。"
    );
}

#[test]
fn epub_text_1_style_evidence_stays_with_its_own_commentary_section() {
    let input = annotated_epub(
        r#"<h1 class="heading-01">上卷<span class="text-1">原題</span></h1>
        <p>碑文<span class="text-1">異本作川</span>續。</p>
        <div class="ref2"><p>校本<span class="text-1">按：原注</span>。</p></div>
        <p>溪<span class="text-1">異名</span><span class="text-1">【舊注】</span>。</p>
        <p>甲<span class="text-1">[1]</span>乙<span class="text-1">①</span>。　<span class="text-1"> </span></p>
        <h2 class="heading-02">另章</h2><p>同頁<span class="text-1">尋常文字</span>。</p>"#,
        r#"<h1 class="heading-01">下卷</h1><p>另章<span class="text-1">普通詞語</span>。</p>
        <p>明示<span class="text-1">见《山志》</span>續。</p>"#,
    );
    let blocks = input.document.blocks;
    assert_eq!(blocks[0], Block::heading(1, "上卷原題"));
    assert_eq!(blocks[1].text, "碑文【異本作川】續。");
    assert_eq!(blocks[2].kind, BlockKind::Note);
    assert_eq!(blocks[2].text, "校本按：原注。");
    assert_eq!(blocks[3].text, "溪【異名】【舊注】。");
    assert_eq!(blocks[4].text, "甲[1]乙①。");
    assert_eq!(blocks[6].text, "同頁尋常文字。");
    assert_eq!(blocks[8].text, "另章普通詞語。");
    assert_eq!(blocks[9].text, "明示【见《山志》】續。");
}

#[test]
fn epub_stops_a_linked_index_before_prose_or_another_label_for_the_same_target() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("遊記.epub");
    let opf = r#"<package><manifest><item id="a" href="a"/><item id="b" href="b"/></manifest>
        <spine><itemref idref="a"/><itemref idref="b"/></spine></package>"#;
    for (href, label) in [
        ("#pre", "卷首另有小序，詳見原書。"),
        ("#note", "此條見卷末校記。"),
        ("a#%70re", "參閱小序"),
        ("./b#river", "溪行異本"),
    ] {
        let a = format!(
            r##"<html><body><h1>目錄</h1><p>CONTENTS</p>
            <p><a href="#pre">小序</a></p><p><a href="b#river">溪行</a></p>
            <p><a href="{href}"><span>{label}</span></a></p>
            <p><a href="#pre">小序</a></p><h1 id="pre">小序</h1>
            <p id="note">原書有闕。</p></body></html>"##
        );
        archive(
            &path,
            &[
                CONTAINER,
                (OPF.0, opf),
                ("OEBPS/a", &a),
                (
                    "OEBPS/b",
                    r#"<html><body><h1 id="river">溪行</h1></body></html>"#,
                ),
            ],
        );
        let result = import_file(&path).unwrap();
        assert!(result.warnings.is_empty());
        assert_eq!(
            result.document.blocks,
            [
                Block::paragraph(label),
                Block::paragraph("小序"),
                Block::heading(1, "小序"),
                Block::paragraph("原書有闕。"),
                Block::heading(1, "溪行"),
            ],
            "{href}: {label}"
        );
    }
}

#[test]
fn epub_fails_on_encrypted_or_missing_spine_and_unsafe_references() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("bad.epub");
    archive(
        &path,
        &[
            CONTAINER,
            OPF,
            (
                "META-INF/encryption.xml",
                r#"<encryption><CipherReference URI="OEBPS/Text/one%20A.xhtml"/></encryption>"#,
            ),
        ],
    );
    assert!(import_file(&path).unwrap_err().to_string().contains("加密"));
    for href in [
        "absent.xhtml",
        "../../other.xhtml",
        "https://example.invalid/book",
        "%2e%2e/%2e%2e/doc",
    ] {
        let markup = format!(
            r#"<package><manifest><item id="a" href="{href}"/></manifest><spine><itemref idref="a"/></spine></package>"#
        );
        archive(&path, &[CONTAINER, (OPF.0, &markup)]);
        assert!(matches!(import_file(&path), Err(ImportError::Invalid(_))));
    }
    archive(
        &path,
        &[(
            "META-INF/container.xml",
            r#"<!DOCTYPE c [<!ENTITY a "扩展">]><c>&a;</c>"#,
        )],
    );
    assert!(import_file(&path).unwrap_err().to_string().contains("实体"));
}
