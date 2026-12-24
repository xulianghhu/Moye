use moye_import::{import_file, ImportError, PdfEdition};
use moye_layout::LayoutSession;
use moye_model::Block;
use std::fs;
use std::path::Path;
use std::process::Command;
use tempfile::tempdir;

// The tracked punctuation face exercises subsetting and missing-glyph warnings.
const TEST_FONT: &[u8] = include_bytes!("../../../../resources/fonts/InkWood.ttf");

fn batch(dir: &Path) -> Command {
    fs::write(dir.join("InkLeaf.ttf"), TEST_FONT).unwrap();
    let mut command = Command::new(env!("CARGO_BIN_EXE_moye-cli"));
    command
        .current_dir(dir)
        .env("MOYE_FONTS_DIR", dir)
        .arg("--export");
    command
}

#[test]
fn portable_cli_finds_nested_and_flat_fonts_without_an_override() {
    let temp = tempdir().unwrap();
    let dir = temp.path();
    let exe = dir.join(format!("moye-cli{}", std::env::consts::EXE_SUFFIX));
    fs::copy(env!("CARGO_BIN_EXE_moye-cli"), &exe).unwrap();
    let drafts = dir.join("文稿");
    fs::create_dir(&drafts).unwrap();
    fs::write(drafts.join("稿.txt"), "山。").unwrap();
    for path in ["resources/fonts", "Resources"] {
        let fonts = dir.join(path);
        fs::create_dir_all(&fonts).unwrap();
        let primary = fonts.join("InkLeaf.ttf");
        fs::write(&primary, TEST_FONT).unwrap();
        let result = Command::new(&exe)
            .env_remove("MOYE_FONTS_DIR")
            .current_dir(&drafts)
            .args(["--export", ".", "稿.txt"])
            .output()
            .unwrap();
        assert!(result.status.success(), "{path}: {result:?}");
        fs::remove_file(primary).unwrap();
    }
}

#[test]
fn scans_once_in_order_and_uses_the_filtered_converted_book() {
    let temp = tempfile::Builder::new().prefix("moye").tempdir().unwrap();
    let dir = temp.path();
    for folder in ["二", "一", ".隐藏", "稿件.Pages", "工具.app", "末"] {
        fs::create_dir(dir.join(folder)).unwrap();
    }
    for name in [
        ".秘密.txt",
        "~$稿.txt",
        "备份.md",
        ".隐藏/稿.txt",
        "稿件.Pages/稿.txt",
        "工具.app/稿.txt",
    ] {
        fs::write(dir.join(name), "略。").unwrap();
    }
    let first = "# 版权页\n版权所有。\n# 云\n风过。";
    fs::write(dir.join("一/同名.TXT"), first).unwrap();
    fs::write(dir.join("二/同名.txt"), "# 山\n水。").unwrap();
    #[cfg(unix)]
    {
        std::os::unix::fs::symlink(dir, dir.join("二/循环")).unwrap();
        std::os::unix::fs::symlink("一/同名.TXT", dir.join("另名.txt")).unwrap();
    }
    let mut command = batch(dir);
    command.args([
        "--epub",
        "--traditional",
        "--no-cover",
        "--wood",
        "--half-rail",
        "--omit-copyright",
        "--font",
        "ming",
        "末",
        ".",
        "一/同名.TXT",
        "一",
    ]);
    #[cfg(unix)]
    command.arg("另名.txt");
    let result = command.output().unwrap();
    assert!(result.status.success(), "{result:?}");
    let log = String::from_utf8(result.stdout).unwrap();
    assert_eq!(log.lines().count(), 2, "{log}");
    assert!(log.starts_with("同名・繁體豎排.epub　2 页　1 条目录"));
    assert!(log.contains("已跳过 1 个") && log.contains("InkColumnOne.ttf"));
    let read = |name: &str| {
        import_file(&dir.join("末").join(name))
            .unwrap()
            .document
            .blocks
    };
    assert_eq!(
        read("同名・繁體豎排.epub"),
        [Block::heading(1, "雲"), Block::paragraph("風過。")]
    );
    assert_eq!(
        read("同名・繁體豎排 (2).epub"),
        [Block::heading(1, "山"), Block::paragraph("水。")]
    );
    assert_eq!(fs::read_to_string(dir.join("一/同名.TXT")).unwrap(), first);
    assert_eq!(fs::read_dir(dir.join("末")).unwrap().count(), 2);
}

#[test]
fn reprinting_an_epub_converts_only_the_unprocessed_manuscript() {
    let temp = tempdir().unwrap();
    let dir = temp.path();
    fs::write(dir.join("稿.txt"), "# 一出剧院\n万里【里面】。").unwrap();
    let mut input = "稿.txt";
    for (name, enable) in [
        ("甲.epub", false),
        ("乙.epub", true),
        ("丙.epub", false),
        ("丁.epub", true),
    ] {
        let mut command = batch(dir);
        if enable {
            command.arg("--traditional");
        }
        let result = command.args(["--epub", ".", input]).output().unwrap();
        assert!(result.status.success(), "{result:?}");
        let log = String::from_utf8(result.stdout).unwrap();
        let output = dir.join(log.split_once('　').unwrap().0);
        let document = import_file(&output).unwrap().document;
        let expected = if name == "甲.epub" {
            [
                Block::heading(1, "一出剧院"),
                Block::paragraph("万里【里面】。"),
            ]
        } else {
            [
                Block::heading(1, "一出劇院"),
                Block::paragraph("萬里【裏面】。"),
            ]
        };
        assert_eq!(document.blocks, expected, "{log}");
        fs::rename(output, dir.join(name)).unwrap();
        input = name;
    }
}

#[test]
fn failures_do_not_replace_originals_or_block_later_books() {
    let temp = tempdir().unwrap();
    let dir = temp.path();
    fs::write(dir.join("损坏.epub"), b"invalid").unwrap();
    fs::write(dir.join("好稿.txt"), "山青水秀。").unwrap();
    let existing = dir.join("好稿・豎排.pdf");
    fs::write(&existing, b"original").unwrap();
    let result = batch(dir)
        .args(["--font=kai", ".", "缺失.txt", "损坏.epub", "好稿.txt"])
        .output()
        .unwrap();
    assert_eq!(result.status.code(), Some(1));
    let errors = String::from_utf8(result.stderr).unwrap();
    assert!(errors.contains("缺失.txt") && errors.contains("损坏.epub"));
    let log = String::from_utf8(result.stdout).unwrap();
    assert!(log.starts_with("好稿・豎排 (2).pdf　3 页　1 条目录"));
    assert!(log.contains("未识别到章节"));
    assert_eq!(fs::read(&existing).unwrap(), b"original");
    let edition = dir.join("好稿・豎排 (2).pdf");
    assert!(matches!(
        import_file(&edition),
        Err(ImportError::PdfEdition)
    ));
    let manuscript = import_file(&dir.join("好稿.txt")).unwrap().document;
    let mut session = LayoutSession::new(manuscript, Default::default()).unwrap();
    let body = dir.join("僅正文.pdf");
    moye_export::export_pdf(&mut session, &body, dir).unwrap();
    let rejected = batch(dir).arg(".").arg(&body).output().unwrap();
    assert_eq!(rejected.status.code(), Some(1));
    assert!(String::from_utf8(rejected.stderr)
        .unwrap()
        .contains("墨叶成书"));
    assert!(!dir.join("僅正文・豎排.pdf").exists());
    assert!(!dir.join("僅正文・題簽版.pdf").exists());
}

#[test]
fn rebinds_verified_editions_without_routing_them_through_layout() {
    let temp = tempdir().unwrap();
    let dir = temp.path();
    fs::write(dir.join("底稿.txt"), "# 云\n春风[1]。\n[1]桥东。").unwrap();
    let made = batch(dir).args([".", "底稿.txt"]).output().unwrap();
    assert!(made.status.success(), "{made:?}");
    let generated = dir.join("底稿・豎排.pdf");
    let read = |path: &Path| PdfEdition::read(fs::File::open(path).unwrap()).unwrap();
    let original = read(&generated);
    let mut pdf = lopdf::Document::load(&generated).unwrap();
    let info = pdf.trailer.get(b"Info").unwrap().as_reference().unwrap();
    pdf.get_dictionary_mut(info)
        .unwrap()
        .set("Creator", lopdf::text_string("墨叶 · 古籍排印 1.5.2"));
    pdf.save(dir.join("偽本.pdf")).unwrap();
    let existing = dir.join("底稿・豎排・無封面.pdf");
    fs::write(&existing, "已有输出").unwrap();
    let run = batch(dir)
        .args([
            "--no-cover",
            "--traditional",
            "--font=ming",
            "--omit-copyright",
            ".",
            "偽本.pdf",
            "底稿・豎排.pdf",
        ])
        .output()
        .unwrap();
    assert_eq!(run.status.code(), Some(1));
    assert!(String::from_utf8(run.stderr).unwrap().contains("偽本.pdf"));
    assert!(!dir.join("偽本・無封面.pdf").exists());
    let log = String::from_utf8(run.stdout).unwrap();
    assert!(
        log.starts_with("底稿・豎排・無封面 (2).pdf　2 页　1 条目录"),
        "{log}"
    );
    assert!(log.contains("不重排") && !log.contains("已使用本地词典"));
    assert_eq!(fs::read_to_string(existing).unwrap(), "已有输出");
    let bare = dir.join("底稿・豎排・無封面 (2).pdf");
    let removed = read(&bare);
    assert_eq!(removed.contents_start(), 0);
    assert_eq!(removed.outline(), original.outline());
    let add = batch(dir).arg(".").arg(&bare).output().unwrap();
    assert!(add.status.success(), "{add:?}");
    let rebound = dir.join("底稿・豎排・無封面 (2)・題簽版.pdf");
    let saved = read(&rebound);
    assert_eq!(saved.outline(), original.outline());
    assert_eq!(saved.links(), original.links());
    let new = lopdf::Document::load(rebound).unwrap();
    for id in pdf.page_iter().skip(1) {
        assert_eq!(
            pdf.get_page_content(id).unwrap(),
            new.get_page_content(id).unwrap()
        );
    }
    assert_eq!(fs::read(generated).unwrap(), original.original());
    assert_eq!(fs::read(bare).unwrap(), removed.original());
}

#[test]
fn html_batch_writes_a_single_file_without_replacing_an_earlier_book() {
    let temp = tempdir().unwrap();
    let dir = temp.path();
    fs::write(dir.join("游記.txt"), "# 溪山\n水色。").unwrap();
    let existing = dir.join("游記・豎排.html");
    fs::write(&existing, "先前成品").unwrap();
    let run = batch(dir)
        .args(["--html", "--no-cover", ".", "游記.txt"])
        .output()
        .unwrap();
    assert!(run.status.success(), "{run:?}");
    let log = String::from_utf8(run.stdout).unwrap();
    assert!(
        log.starts_with("游記・豎排 (2).html　2 页　1 条目录"),
        "{log}"
    );
    let html = fs::read_to_string(dir.join("游記・豎排 (2).html")).unwrap();
    assert!(html.contains(r##"href="#p2-b0"><span>溪山</span>"##));
    assert_eq!(fs::read_to_string(existing).unwrap(), "先前成品");
    assert_eq!(fs::read_dir(dir).unwrap().count(), 4);
}

#[test]
fn malformed_arguments_are_distinct_from_an_empty_batch() {
    let temp = tempdir().unwrap();
    let dir = temp.path();
    for args in [
        &["."][..],
        &["--font"],
        &["--font=invalid", ".", "."],
        &["--font=iansui", ".", "."],
        &["--font", "sung", ".", "."],
        &["--font=genryu", ".", "."],
        &["--font", "huninn", ".", "."],
        &["--unknown", ".", "."],
        &["--epub", "--html", ".", "."],
        &["--html", "--epub", ".", "."],
    ] {
        let result = batch(dir).args(args).output().unwrap();
        assert_eq!(result.status.code(), Some(2));
        assert!(String::from_utf8(result.stderr).unwrap().contains("用法"));
    }
    let result = batch(dir).args([".", "."]).output().unwrap();
    assert_eq!(result.status.code(), Some(1));
    assert!(String::from_utf8(result.stderr)
        .unwrap()
        .contains("没有可导出的文稿"));
}
