//! Desktop batch export. Ship `resources/fonts/` beside the executable, or set
//! `MOYE_FONTS_DIR` to the directory containing the bundled InkLeaf fonts.
//! `moye-cli --export --font ming --half-rail out drafts book.docx` uses an
//! existing output directory. Exit 0: all done, 1: no books or partial
//! failure, 2: invalid arguments. Diagnostics go to stderr.

mod inputs;

use inputs::Inputs;
use moye_export::{
    export_book_epub, export_book_html, export_book_pdf, BodyFace, BookOptions, ExportError,
    ExportResult,
};
use moye_import::{open_file, ImportedFile};
use moye_layout::LayoutSession;
use moye_model::{LayoutOptions, Punctuation};
use serde::de::{value, Deserialize};
use std::env;
use std::error::Error;
use std::ffi::{OsStr, OsString};
use std::io;
use std::path::{Path, PathBuf};
use std::process::ExitCode;

const USAGE: &str = "用法：moye-cli --export [--epub | --html] [--traditional] [--no-cover] \
[--vermilion | --wood] [--half-rail] [--omit-copyright] [--font=字面 | --font 字面] \
输出目录 输入文件或文件夹…\n\
字面：kai（默认）、ming、wenkai、zhuque、serif、hei\n\
默认生成 PDF，--epub 生成定版 EPUB，--html 生成单文件离线翻页书。\n\
核验通过的墨叶成书 PDF 仅可换签或用 --no-cover 去封面；EPUB 和 HTML 使用原页图版，不重排正文。\n\
请使用已有输出目录；字库放在程序旁的 resources/fonts/ 或由 MOYE_FONTS_DIR 指定。";

#[derive(Default, PartialEq, Eq)]
enum Format {
    #[default]
    Pdf,
    Epub,
    Html,
}

#[derive(Default)]
struct Options {
    book: BookOptions,
    layout: LayoutOptions,
    format: Format,
}

fn face(name: &str) -> Result<BodyFace, String> {
    BodyFace::deserialize(value::StrDeserializer::<value::Error>::new(name))
        .map_err(|_| format!("未知正文字体：{name}"))
}

fn parse(
    mut args: impl Iterator<Item = OsString>,
) -> Result<(Options, PathBuf, Vec<PathBuf>), String> {
    if args.next().as_deref() != Some(OsStr::new("--export")) {
        return Err("请以 --export 启动批量导出。".into());
    }
    let mut options = Options::default();
    let mut paths = Vec::new();
    let mut flags = true;
    while let Some(arg) = args.next() {
        if flags && arg.as_encoded_bytes().starts_with(b"-") {
            match arg.to_str() {
                Some("--") => flags = false,
                Some("--epub") if options.format != Format::Html => options.format = Format::Epub,
                Some("--html") if options.format != Format::Epub => options.format = Format::Html,
                Some("--epub" | "--html") => return Err("--epub 与 --html 不能同时使用。".into()),
                Some("--traditional") => options.layout.traditional = true,
                Some("--no-cover") => options.book.cover = false,
                Some("--vermilion" | "--wood") => {
                    options.layout.punctuation = Punctuation::Vermilion
                }
                Some("--half-rail") => options.layout.half_rail = true,
                Some("--omit-copyright") => options.layout.omit_copyright = true,
                Some("--font") => {
                    let name = args.next().ok_or("--font 缺少字面名称。")?;
                    options.book.face = face(name.to_str().ok_or("字面名称无效。")?)?;
                }
                flag => {
                    let name = flag
                        .and_then(|s| s.strip_prefix("--font="))
                        .ok_or_else(|| format!("未知选项：{}", arg.to_string_lossy()))?;
                    options.book.face = face(name)?;
                }
            }
        } else if arg.is_empty() {
            return Err("路径不能为空。".into());
        } else {
            paths.push(PathBuf::from(arg));
        }
    }
    if paths.len() < 2 {
        return Err("请提供输出目录及至少一个输入路径。".into());
    }
    Ok((options, paths.remove(0), paths))
}

fn fonts_dir() -> io::Result<PathBuf> {
    if let Some(path) = env::var_os("MOYE_FONTS_DIR") {
        if path.is_empty() {
            return Err(io::Error::new(
                io::ErrorKind::InvalidInput,
                "MOYE_FONTS_DIR 为空",
            ));
        }
        return Ok(path.into());
    }
    let exe = env::current_exe()?;
    let bin = exe
        .parent()
        .ok_or_else(|| io::Error::other("无法定位程序目录"))?;
    let adjacent = bin.join("resources/fonts");
    if adjacent.join("InkLeaf.ttf").try_exists()? {
        return Ok(adjacent);
    }
    // Existing portable installations keep the fonts directly in Resources.
    let portable = bin.join("Resources");
    if portable.join("InkLeaf.ttf").try_exists()? {
        return Ok(portable);
    }
    if bin.ends_with("MacOS") {
        return Ok(bin.join("../Resources"));
    }
    // Also support a local Cargo build, without embedding the checkout path.
    if let Some(target) = bin.ancestors().find(|p| p.ends_with("engine/target")) {
        return Ok(target.join("../../resources/fonts"));
    }
    Ok(adjacent)
}

impl Options {
    fn convert(&self, source: &Path, dir: &Path, fonts: &Path) -> Result<String, Box<dyn Error>> {
        let mut stem = source
            .file_stem()
            .and_then(OsStr::to_str)
            .ok_or("文件名无效")?
            .to_owned();
        while stem.len() > 212 {
            stem.pop();
        }
        let imported = match open_file(source, true)? {
            ImportedFile::Manuscript(imported) => imported,
            ImportedFile::Edition(edition) => {
                let write = match self.format {
                    Format::Pdf => moye_edition::export_pdf,
                    Format::Epub => moye_edition::export_epub,
                    Format::Html => moye_edition::export_html,
                };
                stem.push_str(if self.book.cover {
                    "・題簽版"
                } else {
                    "・無封面"
                });
                let entries = edition.outline().iter().filter(|e| e.is_printed()).count();
                return self.save(
                    dir,
                    fonts,
                    &stem,
                    entries,
                    vec![moye_edition::READ_ONLY_NOTICE.into()],
                    |path| write(&edition, path, fonts, &self.book),
                );
            }
        };
        let mut warnings = imported.warnings;
        let mut session = LayoutSession::new_imported_with_notes(
            imported.document,
            self.layout,
            true,
            imported.copyright_ranges,
            imported.s2t_applied,
            imported.note_anchors,
        )?;
        let entries = session
            .outline()
            .iter()
            .filter(|e| !e.bookmark_only)
            .count();
        let skipped = session.skipped_copyright_units();
        if skipped != 0 {
            warnings.push(format!(
                "已跳过 {skipped} 个独立版权页或章节，原文件未修改。"
            ));
            if entries == 0 && session.source_document().blocks.iter().any(|b| b.level > 0) {
                warnings.push("过滤后没有章节，目录仅列书名。".into());
            }
        }
        if let Some(notice) = session.traditional_notice() {
            warnings.push(notice.into());
        }
        stem.push_str(if self.layout.traditional {
            "・繁體豎排"
        } else {
            "・豎排"
        });
        let write = match self.format {
            Format::Pdf => export_book_pdf,
            Format::Epub => export_book_epub,
            Format::Html => export_book_html,
        };
        self.save(dir, fonts, &stem, entries, warnings, |path| {
            write(&mut session, path, fonts, &self.book)
        })
    }

    fn save(
        &self,
        dir: &Path,
        fonts: &Path,
        stem: &str,
        entries: usize,
        mut warnings: Vec<String>,
        mut write: impl FnMut(&Path) -> Result<ExportResult, ExportError>,
    ) -> Result<String, Box<dyn Error>> {
        let ext = match self.format {
            Format::Pdf => "pdf",
            Format::Epub => "epub",
            Format::Html => "html",
        };
        for copy in 1..=9999 {
            let name = if copy == 1 {
                format!("{stem}.{ext}")
            } else {
                format!("{stem} ({copy}).{ext}")
            };
            let result = match write(&dir.join(&name)) {
                Err(ExportError::AlreadyExists) => continue,
                Err(ExportError::ReadFont { name, source }) => {
                    return Err(format!(
                        "无法读取 {}：{source}；请检查 MOYE_FONTS_DIR。",
                        fonts.join(format!("{name}.ttf")).display()
                    )
                    .into());
                }
                other => other?,
            };
            warnings.extend(result.warnings);
            let mut line = format!("{name}　{} 页　{} 条目录", result.pages, entries.max(1));
            for warning in warnings {
                line.push(' ');
                line.push_str(&warning);
            }
            return Ok(line);
        }
        Err("同名文件过多，请选择其他输出目录。".into())
    }
}

fn main() -> ExitCode {
    let (options, dir, roots) = match parse(env::args_os().skip(1)) {
        Ok(args) => args,
        Err(e) => {
            eprintln!("{e}\n{USAGE}");
            return ExitCode::from(2);
        }
    };
    if !dir.is_dir() {
        eprintln!("输出目录不存在或无法访问：{}", dir.display());
        return ExitCode::FAILURE;
    }
    // Finish discovery before creating any output, even for in-place batches.
    let Inputs { files, errors, .. } = Inputs::scan(roots);
    let mut failed = !errors.is_empty();
    for error in errors {
        eprintln!("{error}");
    }
    if files.is_empty() {
        eprintln!("没有可导出的文稿。");
        return ExitCode::FAILURE;
    }
    let fonts = match fonts_dir() {
        Ok(dir) => dir,
        Err(e) => {
            eprintln!("无法定位字库：{e}");
            return ExitCode::FAILURE;
        }
    };
    for path in files {
        match options.convert(&path, &dir, &fonts) {
            Ok(line) => println!("{line}"),
            Err(e) => {
                failed = true;
                eprintln!("{}：{e}", path.display());
            }
        }
    }
    if failed {
        ExitCode::FAILURE
    } else {
        ExitCode::SUCCESS
    }
}
