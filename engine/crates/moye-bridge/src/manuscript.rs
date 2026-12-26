//! A manuscript is the current editable source, never a printing or an undo log.
use super::{open, validate_book, Error, ResultData};
use base64::{engine::general_purpose::STANDARD, Engine};
use moye_export::BookOptions;
use moye_layout::LayoutSession;
use moye_model::{
    Annotation, BlockKind, Document, FlowSettings, LayoutOptions, NoteAnchor, Origin, Plate,
    SourcePosition, SourceRange,
};
use serde::{Deserialize, Serialize};
use std::{
    borrow::Cow,
    collections::{BTreeMap, BTreeSet, HashMap},
    fs::File,
    io::{self, Read, Write},
    ops::Range,
    path::{Path, PathBuf},
};
use tempfile::NamedTempFile;

const MAGIC: &[u8] = b"MOYE-MANUSCRIPT ";
const VERSION: &[u8] = b"1";
const MAX_BYTES: usize = 128 * 1024 * 1024;

#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
struct Manuscript<'a> {
    document: Cow<'a, Document>,
    source_s2t: bool,
    chapter_flow: bool,
    copyright_ranges: Vec<Range<usize>>,
    note_anchors: Cow<'a, [NoteAnchor]>,
    names: Vec<SourcePosition>,
    #[serde(default)]
    flow: Cow<'a, FlowSettings>,
    #[serde(default)]
    annotations: Cow<'a, [Annotation]>,
    #[serde(default)]
    annotations_hidden: bool,
    #[serde(default)]
    origins: Cow<'a, [Origin]>,
    #[serde(default)]
    plates: Cow<'a, [Plate]>,
    #[serde(default)]
    plate_assets: BTreeMap<String, String>,
    options: LayoutOptions,
    book: BookOptions,
    editor: Option<Editor>,
}

// Only hand-entered manuscripts have a second representation. Preserve blank
// lines, heading whitespace and line endings without guessing at literal "# ".
#[derive(Serialize, Deserialize)]
#[serde(deny_unknown_fields)]
pub(super) struct Editor {
    text: String,
    suspect_columns: Option<Vec<SourceRange>>,
    collation_notes: Option<String>,
}

#[derive(Serialize)]
pub(super) struct Info {
    options: LayoutOptions,
    book: BookOptions,
    editor: Option<EditorInfo>,
}

#[derive(Serialize)]
struct EditorInfo {
    #[serde(flatten)]
    editor: Editor,
    title: String,
    author: String,
    headings: Vec<(usize, u8, usize)>,
}

fn invalid() -> Error {
    Error {
        code: "invalid_manuscript",
        message: "墨叶书稿损坏、内容不符或不完整，请选择其他保存的副本。".into(),
    }
}

fn too_large() -> Error {
    Error {
        code: "manuscript_limit",
        message: "书稿超过 128 MiB 或 30 万段，请分卷保存。".into(),
    }
}

fn io_error(error: io::Error) -> Error {
    Error {
        code: "manuscript_io",
        message: format!("书稿文件操作失败：{error}"),
    }
}

impl Manuscript<'_> {
    fn validate(&self) -> Result<Vec<(usize, u8, usize)>, Error> {
        validate_book(&self.book)?;
        let blocks = &self.document.blocks;
        if blocks.len() > 300_000 {
            return Err(too_large());
        }
        let slice = |s: SourceRange| {
            blocks
                .get(s.block)
                .and_then(|b| b.text.get(s.start..s.end))
                .filter(|s| !s.is_empty())
                .ok_or_else(invalid)
        };
        // A cut may leave a single endpoint. Keep it reserved, but never
        // let a duplicate or inconsistent pair create a link on reopening.
        let mut pairs = HashMap::new();
        for anchor in self.note_anchors.iter() {
            if let Some(id) = anchor.pair {
                let label = slice(anchor.source)?;
                if let Some((previous, definition)) = pairs.insert(id, (label, anchor.definition)) {
                    if definition || !anchor.definition || previous != label {
                        return Err(invalid());
                    }
                }
            }
        }
        let mut headings = Vec::new();
        if let Some(editor) = &self.editor {
            if !self.note_anchors.is_empty() || !self.copyright_ranges.is_empty() || self.source_s2t
            {
                return Err(invalid());
            }
            let mut lines = editor.text.split(['\r', '\n']).filter(|s| {
                !s.trim_matches(|c: char| c.is_whitespace() || c == '\u{feff}')
                    .is_empty()
            });
            for (i, block) in blocks.iter().enumerate() {
                let prefix = lines
                    .next()
                    .and_then(|s| s.strip_suffix(&block.text))
                    .ok_or_else(invalid)?;
                match block.kind {
                    BlockKind::Paragraph if prefix.is_empty() => (),
                    BlockKind::Heading => {
                        let spaces = prefix
                            .strip_prefix(&"#".repeat(block.level.into()))
                            .ok_or_else(invalid)?;
                        if spaces.is_empty() || !spaces.bytes().all(|b| matches!(b, b' ' | b'\t')) {
                            return Err(invalid());
                        }
                        headings.push((i, block.level, prefix.len()));
                    }
                    _ => return Err(invalid()),
                }
            }
            if lines.next().is_some() {
                return Err(invalid());
            }
            let mut last = (0, 0);
            for &span in editor.suspect_columns.iter().flatten() {
                slice(span)?;
                if (span.block, span.start) < last {
                    return Err(invalid());
                }
                last = (span.block, span.end);
            }
        }
        Ok(headings)
    }
}

pub(super) fn save(
    layout: &LayoutSession,
    path: PathBuf,
    book: BookOptions,
    editor: Option<Editor>,
) -> Result<ResultData, Error> {
    if !path
        .extension()
        .is_some_and(|ext| ext.eq_ignore_ascii_case("moye"))
    {
        return Err(Error {
            code: "invalid_request",
            message: "请保存为 .moye 书稿。".into(),
        });
    }
    // Save every referenced plate, even in a hidden commentary block, but
    // never copy unused images from the undo cache or the original scan.
    let mut plate_assets = BTreeMap::new();
    for plate in layout.plates() {
        if !plate_assets.contains_key(&plate.asset) {
            let image = layout.plate_asset(&plate.asset).ok_or_else(invalid)?;
            plate_assets.insert(plate.asset.clone(), STANDARD.encode(image));
        }
    }
    let snapshot = Manuscript {
        document: Cow::Borrowed(layout.source_document()),
        source_s2t: layout.source_s2t(),
        chapter_flow: layout.chapter_flow(),
        copyright_ranges: layout.copyright_ranges(),
        note_anchors: Cow::Borrowed(layout.note_anchors()),
        names: layout.name_positions().collect(),
        flow: Cow::Borrowed(layout.flow_settings()),
        annotations: Cow::Borrowed(layout.annotations()),
        annotations_hidden: !layout.annotations_visible(),
        origins: Cow::Borrowed(layout.origins()),
        plates: Cow::Borrowed(layout.plates()),
        plate_assets,
        options: layout.options(),
        book,
        editor,
    };
    snapshot.validate()?;
    let bytes = serde_json::to_vec(&snapshot).map_err(|_| invalid())?;
    if bytes.len() > MAX_BYTES {
        return Err(too_large());
    }
    let parent = path
        .parent()
        .filter(|p| !p.as_os_str().is_empty())
        .unwrap_or(Path::new("."));
    let mut staged = NamedTempFile::new_in(parent).map_err(io_error)?;
    staged.write_all(MAGIC).map_err(io_error)?;
    staged.write_all(VERSION).map_err(io_error)?;
    writeln!(staged, " {:08x}", crc32fast::hash(&bytes)).map_err(io_error)?;
    staged.write_all(&bytes).map_err(io_error)?;
    staged.as_file().sync_all().map_err(io_error)?;
    staged.persist_noclobber(&path).map_err(|e| {
        if e.error.kind() == io::ErrorKind::AlreadyExists {
            Error {
                code: "already_exists",
                message: "同名文件已存在，请重新保存，不会覆盖原件。".into(),
            }
        } else {
            io_error(e.error)
        }
    })?;
    Ok(ResultData::SavedManuscript { path })
}

pub(super) fn read(path: &Path) -> Result<ResultData, Error> {
    let mut bytes = Vec::new();
    File::open(path)
        .map_err(io_error)?
        .take((MAX_BYTES + 64) as u64)
        .read_to_end(&mut bytes)
        .map_err(io_error)?;
    let end = bytes
        .iter()
        .take(64)
        .position(|&b| b == b'\n')
        .ok_or_else(invalid)?;
    let header = bytes[..end].strip_prefix(MAGIC).ok_or_else(invalid)?;
    let mut fields = header.split(|&b| b == b' ');
    if fields.next() != Some(VERSION) {
        return Err(Error {
            code: "unsupported_manuscript",
            message: "不支持此书稿版本，请用保存该书稿的墨叶版本打开。".into(),
        });
    }
    let payload = &bytes[end + 1..];
    if payload.len() > MAX_BYTES || bytes.len() == MAX_BYTES + 64 {
        return Err(too_large());
    }
    if fields.next() != Some(format!("{:08x}", crc32fast::hash(payload)).as_bytes())
        || fields.next().is_some()
    {
        return Err(invalid());
    }
    let snapshot: Manuscript = serde_json::from_slice(payload).map_err(|_| invalid())?;
    drop(bytes);
    let headings = snapshot.validate()?;
    let editor = snapshot.editor.map(|editor| EditorInfo {
        editor,
        title: snapshot.document.title.clone(),
        author: snapshot.document.author.clone(),
        headings,
    });
    let mut layout = LayoutSession::new_imported_with_notes(
        snapshot.document.into_owned(),
        snapshot.options,
        snapshot.chapter_flow,
        snapshot.copyright_ranges,
        snapshot.source_s2t,
        snapshot.note_anchors.into_owned(),
    )
    .map_err(|_| invalid())?;
    layout.load_names(snapshot.names).map_err(|_| invalid())?;
    if *snapshot.flow != FlowSettings::default() {
        layout
            .load_flow_settings(snapshot.flow.into_owned())
            .map_err(|_| invalid())?;
    }
    layout
        .load_annotations(snapshot.annotations.into_owned())
        .map_err(|_| invalid())?;
    layout.show_annotations(!snapshot.annotations_hidden);
    let assets: BTreeSet<_> = snapshot.plates.iter().map(|p| &p.asset).collect();
    if !assets.into_iter().eq(snapshot.plate_assets.keys()) {
        return Err(invalid());
    }
    for (id, encoded) in snapshot.plate_assets {
        let image = STANDARD.decode(encoded).map_err(|_| invalid())?;
        layout.load_plate_asset(&id, image).map_err(|_| invalid())?;
    }
    layout
        .load_plates(snapshot.plates.into_owned())
        .map_err(|_| invalid())?;
    layout
        .load_origins(snapshot.origins.into_owned())
        .map_err(|_| invalid())?;
    let info = Info {
        options: snapshot.options,
        book: snapshot.book,
        editor,
    };
    open(layout, Some(Vec::new()), Some(Box::new(info)))
}
