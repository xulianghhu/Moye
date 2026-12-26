//! ABI v1. Each request transfers a document once or at most one complete page.

mod export;
mod manuscript;

use base64::{engine::general_purpose::STANDARD, Engine};
use moye_edition::EditionSession;
use moye_export::{
    automatic_slip, BodyPaper, BookOptions, BookPart, BookPlan, BookPreview, CoverScheme,
    CoverSlip, ExportError, ExportProgress,
};
use moye_import::{ImportError, ImportedFile};
use moye_layout::{LayoutError, LayoutSession};
use moye_model::{
    Annotation, AnnotationLayer, Document, FlowChoice, Folio, LayoutOptions, LayoutProgress,
    NoteLink, Origin, OutlineEntry, Page, Plate, SourcePosition, SourceRange, Stamp,
};
use serde::{de, Deserialize, Serialize};
use std::{
    collections::HashMap,
    ffi::{c_char, CString},
    fmt,
    marker::PhantomData,
    ops::RangeInclusive,
    panic::catch_unwind,
    path::PathBuf,
    slice,
    sync::{Arc, LazyLock, Mutex},
};

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct ColumnEndpoint {
    index: usize,
    column: u16,
}

#[derive(Deserialize)]
#[serde(deny_unknown_fields)]
struct PlateSpec {
    columns: u16,
    caption: String,
    image: Option<String>,
}

#[derive(Serialize)]
struct OpeningParagraph {
    block: usize,
    opening_block: usize,
    text: String,
    changed: bool,
    before: bool,
    after: bool,
}

// Serde also accepts positional arrays for structs and ranges. Require
// named fields for edit endpoints and book options.
#[derive(Default)]
struct Named<T>(T);

impl<'de, T: Deserialize<'de>> Deserialize<'de> for Named<T> {
    fn deserialize<D: de::Deserializer<'de>>(data: D) -> Result<Self, D::Error> {
        struct Fields<T>(PhantomData<T>);
        impl<'de, T: Deserialize<'de>> de::Visitor<'de> for Fields<T> {
            type Value = Named<T>;

            fn expecting(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
                f.write_str("带字段名的对象")
            }

            fn visit_map<M: de::MapAccess<'de>>(self, map: M) -> Result<Self::Value, M::Error> {
                T::deserialize(de::value::MapAccessDeserializer::new(map)).map(Named)
            }
        }
        data.deserialize_map(Fields(PhantomData))
    }
}

#[derive(Deserialize)]
#[serde(tag = "op", rename_all = "snake_case", deny_unknown_fields)]
enum Request {
    PaperTexture {
        paper: BodyPaper,
    },
    CoverTexture {
        scheme: CoverScheme,
    },
    Open {
        document: Document,
        #[serde(default)]
        origins: Vec<Origin>,
        #[serde(default)]
        options: LayoutOptions,
        #[serde(default)]
        chapter_flow: bool,
    },
    OpenFile {
        path: PathBuf,
        #[serde(default)]
        allow_edition: bool,
        #[serde(default)]
        options: LayoutOptions,
        #[serde(default)]
        chapter_flow: bool,
    },
    SaveManuscript {
        session: u64,
        path: PathBuf,
        book: Named<BookOptions>,
        #[serde(default, deserialize_with = "present")]
        editor: Option<Named<manuscript::Editor>>,
    },
    OpenManuscript {
        path: PathBuf,
    },
    OpenPreview {
        session: u64,
    },
    Export(export::Request),
    ExportStart(export::Request),
    ExportPoll {
        session: u64,
        job: u64,
    },
    ExportCancel {
        session: u64,
        job: u64,
    },
    BookPage {
        session: u64,
        part: BookPart,
        index: usize,
        #[serde(default)]
        book: Named<BookOptions>,
        #[serde(default)]
        defer_targets: bool,
        #[serde(default)]
        proof: bool,
    },
    EditionPage {
        session: u64,
        part: BookPart,
        index: usize,
        #[serde(default, deserialize_with = "present")]
        render_scale: Option<moye_edition::RenderScale>,
        #[serde(default, deserialize_with = "present")]
        book: Option<Named<BookOptions>>,
    },
    Page {
        session: u64,
        index: usize,
    },
    CollationSource {
        session: u64,
    },
    OpeningText {
        session: u64,
        anchors: Vec<SourcePosition>,
    },
    Locate {
        session: u64,
        source: SourcePosition,
    },
    LocateRetained {
        session: u64,
        source: SourcePosition,
        #[serde(default)]
        plate: bool,
    },
    SamplePages {
        session: u64,
        #[serde(default, deserialize_with = "present")]
        current: Option<usize>,
    },
    Configure {
        session: u64,
        options: LayoutOptions,
    },
    SetName {
        session: u64,
        range: Named<SourceRange>,
        enabled: bool,
    },
    FlowChoice {
        session: u64,
        range: Named<SourceRange>,
        expected: String,
    },
    SetFlow {
        session: u64,
        range: Named<SourceRange>,
        expected: String,
        choice: Named<FlowChoice>,
    },
    SetCanonOnly {
        session: u64,
        enabled: bool,
    },
    MarkName {
        session: u64,
        range: Named<SourceRange>,
        expected: String,
        enabled: bool,
    },
    AnnotationsAt {
        session: u64,
        range: Named<SourceRange>,
        expected: String,
    },
    Annotate {
        session: u64,
        annotation: Named<Annotation>,
        expected: String,
        remove: bool,
    },
    ShowAnnotations {
        session: u64,
        visible: bool,
    },
    Replace {
        session: u64,
        range: Named<SourceRange>,
        expected: String,
        text: String,
    },
    SetFolio {
        session: u64,
        range: Named<SourceRange>,
        expected: String,
        #[serde(deserialize_with = "Deserialize::deserialize")]
        folio: Option<Named<Folio>>,
    },
    SetPlate {
        session: u64,
        range: Named<SourceRange>,
        expected: String,
        #[serde(deserialize_with = "Deserialize::deserialize")]
        plate: Option<Named<PlateSpec>>,
    },
    PlateImage {
        session: u64,
        asset: String,
    },
    Remove {
        session: u64,
        index: usize,
        #[serde(default, deserialize_with = "present")]
        column: Option<u16>,
    },
    RemoveColumns {
        session: u64,
        start: Named<ColumnEndpoint>,
        end: Named<ColumnEndpoint>,
    },
    RemovePages {
        session: u64,
        ranges: Vec<Named<RangeInclusive<usize>>>,
    },
    Undo {
        session: u64,
    },
    Restore {
        session: u64,
    },
    Progress {
        session: u64,
    },
    Close {
        session: u64,
    },
}

// Only omission selects the default. An explicit null is not a valid value.
fn present<'de, D: de::Deserializer<'de>, T: Deserialize<'de>>(
    data: D,
) -> Result<Option<T>, D::Error> {
    T::deserialize(data).map(Some)
}

#[derive(Serialize)]
struct FileInfo {
    title: String,
    author: String,
    warnings: Vec<String>,
}

#[derive(Serialize)]
struct PageNotes {
    note_pairs: usize,
    note_links: Vec<NoteLink>,
    #[serde(skip_serializing_if = "Option::is_none")]
    reserved_source: Option<SourcePosition>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    stamps: Vec<Stamp>,
    #[serde(skip_serializing_if = "Option::is_none")]
    annotations: Option<Box<AnnotationLayer>>,
    #[serde(skip_serializing_if = "Option::is_none")]
    annotations_visible: Option<bool>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    origins: Vec<Origin>,
    #[serde(skip_serializing_if = "Vec::is_empty")]
    plate_specs: Vec<Plate>,
    #[serde(skip_serializing_if = "HashMap::is_empty")]
    plate_sources: HashMap<usize, String>,
}

#[derive(Serialize)]
struct Sample {
    kind: &'static str,
    index: usize,
    source: SourcePosition,
}

#[derive(Serialize)]
struct UndoCorrection {
    range: SourceRange,
    original: Option<String>,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    flow: bool,
    #[serde(skip_serializing_if = "std::ops::Not::not")]
    annotation: bool,
    #[serde(skip_serializing_if = "Option::is_none")]
    illustration: Option<&'static str>,
}

#[derive(Serialize)]
struct ReadingStatus {
    canon_only: bool,
    hidden_blocks: Vec<usize>,
}

impl ReadingStatus {
    fn from_layout(layout: &LayoutSession) -> Option<Self> {
        let flow = layout.flow_settings();
        let commentary = flow
            .paragraphs
            .iter()
            .filter(|(_, p)| p.layer.is_commentary());
        (flow.canon_only || commentary.clone().next().is_some()).then(|| Self {
            canon_only: flow.canon_only,
            hidden_blocks: if flow.canon_only {
                commentary.map(|&(b, _)| b).collect()
            } else {
                Vec::new()
            },
        })
    }
}

#[derive(Serialize)]
#[serde(untagged)]
enum ResultData {
    SavedManuscript {
        path: PathBuf,
    },
    Annotations {
        items: Vec<Annotation>,
    },
    PaperTexture {
        jpeg_base64: Option<String>,
    },
    Edition {
        session: u64,
        #[serde(flatten)]
        file: FileInfo,
        progress: LayoutProgress,
        outline: Vec<OutlineEntry>,
        edition: Box<moye_edition::EditionInfo>,
    },
    EditionPage(Box<moye_edition::EditionPage>),
    Book {
        session: u64,
        #[serde(skip_serializing_if = "Option::is_none")]
        manuscript: Option<Box<manuscript::Info>>,
        #[serde(skip_serializing_if = "std::ops::Not::not")]
        has_illustrations: bool,
        outline: Vec<OutlineEntry>,
        progress: LayoutProgress,
        #[serde(flatten)]
        file: Option<FileInfo>,
        #[serde(skip_serializing_if = "Option::is_none")]
        can_undo: Option<bool>,
        #[serde(skip_serializing_if = "Option::is_none")]
        can_restore: Option<bool>,
        #[serde(skip_serializing_if = "Option::is_none")]
        undo_correction: Option<UndoCorrection>,
        #[serde(skip_serializing_if = "Option::is_none")]
        reading: Option<ReadingStatus>,
    },
    FlowChoice {
        choice: FlowChoice,
        heading: bool,
    },
    Export(export::Output),
    ExportStarted {
        job: u64,
    },
    ExportRunning {
        job: u64,
        done: bool,
        #[serde(flatten)]
        progress: ExportProgress,
    },
    ExportDone {
        job: u64,
        done: bool,
        output: export::Output,
    },
    ExportStop {
        accepted: bool,
    },
    Page {
        page: Option<Page>,
        progress: LayoutProgress,
        #[serde(flatten)]
        notes: PageNotes,
    },
    CollationSource {
        title: String,
        author: String,
        blocks: Vec<(u8, String)>,
        skipped: usize,
    },
    OpeningText {
        paragraphs: Vec<OpeningParagraph>,
    },
    BookPage {
        #[serde(flatten)]
        preview: Box<BookPreview>,
        #[serde(skip_serializing_if = "HashMap::is_empty")]
        forms: HashMap<String, (char, bool)>,
        #[serde(skip_serializing_if = "HashMap::is_empty")]
        originals: HashMap<usize, String>,
        #[serde(skip_serializing_if = "Vec::is_empty")]
        proof_stops: Vec<usize>,
        automatic_slip: CoverSlip,
        #[serde(flatten)]
        notes: PageNotes,
    },
    Locate {
        index: usize,
        #[serde(skip_serializing_if = "Option::is_none")]
        source: Option<SourcePosition>,
        progress: LayoutProgress,
    },
    SamplePages {
        samples: Vec<Sample>,
        checked_pages: usize,
        progress: LayoutProgress,
    },
    Progress {
        progress: LayoutProgress,
        #[serde(skip_serializing_if = "Option::is_none")]
        outline: Option<Vec<OutlineEntry>>,
        #[serde(flatten)]
        file: Option<FileInfo>,
    },
    Close {},
}

#[derive(Debug, Serialize)]
struct Error {
    code: &'static str,
    message: String,
}

impl From<LayoutError> for Error {
    fn from(error: LayoutError) -> Self {
        let code = match error {
            LayoutError::EmptyDocument
            | LayoutError::InvalidBlock(_)
            | LayoutError::InvalidCopyrightRanges => "invalid_document",
            LayoutError::InvalidOptions => "invalid_options",
            LayoutError::InvalidSource => "invalid_source",
            LayoutError::InvalidName => "invalid_name",
            LayoutError::InvalidAnnotation => "invalid_annotation",
            LayoutError::AnnotationConflict => "annotation_conflict",
            LayoutError::InvalidCorrection => "invalid_correction",
            LayoutError::InvalidIllustration => "invalid_illustration",
            LayoutError::InvalidImage => "invalid_image",
            LayoutError::ImageLimit => "image_limit",
            LayoutError::StaleSelection => "stale_selection",
            LayoutError::ProtectedMarker => "protected_marker",
            LayoutError::PartialName => "partial_name",
            LayoutError::InvalidFlow => "invalid_flow",
            LayoutError::PartialFlow => "partial_flow",
            LayoutError::EmptyCanon => "empty_canon",
            LayoutError::HiddenSource => "hidden_source",
            LayoutError::SourceMismatch => "source_mismatch",
            LayoutError::InvalidPage | LayoutError::EmptyFace => "invalid_page",
            LayoutError::InvalidPageRange => "invalid_request",
            LayoutError::InvalidColumn => "invalid_column",
            LayoutError::WouldEmptyDocument | LayoutError::NoVisibleContent => {
                "would_empty_document"
            }
            LayoutError::NothingToUndo => "nothing_to_undo",
            LayoutError::NothingToRestore => "nothing_to_restore",
        };
        Self {
            code,
            message: error.to_string(),
        }
    }
}

impl From<ImportError> for Error {
    fn from(error: ImportError) -> Self {
        Self {
            code: "import_failed",
            message: error.to_string(),
        }
    }
}

impl From<ExportError> for Error {
    fn from(error: ExportError) -> Self {
        Self {
            code: match error {
                ExportError::AlreadyExists => "already_exists",
                ExportError::Cancelled => "cancelled",
                _ => "export_failed",
            },
            message: error.to_string(),
        }
    }
}

fn internal() -> Error {
    Error {
        code: "internal",
        message: "排版引擎内部错误".into(),
    }
}

fn unknown_session() -> Error {
    Error {
        code: "unknown_session",
        message: "排版会话不存在或已关闭".into(),
    }
}

struct Session {
    layout: LayoutSession,
    warnings: Vec<String>,
    book: Option<CachedBook>,
}

struct CachedBook {
    options: BookOptions,
    plan: BookPlan,
    automatic_slip: CoverSlip,
}

// Reject invalid wire values even when the cover is currently switched off.
fn validate_book(book: &BookOptions) -> Result<(), Error> {
    if book.rgb.is_some_and(|rgb| rgb > 0xFFFFFF) {
        return Err(Error {
            code: "invalid_options",
            message: "封面颜色须为 24 位 RGB".into(),
        });
    }
    for text in [book.title.as_deref(), book.author.as_deref()]
        .into_iter()
        .flatten()
    {
        if text.len() > 4096 || text.chars().any(char::is_control) {
            return Err(Error {
                code: "invalid_options",
                message: "题签文字过长或含有控制字符".into(),
            });
        }
    }
    Ok(())
}

impl Session {
    fn reset_book(&mut self) -> Result<(), Error> {
        self.book = None;
        if self.layout.has_leaf_breaks() {
            let options = BookOptions {
                cover: false,
                ..Default::default()
            };
            BookPlan::new(&self.layout, &options)?.align_body(&mut self.layout)?;
        }
        Ok(())
    }

    // Explicit opt-in only: normal opens and previews do not transfer a book.
    fn collation_source(&self) -> Result<ResultData, Error> {
        let source = self.layout.source_document();
        let mut blocks = Vec::new();
        let mut bytes = source.title.len() + source.author.len();
        for block in 0..self.layout.document().blocks.len() {
            let at = self
                .layout
                .source_position(SourcePosition { block, byte: 0 });
            let raw = &source.blocks[at.block];
            bytes += raw.text.len();
            if bytes > 4 * 1024 * 1024 || blocks.len() >= 50_000 {
                return Err(Error {
                    code: "collation_limit",
                    message: "单份对勘稿上限为 4 MiB 原文、5 万段，请分卷对勘。".into(),
                });
            }
            blocks.push((raw.level, raw.text.clone()));
        }
        Ok(ResultData::CollationSource {
            title: source.title.clone(),
            author: source.author.clone(),
            blocks,
            skipped: self.layout.skipped_copyright_units(),
        })
    }

    fn opening_text(&self, anchors: Vec<SourcePosition>) -> Result<ResultData, Error> {
        if anchors.len() > 1024 || !anchors.windows(2).all(|a| a[0].block < a[1].block) {
            return Err(Error {
                code: "invalid_source",
                message: "原文对照每次最多 1024 段，须按当前原稿段号升序且不重复。".into(),
            });
        }
        let mut bytes = 0;
        let mut paragraphs = Vec::with_capacity(anchors.len());
        for anchor in anchors {
            let (at, text) = self.layout.opening_paragraph(anchor)?;
            // A whole novel may be one paragraph. Keep the window near this
            // page's first surviving byte rather than sending it on every turn.
            let mut start = at
                .byte
                .saturating_sub(1024)
                .min(text.len().saturating_sub(8192));
            while !text.is_char_boundary(start) {
                start += 1;
            }
            let mut end = (start + 8192).min(text.len());
            while !text.is_char_boundary(end) {
                end -= 1;
            }
            bytes += end - start;
            if bytes > 512 * 1024 {
                return Err(Error {
                    code: "comparison_limit",
                    message: "本页对应原文超过 512 KiB，请减少栏数后再对照。".into(),
                });
            }
            paragraphs.push(OpeningParagraph {
                block: anchor.block,
                opening_block: at.block,
                changed: matches!(text, std::borrow::Cow::Owned(_))
                    && text != self.layout.source_document().blocks[anchor.block].text,
                text: text[start..end].to_owned(),
                before: start != 0,
                after: end < text.len(),
            });
        }
        Ok(ResultData::OpeningText { paragraphs })
    }

    fn outline(&self) -> Vec<OutlineEntry> {
        let mut entries = self.layout.outline();
        for entry in &mut entries {
            let at = self.layout.source_position(SourcePosition {
                block: entry.block,
                byte: entry.byte,
            });
            entry.block = at.block;
            entry.byte = at.byte;
        }
        entries
    }

    fn body_sources(&self, page: Option<&mut Page>) -> PageNotes {
        let mut notes = PageNotes {
            note_pairs: self.layout.note_pairs(),
            note_links: Vec::new(),
            reserved_source: None,
            stamps: Vec::new(),
            annotations: None,
            annotations_visible: None,
            origins: Vec::new(),
            plate_specs: Vec::new(),
            plate_sources: HashMap::new(),
        };
        let Some(page) = page else { return notes };
        if !self.layout.annotations().is_empty() {
            notes.annotations_visible = Some(self.layout.annotations_visible());
        }
        if page.glyphs.is_empty() {
            notes.reserved_source = self
                .layout
                .page_start(page.index)
                .map(|at| self.layout.source_position(at));
        }
        // Resolve notes and seals on the final imposed page before replacing
        // its printable coordinates with manuscript anchors for the host.
        notes.note_links = self.layout.note_links(page);
        notes.stamps = self.layout.stamps(page);
        if notes.annotations_visible == Some(true) {
            let layer = self.layout.annotation_layer(page);
            if !layer.is_empty() {
                notes.annotations = Some(Box::new(layer));
            }
        }
        if self.layout.options().traditional
            || self.layout.skipped_copyright_units() != 0
            || self.layout.flow_settings().canon_only
        {
            for glyph in page
                .glyphs
                .iter_mut()
                .chain(notes.stamps.iter_mut().flat_map(|s| &mut s.glyphs))
            {
                glyph.source = self.layout.source_range(glyph.source);
            }
            for link in &mut notes.note_links {
                link.source = self.layout.source_range(link.source);
                link.target = self.layout.source_position(link.target);
            }
        }
        if !self.layout.origins().is_empty() || !self.layout.plates().is_empty() {
            let blocks = page
                .glyphs
                .iter()
                .map(|g| g.source.block)
                .chain(page.plates.iter().map(|p| p.plate.anchor.block))
                .collect::<std::collections::BTreeSet<_>>();
            for block in blocks {
                if let Some(origin) = self.layout.origin(block) {
                    notes.origins.push(origin.clone());
                }
                if let Some(plate) = self.layout.plate(block) {
                    notes.plate_specs.push(plate.clone());
                }
            }
            for placed in &page.plates {
                let r = placed.plate.anchor;
                let text = &self.layout.source_document().blocks[r.block].text[r.start..r.end];
                notes.plate_sources.insert(r.block, text.to_owned());
            }
        }
        notes
    }

    fn book_page(
        &mut self,
        part: BookPart,
        index: usize,
        options: BookOptions,
        defer_targets: bool,
        proof: bool,
    ) -> Result<ResultData, Error> {
        let cache = match &mut self.book {
            Some(cache) if cache.options == options => cache,
            _ => {
                validate_book(&options)?;
                self.book.insert(CachedBook {
                    plan: BookPlan::new(&self.layout, &options)?,
                    automatic_slip: automatic_slip(self.layout.document()),
                    options,
                })
            }
        };
        let mut preview = cache
            .plan
            .preview(&mut self.layout, part, index, defer_targets)?;
        let automatic_slip = cache.automatic_slip.clone();
        if let Some(links) = &mut preview.pending_links {
            for link in links {
                link.target = self.layout.source_position(link.target);
            }
        }
        let body = preview.page.as_mut().filter(|_| part == BookPart::Body);
        let proof_stops = body
            .as_deref()
            .filter(|_| proof)
            .map(|page| self.layout.proof_stops(page))
            .unwrap_or_default();
        let notes = self.body_sources(body);
        let glyphs = preview.page.iter().flat_map(|p| &p.glyphs);
        let mut originals = HashMap::new();
        if proof && part == BookPart::Body {
            let source = self.layout.source_document();
            for (index, g) in glyphs.clone().enumerate() {
                let range = g.source;
                let original = &source.blocks[range.block].text[range.start..range.end];
                if original != g.text {
                    originals.insert(index, original.to_owned());
                }
            }
        }
        let forms = glyphs
            .chain(&preview.decorations)
            .chain(notes.stamps.iter().flat_map(|s| &s.glyphs))
            .chain(notes.annotations.iter().flat_map(|layer| &layer.glyphs))
            .filter(|g| g.text.chars().nth(1).is_some())
            .filter_map(|g| Some((g.text.clone(), moye_export::display_form(&g.text)?)))
            .collect();
        Ok(ResultData::BookPage {
            preview: Box::new(preview),
            forms,
            originals,
            proof_stops,
            automatic_slip,
            notes,
        })
    }

    fn file_info(&self) -> FileInfo {
        let document = self.layout.document();
        let mut warnings = self.warnings.clone();
        let skipped = self.layout.skipped_copyright_units();
        if skipped != 0 {
            warnings.push(format!(
                "已跳过 {skipped} 个独立版权页或章节，原文件未修改。"
            ));
            if !document.blocks.iter().any(|b| b.level > 0)
                && self
                    .layout
                    .source_document()
                    .blocks
                    .iter()
                    .any(|b| b.level > 0)
            {
                warnings.push("过滤后没有章节，目录仅列书名。".into());
            }
        }
        if let Some(notice) = self.layout.traditional_notice() {
            warnings.push(notice.into());
        }
        FileInfo {
            title: document.title.clone(),
            author: document.author.clone(),
            warnings,
        }
    }

    fn edited(&self, session: u64) -> ResultData {
        ResultData::Book {
            session,
            manuscript: None,
            has_illustrations: !self.layout.origins().is_empty()
                || !self.layout.plates().is_empty(),
            outline: self.outline(),
            progress: self.layout.progress(),
            file: Some(self.file_info()),
            can_undo: Some(self.layout.can_undo()),
            can_restore: Some(self.layout.can_restore()),
            reading: ReadingStatus::from_layout(&self.layout),
            undo_correction: self.layout.pending_correction().map(|(range, original)| {
                UndoCorrection {
                    range,
                    original: original.map(str::to_owned),
                    flow: self.layout.pending_flow(),
                    annotation: self.layout.pending_annotation(),
                    illustration: self.layout.pending_illustration(),
                }
            }),
        }
    }
}

enum Opened {
    Manuscript(Box<Session>),
    Edition(EditionSession),
}

#[derive(Default)]
struct Sessions {
    last_id: u64,
    last_job: u64,
    active: HashMap<u64, Registered>,
}

struct Registered {
    opened: Arc<Mutex<Opened>>,
    job: Option<export::Job>,
}

static SESSIONS: LazyLock<Mutex<Sessions>> = LazyLock::new(Mutex::default);

fn register(state: Opened) -> Result<u64, Error> {
    let mut sessions = SESSIONS.lock().map_err(|_| internal())?;
    let id = sessions.last_id.checked_add(1).ok_or_else(internal)?;
    sessions.last_id = id;
    sessions.active.insert(
        id,
        Registered {
            opened: Arc::new(Mutex::new(state)),
            job: None,
        },
    );
    Ok(id)
}

fn with_opened(
    id: u64,
    f: impl FnOnce(&mut Opened) -> Result<ResultData, Error>,
) -> Result<ResultData, Error> {
    // Never hold the registry lock while laying out a page of a long book.
    let handle = {
        let sessions = SESSIONS.lock().map_err(|_| internal())?;
        let entry = sessions.active.get(&id).ok_or_else(unknown_session)?;
        if entry.job.is_some() {
            return Err(export::busy());
        }
        entry.opened.clone()
    };
    let mut session = handle.lock().map_err(|_| internal())?;
    f(&mut session)
}

fn with_session(
    id: u64,
    f: impl FnOnce(&mut Session) -> Result<ResultData, Error>,
) -> Result<ResultData, Error> {
    with_opened(id, |state| match state {
        Opened::Manuscript(session) => f(session),
        Opened::Edition(_) => Err(Error {
            code: "read_only_edition",
            message: "核验通过的墨叶成书仅能调整封面，不能重排或删改正文。".into(),
        }),
    })
}

fn edit(
    session: u64,
    change: impl FnOnce(&mut LayoutSession) -> Result<(), LayoutError>,
) -> Result<ResultData, Error> {
    with_session(session, |state| {
        change(&mut state.layout)?;
        state.reset_book()?;
        Ok(state.edited(session))
    })
}

fn open(
    layout: LayoutSession,
    warnings: Option<Vec<String>>,
    manuscript: Option<Box<manuscript::Info>>,
) -> Result<ResultData, Error> {
    let imported = warnings.is_some();
    let options = layout.options();
    let mut state = Session {
        layout,
        warnings: warnings.unwrap_or_default(),
        book: None,
    };
    state.reset_book()?;
    let reading = ReadingStatus::from_layout(&state.layout);
    let outline = state.outline();
    let progress = state.layout.progress();
    let file =
        (imported || options.traditional || options.omit_copyright).then(|| state.file_info());
    let has_illustrations = !state.layout.origins().is_empty() || !state.layout.plates().is_empty();
    let session = register(Opened::Manuscript(Box::new(state)))?;
    Ok(ResultData::Book {
        session,
        manuscript,
        has_illustrations,
        outline,
        progress,
        file,
        can_undo: None,
        can_restore: None,
        undo_correction: None,
        reading,
    })
}

fn dispatch(request: Request) -> Result<ResultData, Error> {
    match request {
        Request::PaperTexture { paper } => Ok(ResultData::PaperTexture {
            jpeg_base64: paper.jpeg_base64(),
        }),
        Request::CoverTexture { scheme } => Ok(ResultData::PaperTexture {
            jpeg_base64: scheme.jpeg().map(|data| STANDARD.encode(data)),
        }),
        Request::Open {
            document,
            origins,
            options,
            chapter_flow,
        } => {
            let mut layout = LayoutSession::new_with_chapter_flow(document, options, chapter_flow)?;
            layout.load_origins(origins)?;
            open(layout, None, None)
        }
        Request::SaveManuscript {
            session,
            path,
            book: Named(book),
            editor,
        } => with_session(session, |state| {
            manuscript::save(&state.layout, path, book, editor.map(|e| e.0))
        }),
        Request::OpenManuscript { path } => manuscript::read(&path),
        Request::OpenPreview { session } => with_session(session, |state| {
            open(state.layout.preview_copy()?, Some(Vec::new()), None)
        }),
        Request::OpenFile {
            path,
            allow_edition,
            options,
            chapter_flow,
        } => match moye_import::open_file(&path, allow_edition)? {
            ImportedFile::Manuscript(imported) => open(
                LayoutSession::new_imported_with_notes(
                    imported.document,
                    options,
                    chapter_flow,
                    imported.copyright_ranges,
                    imported.s2t_applied,
                    imported.note_anchors,
                )?,
                Some(imported.warnings),
                None,
            ),
            ImportedFile::Edition(source) => {
                let edition = Box::new(moye_edition::info(&source));
                let mut warnings = vec![moye_edition::READ_ONLY_NOTICE.into()];
                if !edition.can_render {
                    warnings.push("原页渲染器不可用，不能预览原页或导出图版 EPUB、HTML，仍可预览新题签和另存保版 PDF。".into());
                } else if !edition.can_export_epub {
                    warnings.push("原书页数超出图版 EPUB 容量，仍可导出保版 PDF 或 HTML。".into());
                }
                Ok(ResultData::Edition {
                    file: FileInfo {
                        title: source.title().into(),
                        author: source.author().into(),
                        warnings,
                    },
                    progress: moye_edition::progress(&source),
                    outline: Vec::new(),
                    edition,
                    session: register(Opened::Edition(EditionSession::new(source)))?,
                })
            }
        },
        Request::Export(request) => request.run(),
        Request::ExportStart(request) => request.start(),
        Request::ExportPoll { session, job } => export::poll(session, job, false),
        Request::ExportCancel { session, job } => export::poll(session, job, true),
        Request::BookPage {
            session,
            part,
            index,
            book: Named(book),
            defer_targets,
            proof,
        } => with_session(session, |state| {
            state.book_page(part, index, book, defer_targets, proof)
        }),
        Request::EditionPage {
            session,
            part,
            index,
            render_scale,
            book,
        } => with_opened(session, |state| {
            let Opened::Edition(edition) = state else {
                return Err(Error {
                    code: "invalid_request",
                    message: "原页查询只适用于核验通过的墨叶成书。".into(),
                });
            };
            let book = book.as_ref().map(|named| &named.0);
            if let Some(book) = book {
                validate_book(book)?;
            }
            let mut page = moye_edition::preview(edition.source(), part, index, book)?;
            if let (Some(original), Some(scale)) = (page.original_index, render_scale) {
                page.bitmap = Some(edition.render(original, scale).map_err(|e| Error {
                    code: "render_failed",
                    message: e.to_string(),
                })?);
            }
            Ok(ResultData::EditionPage(Box::new(page)))
        }),
        Request::Page { session, index } => with_session(session, |state| {
            let mut page = state.layout.page(index);
            Ok(ResultData::Page {
                notes: state.body_sources(page.as_mut()),
                page,
                progress: state.layout.progress(),
            })
        }),
        Request::CollationSource { session } => {
            with_session(session, |state| state.collation_source())
        }
        Request::OpeningText { session, anchors } => {
            with_session(session, |state| state.opening_text(anchors))
        }
        Request::Locate { session, source } => with_session(session, |state| {
            Ok(ResultData::Locate {
                index: state.layout.locate_source(source)?,
                source: None,
                progress: state.layout.progress(),
            })
        }),
        Request::LocateRetained {
            session,
            source: requested,
            plate,
        } => with_session(session, |state| {
            let (mut index, source) = state.layout.locate_retained(requested)?;
            if plate
                && source == requested
                && source.byte == 0
                && state
                    .layout
                    .plate(source.block)
                    .is_some_and(|p| p.columns == 0 || p.columns >= state.layout.options().columns)
            {
                index = index.checked_sub(1).ok_or(LayoutError::InvalidPage)?;
            }
            Ok(ResultData::Locate {
                index,
                source: Some(source),
                progress: state.layout.progress(),
            })
        }),
        Request::SamplePages { session, current } => with_session(session, |state| {
            let found = state.layout.sample_pages();
            let samples = [
                ("notes", found.notes),
                ("gloss", found.gloss),
                ("poetry", found.poetry),
            ]
            .into_iter()
            .filter_map(|(kind, hit)| {
                let hit = hit.filter(|hit| Some(hit.index) != current)?;
                Some(Sample {
                    kind,
                    index: hit.index,
                    source: state.layout.source_position(hit.source),
                })
            })
            .collect();
            Ok(ResultData::SamplePages {
                samples,
                checked_pages: found.checked_pages,
                progress: state.layout.progress(),
            })
        }),
        Request::Configure { session, options } => with_session(session, |state| {
            let old = state.layout.options();
            if old != options {
                state.layout.reconfigure(options)?;
                state.reset_book()?;
            }
            let processed = old.traditional != options.traditional
                || old.omit_copyright != options.omit_copyright;
            let relabel = state.layout.chapter_flow()
                && (old.smart != options.smart || old.punctuation != options.punctuation);
            Ok(ResultData::Progress {
                progress: state.layout.progress(),
                outline: (processed || relabel).then(|| state.outline()),
                file: processed.then(|| state.file_info()),
            })
        }),
        Request::FlowChoice {
            session,
            range: Named(range),
            expected,
        } => with_session(session, |state| {
            Ok(ResultData::FlowChoice {
                choice: state.layout.flow_choice(range, &expected)?,
                heading: state.layout.source_document().blocks[range.block].level > 0,
            })
        }),
        Request::SetFlow {
            session,
            range: Named(range),
            expected,
            choice: Named(choice),
        } => edit(session, |layout| layout.set_flow(range, &expected, choice)),
        Request::SetCanonOnly { session, enabled } => {
            edit(session, |layout| layout.set_canon_only(enabled))
        }
        Request::Replace {
            session,
            range: Named(range),
            expected,
            text,
        } => edit(session, |layout| layout.replace(range, &expected, &text)),
        Request::SetFolio {
            session,
            range: Named(range),
            expected,
            folio,
        } => edit(session, |layout| {
            layout.set_folio(range, &expected, folio.map(|v| v.0))
        }),
        Request::SetPlate {
            session,
            range: Named(range),
            expected,
            plate,
        } => edit(session, |layout| {
            let Some(Named(spec)) = plate else {
                return layout.set_plate(range, &expected, None);
            };
            let data = spec
                .image
                .map(|encoded| {
                    if encoded.len() > 16 << 20 {
                        return Err(LayoutError::ImageLimit);
                    }
                    STANDARD
                        .decode(encoded)
                        .map_err(|_| LayoutError::InvalidImage)
                })
                .transpose()?;
            layout.set_plate(
                range,
                &expected,
                Some((spec.columns, spec.caption, data.as_deref())),
            )
        }),
        Request::PlateImage { session, asset } => with_session(session, |state| {
            if !state.layout.printed_assets().contains(asset.as_str()) {
                return Err(LayoutError::InvalidIllustration.into());
            }
            let data = state
                .layout
                .plate_asset(&asset)
                .ok_or(LayoutError::InvalidImage)?;
            Ok(ResultData::PaperTexture {
                jpeg_base64: Some(STANDARD.encode(data)),
            })
        }),
        Request::MarkName {
            session,
            range: Named(range),
            expected,
            enabled,
        } => edit(session, |layout| {
            layout.mark_name(range, &expected, enabled)
        }),
        Request::AnnotationsAt {
            session,
            range: Named(range),
            expected,
        } => with_session(session, |state| {
            Ok(ResultData::Annotations {
                items: state.layout.annotations_at(range, &expected)?,
            })
        }),
        Request::Annotate {
            session,
            annotation: Named(annotation),
            expected,
            remove,
        } => edit(session, |layout| {
            layout.annotate(annotation, &expected, remove)
        }),
        Request::ShowAnnotations { session, visible } => with_session(session, |state| {
            state.layout.show_annotations(visible);
            Ok(ResultData::Progress {
                progress: state.layout.progress(),
                outline: None,
                file: None,
            })
        }),
        Request::SetName {
            session,
            range: Named(range),
            enabled,
        } => with_session(session, |state| {
            state.layout.set_name(range, enabled)?;
            Ok(ResultData::Progress {
                progress: state.layout.progress(),
                outline: None,
                file: None,
            })
        }),
        Request::Remove {
            session,
            index,
            column,
        } => edit(session, |layout| layout.remove(index, column)),
        Request::RemoveColumns {
            session,
            start: Named(start),
            end: Named(end),
        } => edit(session, |layout| {
            layout.remove_columns((start.index, start.column), (end.index, end.column))
        }),
        Request::RemovePages { session, ranges } => edit(session, |layout| {
            layout.remove_pages(ranges.into_iter().map(|Named(range)| range))
        }),
        Request::Undo { session } => edit(session, LayoutSession::undo),
        Request::Restore { session } => edit(session, LayoutSession::restore),
        Request::Progress { session } => with_opened(session, |state| {
            Ok(ResultData::Progress {
                progress: match state {
                    Opened::Manuscript(state) => state.layout.progress(),
                    Opened::Edition(edition) => moye_edition::progress(edition.source()),
                },
                outline: None,
                file: None,
            })
        }),
        Request::Close { session } => {
            let removed = SESSIONS
                .lock()
                .map_err(|_| internal())?
                .active
                .remove(&session)
                .ok_or_else(unknown_session)?;
            if let Some(job) = removed.job {
                job.close()?;
            }
            Ok(ResultData::Close {})
        }
    }
}

#[derive(Serialize)]
#[serde(untagged)]
enum Reply<'a> {
    Success { ok: bool, result: &'a ResultData },
    Failure { ok: bool, error: &'a Error },
}

#[no_mangle]
pub extern "C" fn moye_abi_version() -> u32 {
    1
}

/// Check the borrowed PDF snapshot before macOS renders any pages for OCR.
/// Returns a positive page count, -1 for an edition, -2 for an oversized
/// document, or 0 for invalid or restricted input.
///
/// # Safety
/// A non-null pointer must be readable for `length` bytes during the call.
#[cfg(target_os = "macos")]
#[no_mangle]
pub unsafe extern "C" fn moye_scan_pdf_pages(data: *const u8, length: usize) -> i32 {
    if data.is_null() || length > isize::MAX as usize {
        return 0;
    }
    catch_unwind(|| {
        // SAFETY: the host retains the immutable snapshot for the entire call.
        let bytes = unsafe { slice::from_raw_parts(data, length) };
        match moye_import::scan_pdf_pages(bytes) {
            Ok(count) => count as i32,
            Err(ImportError::PdfEdition) => -1,
            Err(ImportError::TooLarge) => -2,
            Err(_) => 0,
        }
    })
    .unwrap_or(0)
}

fn handle(input: Option<&[u8]>) -> Result<ResultData, Error> {
    let input = input.ok_or_else(|| Error {
        code: "invalid_request",
        message: "请求缓冲区无效".into(),
    })?;
    let request = serde_json::from_slice(input).map_err(|e| Error {
        code: "invalid_request",
        message: e.to_string(),
    })?;
    dispatch(request)
}

/// # Safety
/// A non-null `data` must be readable for `length` bytes for the entire call.
/// Release the result with `moye_free`, not the platform allocator.
#[no_mangle]
pub unsafe extern "C" fn moye_request(data: *const u8, length: usize) -> *mut c_char {
    let response = catch_unwind(|| {
        let input = (!data.is_null() && length <= isize::MAX as usize).then(|| {
            // SAFETY: caller provides the borrowed bytes, checked for null above.
            unsafe { slice::from_raw_parts(data, length) }
        });
        let response = handle(input);
        let reply = match &response {
            Ok(result) => Reply::Success { ok: true, result },
            Err(error) => Reply::Failure { ok: false, error },
        };
        let json = serde_json::to_vec(&reply).map_err(|_| ())?;
        CString::new(json).map_err(|_| ())
    });
    match response {
        Ok(Ok(json)) => json,
        _ => cr#"{"ok":false,"error":{"code":"internal","message":"排版引擎内部错误"}}"#.to_owned(),
    }
    .into_raw()
}

/// # Safety
/// `response` must be null or an unmodified result of `moye_request` that has
/// not previously been freed. No caller may access it after this call.
#[no_mangle]
pub unsafe extern "C" fn moye_free(response: *mut c_char) {
    if !response.is_null() {
        // SAFETY: ownership transfers back exactly once by the ABI contract.
        drop(unsafe { CString::from_raw(response) });
    }
}

#[cfg(test)]
mod tests {
    use super::*;
    use serde_json::{json, Value};
    use std::ffi::CStr;

    #[test]
    fn proof_distinguishes_stops_from_markers_and_lyric_breaks() {
        let opened = call(json!({"op":"open","document":{"blocks":[
            {"text":"㓆桥，水3.14[1]。"},{"text":"[1]注。"},{"kind":"lyric","text":"月 落，烏啼「詞」"}
        ]},"options":{"traditional":true,"punctuation":"plain"}}));
        let session = &opened["result"]["session"];
        let leaf = |proof| {
            call(json!({"op":"book_page","part":"body","index":0,"session":session,"proof":proof}))
                ["result"]
                .clone()
        };
        let result = leaf(true);
        assert_eq!(result["note_links"].as_array().unwrap().len(), 2);
        let glyphs = result["page"]["glyphs"].as_array().unwrap();
        let stops: Vec<_> = result["proof_stops"]
            .as_array()
            .unwrap()
            .iter()
            .map(|i| &glyphs[i.as_u64().unwrap() as usize])
            .collect();
        assert_eq!(
            stops
                .iter()
                .map(|g| g["text"].as_str().unwrap())
                .collect::<String>(),
            "，。。，"
        );
        assert!(glyphs
            .iter()
            .any(|g| g["hidden"] == true && g["text"] == " "));
        assert_eq!(stops[0]["source"]["start"], "㓆桥".len());
        assert!(leaf(false).get("proof_stops").is_none());
        call(json!({"op":"configure","session":session,"options":{"punctuation":"vermilion"}}));
        assert!(leaf(true).get("proof_stops").is_none());
        call(json!({"op":"close","session":session}));
    }

    #[test]
    fn manual_flow_shares_rectos_and_source_positions_with_books() {
        let dir = tempfile::tempdir().unwrap();
        let fonts =
            std::path::Path::new(env!("CARGO_MANIFEST_DIR")).join("../../../resources/fonts");
        let opened = call(json!({"op":"open","document":{"title":"經解","blocks":[
            {"kind":"heading","level":1,"text":"卷上"},{"text":"甲"},
            {"text":"注文小字"},{"text":"疏文"},
            {"kind":"heading","level":1,"text":"卷下"},{"text":"乙"}
        ]},"options":{"half_rail":true}}));
        let id = &opened["result"]["session"];
        let flow = |block: usize, word: &str, start: &str, layer: &str| {
            json!({
                "op":"set_flow","session":id,"expected":word,
                "range":{"block":block,"start":0,"end":word.len()},
                "choice":{"start":start,"paragraph":{"layer":layer,"keep_next":false}}
            })
        };
        for change in [
            flow(1, "甲", "page", "canon"),
            flow(2, "注", "auto", "gloss"),
            flow(3, "疏", "auto", "commentary"),
            flow(4, "卷", "leaf", "auto"),
        ] {
            assert_eq!(call(change)["result"]["undo_correction"]["flow"], true);
        }
        let target = json!({"block":4,"byte":0});
        let locate = || call(json!({"op":"locate","session":id,"source":target}));
        assert_eq!(locate()["result"]["index"], 3);
        let page = |index| {
            call(json!({"op":"book_page","session":id,"part":"body","index":index,"proof":true}))
        };
        assert_eq!(
            page(1)["result"]["page"]["glyphs"][1]["lane"],
            "gloss_right"
        );
        assert_eq!(page(2)["result"]["page"]["glyphs"], json!([]));
        assert_eq!(page(2)["result"]["reserved_source"], target);
        assert_eq!(page(3)["result"]["verso"], false);
        let toc = call(json!({"op":"book_page","session":id,"part":"contents","index":0}));
        assert!(toc["result"]["links"]
            .as_array()
            .unwrap()
            .iter()
            .any(|l| l["part"] == "body" && l["index"] == 3));
        let view = |enabled| call(json!({"op":"set_canon_only","session":id,"enabled":enabled}));
        let hidden = view(true);
        assert_eq!(hidden["result"]["reading"]["hidden_blocks"], json!([2, 3]));
        assert_eq!(hidden["result"]["outline"][1]["block"], 4);
        assert_eq!(
            page(1)["result"]["page"]["glyphs"]
                .as_array()
                .unwrap()
                .len(),
            1
        );
        assert_eq!(page(3)["result"]["page"]["glyphs"][0]["source"]["block"], 4);
        assert_eq!(
            call(flow(2, "注", "auto", "auto"))["error"]["code"],
            "hidden_source"
        );
        let canon = dir.path().join("canon.epub");
        let output = call(json!({"op":"export","session":id,"format":"epub","book":{},
            "path":canon,"fonts_dir":fonts}));
        assert_eq!(output["result"]["body_pages"], 4, "{output}");
        let reread = |path: &std::path::Path| {
            moye_import::import_file(path)
                .unwrap()
                .document
                .blocks
                .into_iter()
                .map(|b| b.text)
                .collect::<String>()
        };
        assert_eq!(reread(&canon), "卷上甲卷下乙");
        assert_eq!(view(false)["ok"], true);
        for format in ["pdf", "epub", "html"] {
            let path = dir.path().join(format!("book.{format}"));
            let output = call(json!({"op":"export","session":id,"format":format,"book":{},
                "path":path,"fonts_dir":fonts}));
            assert_eq!(output["result"]["body_pages"], 4, "{output}");
            assert_eq!(output["result"]["pages"], 6);
            if format == "pdf" {
                let fixed = call(json!({"op":"open_file","allow_edition":true,"path":path}));
                assert_eq!(fixed["result"]["edition"]["body_pages"], 4, "{fixed}");
                let mut edit = flow(1, "甲", "auto", "auto");
                edit["session"] = fixed["result"]["session"].clone();
                assert_eq!(call(edit)["error"]["code"], "read_only_edition");
                call(json!({"op":"close","session":fixed["result"]["session"]}));
            } else if format == "epub" {
                assert_eq!(reread(&path), "卷上甲注文小字疏文卷下乙");
            }
        }
        assert_eq!(call(json!({"op":"undo","session":id}))["ok"], true);
        assert_eq!(locate()["result"]["index"], 2);
        call(json!({"op":"close","session":id}));
    }

    fn call(request: Value) -> Value {
        raw(Some(&serde_json::to_vec(&request).unwrap()))
    }

    fn raw(bytes: Option<&[u8]>) -> Value {
        let (ptr, len) = bytes.map_or((std::ptr::null(), 0), |b| (b.as_ptr(), b.len()));
        unsafe {
            let response = moye_request(ptr, len);
            assert!(!response.is_null());
            let value = serde_json::from_slice(CStr::from_ptr(response).to_bytes()).unwrap();
            moye_free(response);
            value
        }
    }

    #[test]
    fn plate_assets_are_scoped_to_the_session_and_visible_text() {
        let open = call(json!({"op":"open", "document":{"blocks":[{"text":"甲𠀀乙"}]}}));
        let id = &open["result"]["session"];
        let mut spec = json!({"op":"set_plate","session":id,
            "range":{"block":0,"start":3,"end":7},"expected":"𠀀"});
        assert_eq!(call(spec.clone())["error"]["code"], "invalid_request");
        spec["plate"] = json!({"columns":0,"caption":"圖","image":STANDARD.encode(include_bytes!("../../../../app/assets/papers/xuan.png"))});
        let result = call(spec.clone());
        assert_eq!(result["result"]["has_illustrations"], true);
        assert_eq!(result["result"]["undo_correction"]["illustration"], "plate");
        let a = call(json!({"op":"book_page","session":id,"part":"body","index":0}));
        let asset = &a["result"]["page"]["plates"][0]["plate"]["asset"];
        let read = || call(json!({"op":"plate_image","session":id,"asset":asset}));
        assert!(read()["result"]["jpeg_base64"].is_string());
        let locate = |plate| {
            call(
                json!({"op":"locate_retained","session":id,"source":{"block":0,"byte":0},"plate":plate}),
            )
        };
        assert_eq!(locate(false)["result"]["index"], 1);
        assert_eq!(locate(true)["result"]["index"], 0);
        spec["plate"] = Value::Null;
        assert_eq!(call(spec)["ok"], true);
        assert_eq!(read()["error"]["code"], "invalid_illustration");
        assert_eq!(call(json!({"op":"undo","session":id}))["ok"], true);
        assert!(read()["result"]["jpeg_base64"].is_string());
        call(json!({"op":"close","session":id}));
    }

    #[test]
    fn abi_opens_pages_and_invalidates_a_handle() {
        let open = call(json!({"op":"open","document":{"blocks":[{"text":"甲𠀀乙"}]}}));
        let id = &open["result"]["session"];
        assert!(id.is_u64());
        assert_eq!(open["result"].as_object().unwrap().len(), 3);
        assert!(open["result"]["progress"]["total_pages"].is_null());
        let response = call(json!({"op":"page","session":id,"index":0}));
        assert_eq!(response["result"]["page"]["glyphs"][1]["text"], "𠀀");
        assert_eq!(response["result"]["progress"]["total_pages"], 1);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
        let closed = call(json!({"op":"page","session":id,"index":0}));
        assert_eq!(closed["error"]["code"], "unknown_session");
    }

    #[test]
    fn edition_bitmap_scale_is_bounded_before_looking_up_the_session() {
        for scale in [json!(0), json!(3), json!(2.0), json!("1"), Value::Null] {
            let result = call(json!({
                "op":"edition_page","session":0,"part":"body","index":0,"render_scale":scale
            }));
            assert_eq!(result["error"]["code"], "invalid_request");
        }
    }

    #[test]
    fn chapter_flow_is_opt_in_for_both_open_requests_and_survives_reconfiguration() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("短篇.txt");
        std::fs::write(&source, "# 甲篇\n甲\n# 乙篇\n乙\n").unwrap();
        let document = json!({"blocks":[
            {"kind":"heading","level":1,"text":"甲篇"},{"text":"甲"},
            {"kind":"heading","level":1,"text":"乙篇"},{"text":"乙"}
        ]});
        for request in [
            json!({"op":"open","document":document}),
            json!({"op":"open_file","path":source}),
        ] {
            let default = call(request.clone());
            let id = &default["result"]["session"];
            let target = json!({"block":2,"byte":0});
            let locate = |id: &Value| call(json!({"op":"locate","session":id,"source":target}));
            assert_eq!(locate(id)["result"]["index"], 1);
            assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);

            let mut flow = request;
            flow["chapter_flow"] = json!(true);
            let opened = call(flow);
            assert_eq!(opened["result"]["outline"], default["result"]["outline"]);
            let id = &opened["result"]["session"];
            assert_eq!(locate(id)["result"]["index"], 0);
            for (columns, index) in [(3, 1), (4, 0)] {
                let configured = call(json!({"op":"configure","session":id,
                    "options":{"columns":columns,"smart":false}}));
                assert_eq!(configured["result"]["progress"]["ready_pages"], 0);
                assert_eq!(locate(id)["result"]["index"], index);
            }
            assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
        }
    }

    #[test]
    fn page_exposes_reciprocal_note_targets_without_paginating_to_the_endnote() {
        let reply = call(json!({"op":"open","document":{"blocks":[
            {"text":"序","level":1,"kind":"heading"},{"text":"𠀀[7]。"},
            {"text":"甲"},{"text":"乙"},{"text":"丙"},{"text":"丁"},
            {"text":"註釋","level":1,"kind":"heading"},{"text":"[7]異文。"}
        ]},"options":{"columns":2}}));
        let id = &reply["result"]["session"];
        let page = |index| call(json!({"op":"page","session":id,"index":index}))["result"].clone();
        let first = page(0);
        assert_eq!(first["note_pairs"], 1);
        assert_eq!(
            first["progress"],
            json!({"ready_pages":1,"total_pages":null})
        );
        let link = &first["note_links"][0];
        assert_eq!(link["source"], json!({"block":1,"start":4,"end":7}));
        assert_eq!(link["target"], json!({"block":7,"byte":0}));
        assert_eq!(link["definition"], false);
        for key in ["x", "y", "width", "height"] {
            assert!(link[key].as_f64().unwrap() > 0.0);
        }
        let dest = call(json!({"op":"locate","session":id,"source":link["target"]}));
        assert_eq!(dest["result"]["index"], 3);
        let last = page(3);
        assert_eq!(last["note_links"][0]["definition"], true);
        assert_eq!(last["note_links"][0]["target"], json!({"block":1,"byte":4}));
        assert_eq!(page(4)["note_links"], json!([]));
        assert_eq!(
            call(json!({"op":"remove","session":id,"index":3}))["ok"],
            true
        );
        assert_eq!(page(0)["note_pairs"], 0);
        assert_eq!(call(json!({"op":"undo","session":id}))["ok"], true);
        assert_eq!(page(0), first);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn study_navigation_and_seals_follow_configuration_edits_and_folded_coordinates() {
        let reply = call(
            json!({"op":"open","chapter_flow":true,"options":{"half_rail":true},
            "document":{"blocks":[
                {"text":"詩","kind":"heading","level":1},
                {"text":"山行[1]","kind":"heading","level":2},
                {"text":"題序：故園舊作。"},
                {"text":"明月照山川，清風過客船。"},
                {"text":"[1]山中小徑。"}
            ]}}),
        );
        let opened = &reply["result"];
        let id = &opened["session"];
        assert_eq!(
            opened["outline"],
            json!([
                {"block":0,"level":1,"title":"詩"},
                {"block":1,"level":2,"title":"山行"},
                {"block":2,"level":3,"title":"題序","bookmark_only":true},
                {"block":4,"level":3,"title":"注釋","bookmark_only":true}
            ])
        );
        let page = || call(json!({"op":"page","session":id,"index":0}))["result"].clone();
        let plain = page();
        let body = call(json!({"op":"book_page","session":id,"part":"body","index":0}));
        for (i, label) in ["題", "注"].iter().enumerate() {
            let stamp = &body["result"]["stamps"][i];
            assert_eq!(stamp["glyphs"][0]["text"], *label);
            assert_eq!(
                stamp["x"].as_f64().unwrap() - plain["stamps"][i]["x"].as_f64().unwrap(),
                53.5
            );
        }
        let contents = call(json!({"op":"book_page","session":id,"part":"contents","index":0}));
        assert!(contents["result"].get("stamps").is_none());
        let edited = call(json!({"op":"remove","session":id,"index":0,"column":3}));
        assert_eq!(edited["result"]["outline"][1]["title"], "山行[1]");
        assert_eq!(edited["result"]["outline"].as_array().unwrap().len(), 3);
        assert_eq!(
            call(json!({"op":"undo","session":id}))["result"]["outline"],
            opened["outline"]
        );
        let off = call(json!({"op":"configure","session":id,"options":{"smart":false}}));
        assert_eq!(off["result"]["outline"].as_array().unwrap().len(), 2);
        assert_eq!(off["result"]["outline"][1]["title"], "山行[1]");
        assert!(page().get("stamps").is_none());
        let on = call(json!({"op":"configure","session":id,"options":{"half_rail":true}}));
        assert_eq!(on["result"]["outline"], opened["outline"]);
        assert_eq!(page(), plain);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn traditional_book_uses_source_anchors_without_converting_slip_overrides() {
        let open = call(json!({"op":"open","chapter_flow":true,
            "document":{"title":"《云桥小记》","author":"孙云","blocks":[
                {"kind":"heading","level":1,"text":"诗稿"},
                {"text":"㓆山[1]。㓆。[1]原书。"},
                {"kind":"heading","level":1,"text":"一出剧院"}
            ]},"options":{"half_rail":true,"traditional":true}}));
        let opened = &open["result"];
        let id = &opened["session"];
        let cover = || {
            call(
                json!({"op":"book_page","session":id,"part":"cover","index":0,
            "book":{"title":"手填书名","author":"杨云"}}),
            )["result"]
                .clone()
        };
        assert_eq!(opened["title"], "《雲橋小記》");
        assert_eq!(opened["author"], "孫雲");
        assert_eq!(opened["outline"][0]["title"], "詩稿");
        assert_eq!(opened["outline"][1]["byte"], "㓆山[1]。㓆。".len());
        let slip = cover();
        assert_eq!(
            slip["automatic_slip"],
            json!({"title":"雲橋小記","author":"孫雲"})
        );
        assert_eq!(slip["cover"]["title"], "手填书名");
        assert_eq!(slip["cover"]["author"], "杨云");
        let menu = call(json!({"op":"book_page","session":id,"part":"contents",
            "index":0,"defer_targets":true}));
        // A second pass over 一出劇院 would turn 出 into 齣.
        assert_eq!(opened["outline"][2]["title"], "一出劇院");
        let contents: String = menu["result"]["page"]["glyphs"]
            .as_array()
            .unwrap()
            .iter()
            .map(|g| g["text"].as_str().unwrap())
            .collect();
        assert_eq!(contents, "　目錄詩稿一出劇院");
        let progress = || call(json!({"op":"progress","session":id}))["result"]["progress"].clone();
        assert_eq!(progress(), opened["progress"]);
        let jump =
            |byte| call(json!({"op":"locate","session":id,"source":{"block":1,"byte":byte}}));
        assert_eq!(jump(4)["error"]["code"], "invalid_source");
        assert_eq!(progress(), opened["progress"]);
        assert_eq!(jump(3)["result"]["index"], 0);
        for op in [
            json!({"op":"page","session":id,"index":0}),
            json!({"op":"book_page","session":id,"part":"body","index":0}),
        ] {
            let data = call(op);
            let body = &data["result"];
            let first = &body["page"]["glyphs"][2];
            assert_eq!(first["text"], "𠗣");
            assert_eq!(first["source"], json!({"block":1,"start":0,"end":3}));
            assert_eq!(
                body["note_links"][0]["target"],
                json!({"block":1,"byte":18})
            );
            assert_eq!(body["note_links"][1]["target"], json!({"block":1,"byte":6}));
            assert_eq!(body["note_links"][1]["source"]["start"], 18);
            assert_eq!(body["stamps"][0]["glyphs"][0]["source"]["start"], 18);
        }
        let configure = |options| call(json!({"op":"configure","session":id,"options":options}));
        let before = progress();
        assert_eq!(
            configure(json!({"traditional":1}))["error"]["code"],
            "invalid_request"
        );
        assert_eq!(
            configure(json!({"columns":0}))["error"]["code"],
            "invalid_options"
        );
        assert_eq!(progress(), before);
        assert_eq!(cover(), slip);
        let off = configure(json!({}));
        assert_eq!(off["result"]["title"], "《云桥小记》");
        assert_eq!(off["result"]["author"], "孙云");
        assert_eq!(off["result"]["warnings"], json!([]));
        assert_eq!(off["result"]["outline"][0]["title"], "诗稿");
        assert_eq!(cover()["automatic_slip"]["title"], "云桥小记");
        assert_eq!(jump(3)["result"]["index"], 0);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn manuscript_reopens_edited_source_with_imported_links_and_hidden_units() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("選本.moye");
        let doc = serde_json::from_value(json!({"title":"云集","blocks":[
            {"text":"版权甲"},{"text":"版权乙"},{"text":"㓆山[1]。甲[1]。"},
            {"text":"[1]正注。"},{"text":"[1]另注。"}
        ]}))
        .unwrap();
        let anchors = [
            (2, 6, Some(7), false),
            (2, 15, None, false),
            (3, 0, None, false),
            (4, 0, Some(7), true),
        ]
        .into_iter()
        .map(|(block, start, pair, definition)| moye_model::NoteAnchor {
            source: SourceRange {
                block,
                start,
                end: start + 3,
            },
            pair,
            definition,
        })
        .collect();
        let options = LayoutOptions {
            traditional: true,
            omit_copyright: true,
            ..Default::default()
        };
        let layout = LayoutSession::new_imported_with_notes(
            doc,
            options,
            true,
            vec![0..1, 1..2],
            false,
            anchors,
        )
        .unwrap();
        let ResultData::Book { session: id, .. } = open(layout, Some(vec![]), None).unwrap() else {
            unreachable!()
        };
        let name = call(json!({"op":"mark_name","session":id,
            "range":{"block":2,"start":3,"end":6},"expected":"山","enabled":true}));
        assert_eq!(name["ok"], true);
        let edit = call(json!({"op":"replace","session":id,
            "range":{"block":2,"start":0,"end":3},"expected":"㓆","text":"㓆𠀀"}));
        assert_eq!(edit["ok"], true);
        let page = |id| call(json!({"op":"page","session":id,"index":0}))["result"].clone();
        let before = page(id);
        assert_eq!(before["note_links"][0]["target"]["block"], 4);
        assert_eq!(before["note_links"][0]["source"]["start"], 10);
        assert_eq!(before["page"]["glyphs"][2]["name_line"], true);
        let save = json!({"op":"save_manuscript","session":id,"path":path,
            "book":{"scheme":"pine","author":"","title":"手填题签","paper":"xuan","supplement":true}});
        assert_eq!(call(save.clone())["ok"], true);
        assert_eq!(call(save)["error"]["code"], "already_exists");
        assert_eq!(call(json!({"op":"undo","session":id}))["ok"], true);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
        let reopened = call(json!({"op":"open_manuscript","path":path}));
        let result = &reopened["result"];
        let id = result["session"].as_u64().unwrap();
        assert_eq!(result["manuscript"]["options"], json!(options));
        assert_eq!(result["manuscript"]["book"]["author"], "");
        assert_eq!(result["manuscript"]["book"]["title"], "手填题签");
        assert_eq!(result["manuscript"]["book"]["supplement"], true);
        assert!(result["warnings"][0]
            .as_str()
            .unwrap()
            .contains("跳过 2 个"));
        assert_eq!(page(id), before);
        assert_eq!(
            call(json!({"op":"undo","session":id}))["error"]["code"],
            "nothing_to_undo"
        );
        let config = call(json!({"op":"configure","session":id,"options":{}}));
        assert_eq!(config["result"]["title"], "云集");
        assert_eq!(page(id)["page"]["glyphs"][0]["text"], "版");
        let protected = call(json!({"op":"replace","session":id,
            "range":{"block":2,"start":10,"end":13},"expected":"[1]","text":"甲"}));
        assert_eq!(protected["error"]["code"], "protected_marker");
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn manuscript_before_grid_keeps_proportional_layout_and_single_frame() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("舊稿.moye");
        let legacy = json!({
            "document":{"blocks":[{"text":"甲乙丙丁".repeat(80)}]},
            "source_s2t":false, "chapter_flow":true,
            "copyright_ranges":[], "note_anchors":[], "names":[],
            "options":{"columns":9,"top_margin":72,"single_frame":true},
            "book":{"title":"舊稿題簽"}, "editor":null
        });
        let body = legacy.to_string();
        std::fs::write(
            &path,
            format!(
                "MOYE-MANUSCRIPT 1 {:08x}\n{body}",
                crc32fast::hash(body.as_bytes())
            ),
        )
        .unwrap();
        let reply = call(json!({"op":"open_manuscript","path":path}));
        let options = &reply["result"]["manuscript"]["options"];
        assert_eq!(options["grid_rows"], 0);
        assert_eq!(options["black_mouth"], false);
        assert_eq!(options["side_double"], false);
        assert_eq!(options["single_frame"], true);
        let raw = call(json!({"op":"open","chapter_flow":true,
            "document":legacy["document"],"options":legacy["options"]}));
        let first = |result: &Value| {
            let id = &result["result"]["session"];
            let page = call(json!({"op":"page","session":id,"index":0}));
            assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
            page
        };
        assert_eq!(first(&reply), first(&raw));
    }

    #[test]
    fn damaged_manuscript_does_not_replace_or_invalidate_a_live_session() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("手編.moye");
        let opened = call(json!({"op":"open","document":{"blocks":[{"text":"甲乙"}]}}));
        let id = &opened["result"]["session"];
        let mut save = json!({"op":"save_manuscript","session":id,"path":path,"book":{},"editor":{"text":"错稿"}});
        assert_eq!(call(save.clone())["error"]["code"], "invalid_manuscript");
        assert!(!path.exists());
        save["editor"]["text"] = json!("甲乙");
        assert_eq!(call(save.clone())["ok"], true);
        save["path"] = json!(dir.path().join("missing/手編.moye"));
        assert_eq!(call(save)["error"]["code"], "manuscript_io");
        let bytes = std::fs::read(&path).unwrap();
        let read = |data: &[u8]| {
            std::fs::write(&path, data).unwrap();
            call(json!({"op":"open_manuscript","path":path}))["error"]["code"].clone()
        };
        assert_eq!(
            read(b"MOYE-MANUSCRIPT 2 00000000\n{}"),
            "unsupported_manuscript"
        );
        assert_eq!(read(&bytes[..bytes.len() - 1]), "invalid_manuscript");
        let offset = bytes.iter().position(|&c| c == b'\n').unwrap() + 1;
        let mut data: Value = serde_json::from_slice(&bytes[offset..]).unwrap();
        data["names"] = json!([{"block":0,"byte":1}]);
        let body = data.to_string();
        let forged = format!(
            "MOYE-MANUSCRIPT 1 {:08x}\n{body}",
            crc32fast::hash(body.as_bytes())
        );
        assert_eq!(read(forged.as_bytes()), "invalid_manuscript");
        assert_eq!(
            call(json!({"op":"page","session":id,"index":0}))["ok"],
            true
        );
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn reopened_epub_preserves_printed_words_and_uses_printed_source_bytes() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("InkLeaf.ttf"),
            include_bytes!("../../../../resources/fonts/InkWood.ttf"),
        )
        .unwrap();
        let path = dir.path().join("校本.epub");
        let options = json!({"traditional":true});
        let original = call(json!({"op":"open","options":options,"chapter_flow":true,
        "document":{"title":"万里长风","author":"杨万里","blocks":[
            {"kind":"heading","level":1,"text":"一出剧院"},
            {"text":"㓆万里【万里】。"}
        ]}}));
        let id = &original["result"]["session"];
        let export = call(
            json!({"op":"export","session":id,"format":"epub","path":path,
            "fonts_dir":dir.path(),"book":{"title":"手填书名","author":"手填署名"}}),
        );
        assert_eq!(export["result"]["pages"], 3);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);

        let reopened =
            call(json!({"op":"open_file","path":path,"chapter_flow":true,"options":options}));
        let opened = &reopened["result"];
        assert_eq!(opened["title"], "萬里長風");
        assert_eq!(opened["author"], "楊萬里");
        assert_eq!(opened["outline"][0]["title"], "一出劇院");
        let id = &opened["session"];
        let page = || call(json!({"op":"page","session":id,"index":0}))["result"]["page"].clone();
        let first = page();
        let text: String = first["glyphs"]
            .as_array()
            .unwrap()
            .iter()
            .map(|g| g["text"].as_str().unwrap())
            .collect();
        assert_eq!(text, "一出劇院𠗣萬里【萬里】。");
        assert_eq!(
            first["glyphs"][4]["source"],
            json!({"block":1,"start":0,"end":4})
        );
        let locate =
            |byte| call(json!({"op":"locate","session":id,"source":{"block":1,"byte":byte}}));
        assert_eq!(locate(3)["error"]["code"], "invalid_source");
        assert_eq!(locate(4)["result"]["index"], 0);
        let removed = call(json!({"op":"remove","session":id,"index":0,"column":0}));
        assert_eq!(removed["result"]["outline"], json!([]));
        for settings in [json!({}), options] {
            let updated = call(json!({"op":"configure","session":id,"options":settings}));
            assert_eq!(updated["result"]["title"], "萬里長風");
            assert_eq!(page()["glyphs"][2]["text"], "里");
        }
        assert_eq!(
            call(json!({"op":"undo","session":id}))["result"]["outline"],
            opened["outline"]
        );
        assert_eq!(page(), first);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn hidden_units_leave_navigation_and_notes_in_manuscript_coordinates() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("选诗.txt");
        std::fs::write(
            &path,
            "# 版权页\n版权所有，侵权必究。\n\u{c}# 诗稿\n㓆山[1]。㓆。[1]原书。\n□",
        )
        .unwrap();
        let reply = call(json!({"op":"open_file","path":path,"chapter_flow":true,
            "options":{"omit_copyright":true}}));
        let opened = &reply["result"];
        let id = &opened["session"];
        assert!(opened["warnings"][0].as_str().unwrap().contains('□'));
        assert!(opened["warnings"][1]
            .as_str()
            .unwrap()
            .contains("跳过 1 个"));
        let menu = || {
            call(json!({"op":"book_page","session":id,"part":"contents","index":0,"defer_targets":true}))["result"].clone()
        };
        let target = json!({"block":2,"byte":0});
        assert_eq!(menu()["pending_links"][0]["target"], target);
        assert_eq!(
            call(json!({"op":"locate","session":id,"source":{"block":0,"byte":0}}))["error"]
                ["code"],
            "hidden_source"
        );
        assert_eq!(
            call(json!({"op":"progress","session":id}))["result"]["progress"],
            opened["progress"]
        );
        let page = || {
            call(json!({"op":"book_page","session":id,"part":"body","index":0}))["result"].clone()
        };
        assert_eq!(page()["page"]["glyphs"][0]["source"]["block"], 2);
        let converted = call(
            json!({"op":"configure","session":id,"options":{"omit_copyright":true,"traditional":true}}),
        );
        let outline = &converted["result"]["outline"];
        assert_eq!(outline[0], json!({"block":2,"level":1,"title":"詩稿"}));
        assert_eq!(outline[1]["block"], 3);
        assert_eq!(outline[1]["byte"], 18);
        assert_eq!(menu()["pending_links"][0]["target"], target);
        let comparison = call(json!({"op":"collation_source","session":id}));
        assert_eq!(comparison["result"]["skipped"], 1);
        assert_eq!(
            comparison["result"]["blocks"],
            json!([[1, "诗稿"], [0, "㓆山[1]。㓆。[1]原书。"], [0, "□"]])
        );
        let opening = |block| {
            call(json!({"op":"opening_text","session":id,
            "anchors":[{"block":block,"byte":0}]}))
        };
        assert_eq!(opening(0)["error"]["code"], "hidden_source");
        assert_eq!(
            opening(2)["result"]["paragraphs"],
            json!([{
                "block":2, "opening_block":2, "text":"诗稿", "before":false, "after":false, "changed":false
            }])
        );
        let proof =
            call(json!({"op":"book_page","session":id,"part":"body","index":0,"proof":true}));
        assert_eq!(proof["result"]["originals"]["2"], "㓆");
        let body = page();
        assert!(body.get("originals").is_none());
        assert_eq!(
            body["page"]["glyphs"][2]["source"],
            json!({"block":3,"start":0,"end":3})
        );
        assert_eq!(
            body["note_links"][0]["target"],
            json!({"block":3,"byte":18})
        );
        assert_eq!(body["note_links"][1]["source"]["block"], 3);
        assert_eq!(body["stamps"][0]["glyphs"][0]["source"]["block"], 3);
        let restored = call(json!({"op":"configure","session":id,"options":{"traditional":true}}));
        assert_eq!(restored["result"]["outline"][0]["title"], "版權頁");
        assert_eq!(restored["result"]["warnings"].as_array().unwrap().len(), 2);
        assert_eq!(
            menu()["pending_links"][0]["target"],
            json!({"block":0,"byte":0})
        );
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn opening_text_limits_long_blocks_and_rejects_stale_or_duplicate_anchors() {
        let text = format!("{}小橋，{}末", "𠀀".repeat(3000), "風".repeat(3000));
        let opened = call(json!({"op":"open","document":{"blocks":[{"text":text}]}}));
        let id = &opened["result"]["session"];
        let read = |bytes: &[usize]| {
            let anchors: Vec<_> = bytes
                .iter()
                .map(|byte| json!({"block":0,"byte":byte}))
                .collect();
            call(json!({"op":"opening_text","session":id,"anchors":anchors}))
        };
        let excerpt = &read(&[12000])["result"]["paragraphs"][0];
        assert_eq!(excerpt["before"], true);
        assert_eq!(excerpt["after"], true);
        let window = excerpt["text"].as_str().unwrap();
        assert!(window.len() <= 8192 && window.contains("小橋，"));
        assert_eq!(read(&[0, 4])["error"]["code"], "invalid_source");
        assert_eq!(read(&[1])["error"]["code"], "invalid_source");
        assert_eq!(read(&[text.len()])["error"]["code"], "invalid_source");
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn sample_pages_use_manuscript_anchors_without_resolving_deferred_contents() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("选诗.txt");
        std::fs::write(
            &path,
            "# 版权页\n版权所有，侵权必究。\n\u{c}# 诗稿\n㓆山[1]。㓆。[1]原书。\n㓆【夹注】\n風起山雲動，石間泉水清。日斜林下靜，溪上晚舟明。",
        )
        .unwrap();
        let opened = call(json!({"op":"open_file","path":path,"chapter_flow":true,
            "options":{"columns":1,"traditional":true,"omit_copyright":true,"punctuation":"vermilion"}}));
        let id = &opened["result"]["session"];
        let menu = || {
            call(
                json!({"op":"book_page","session":id,"part":"contents","index":1,"defer_targets":true}),
            )
        };
        let before = menu();
        assert_eq!(before["result"]["pending_links"][0]["target"]["block"], 2);
        let request = json!({"op":"sample_pages","session":id});
        let result = call(request.clone());
        let samples = json!([
            {"kind":"notes","index":2,"source":{"block":3,"byte":18}},
            {"kind":"gloss","index":3,"source":{"block":4,"byte":6}},
            {"kind":"poetry","index":4,"source":{"block":5,"byte":0}}
        ]);
        assert_eq!(
            result["result"],
            json!({"samples":samples,"checked_pages":6,"progress":opened["result"]["progress"]})
        );
        let filtered = call(json!({"op":"sample_pages","session":id,"current":4}));
        assert_eq!(
            filtered["result"]["samples"],
            json!([samples[0], samples[1]])
        );
        assert_eq!(menu(), before);
        for sample in samples.as_array().unwrap() {
            let hit = call(json!({"op":"locate","session":id,"source":sample["source"]}));
            assert_eq!(hit["result"]["index"], sample["index"]);
        }
        for current in [Value::Null, json!(-1), json!("3")] {
            let bad = call(json!({"op":"sample_pages","session":id,"current":current}));
            assert_eq!(bad["error"]["code"], "invalid_request");
        }
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
        assert_eq!(call(request)["error"]["code"], "unknown_session");
    }

    #[test]
    fn restoring_a_filtered_reading_position_does_not_redirect_strict_lookups() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("云桥.txt");
        std::fs::write(
            &path,
            "开卷。\n\u{c}# 版权页\n版权所有。\n\u{c}㓆后\n末段论版权。\n\u{c}# 版权信息\n版权所有。",
        )
        .unwrap();
        let reply = call(json!({"op":"open_file","path":path}));
        let opened = &reply["result"];
        let id = &opened["session"];
        assert_eq!(opened["outline"].as_array().unwrap().len(), 2);
        std::fs::remove_file(path).unwrap();
        let filtered = call(json!({"op":"configure","session":id,
            "options":{"columns":1,"omit_copyright":true,"traditional":true}}));
        let result = &filtered["result"];
        assert_eq!(result["outline"], json!([]));
        let warnings = result["warnings"].to_string();
        assert!(warnings.contains("跳过 2 个") && warnings.contains("目录仅列书名"));
        // With one column, the first contents page only holds 「目錄」.
        let contents = call(json!({"op":"book_page","session":id,"part":"contents",
            "index":1,"defer_targets":true}));
        assert_eq!(
            contents["result"]["pending_links"][0]["target"],
            json!({"block":0,"byte":0})
        );
        let lookup = |op: &str, block: usize, byte: usize| {
            call(json!({"op":op,"session":id,"source":{"block":block,"byte":byte}}))
        };
        for op in ["locate", "locate_retained"] {
            for (block, byte) in [(7, 0), (1, 1), (3, 6)] {
                assert_eq!(lookup(op, block, byte)["error"]["code"], "invalid_source");
            }
        }
        assert_eq!(lookup("locate", 2, 3)["error"]["code"], "hidden_source");
        assert_eq!(
            call(json!({"op":"progress","session":id}))["result"]["progress"],
            result["progress"]
        );
        for (block, byte, index, retained, start) in
            [(2, 3, 1, 3, 0), (5, 0, 2, 4, 0), (3, 3, 1, 3, 3)]
        {
            let located = lookup("locate_retained", block, byte);
            assert_eq!(located["result"]["index"], index);
            assert_eq!(
                located["result"]["source"],
                json!({"block":retained,"byte":start})
            );
            assert_eq!(lookup("locate", retained, start)["result"]["index"], index);
        }
        let restored = call(json!({"op":"configure","session":id,"options":{}}));
        assert_eq!(restored["result"]["outline"], opened["outline"]);
        assert_eq!(restored["result"]["warnings"], opened["warnings"]);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn book_parts_keep_body_anchors_and_move_note_boxes_with_the_printed_column() {
        let reply = call(
            json!({"op":"open","document":{"title":"《山水》","author":"林某","blocks":[
            {"kind":"heading","level":1,"text":"序"},{"text":"甲[1]。"},
            {"text":"乙"},{"text":"丙"},{"text":"丁"},{"text":"戊"},
            {"kind":"heading","level":1,"text":"註釋"},{"text":"[1]異文。"}
        ]},"options":{"half_rail":true,"columns":3}}),
        );
        let id = &reply["result"]["session"];
        let view = |part, index| {
            call(json!({"op":"book_page","session":id,"part":part,
            "index":index,"book":{"author":"","title":"校本","rgb":1193046}}))["result"]
                .clone()
        };
        let cover = view("cover", 0);
        assert_eq!(
            cover["automatic_slip"],
            json!({"title":"山水","author":"林某"})
        );
        assert_eq!(cover["cover"]["author"], "");
        assert_eq!(cover["cover"]["title"], "校本");
        assert_eq!(cover["cover"]["rgb"], 1193046);
        assert_eq!(cover["links"][0]["part"], "contents");
        assert_eq!(cover["note_pairs"], 1);
        assert_eq!(cover["note_links"], json!([]));
        assert_eq!(cover["progress"]["total_pages"], 1);
        assert!(view("cover", 1)["page"].is_null());
        assert_eq!(
            call(json!({"op":"progress","session":id}))["result"]["progress"]["ready_pages"],
            0
        );

        let printed = view("body", 0);
        let plain = call(json!({"op":"page","session":id,"index":0}));
        let body = &plain["result"];
        assert_eq!(printed["verso"], true);
        assert_eq!(
            printed["progress"],
            json!({"ready_pages":1,"total_pages":null})
        );
        assert_eq!(printed["page"]["index"], 0);
        assert!(!printed["decorations"].as_array().unwrap().is_empty());
        let link = &printed["note_links"][0];
        assert_eq!(link["target"], json!({"block":7,"byte":0}));
        assert_eq!(link["source"], body["note_links"][0]["source"]);
        assert_eq!(
            link["x"].as_f64().unwrap() - body["note_links"][0]["x"].as_f64().unwrap(),
            53.5
        );
        let contents = view("contents", 0);
        assert_eq!(contents["progress"]["total_pages"], 1);
        assert_eq!(contents["note_links"], json!([]));
        let target = call(json!({"op":"locate","session":id,"source":link["target"]}));
        assert_eq!(contents["links"][1]["part"], "body");
        assert_eq!(contents["links"][1]["index"], target["result"]["index"]);
        assert_eq!(
            view("body", 2)["note_links"][0]["target"],
            json!({"block":1,"byte":3})
        );
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn deferred_contents_keep_display_titles_and_resolve_only_on_navigation() {
        let opened = call(json!({"op":"open","chapter_flow":true,
        "options":{"punctuation":"vermilion","half_rail":true},
        "document":{"blocks":[
            {"kind":"heading","level":1,"text":"第二卷"},
            {"kind":"heading","level":1,"text":"卷2_1【山行】"},
            {"text":"題序：春來。"},{"text":"山水。".repeat(1100)},
            {"kind":"heading","level":1,"text":"第三卷"},
            {"kind":"heading","level":1,"text":"卷3_1【山行】"},{"text":"晨。"}
        ]}}));
        let id = &opened["result"]["session"];
        assert_eq!(opened["result"]["outline"][2]["bookmark_only"], true);
        let request = json!({"op":"book_page","session":id,"part":"contents","index":0});
        let mut lazy = request.clone();
        lazy["defer_targets"] = json!(true);
        let contents = || call(lazy.clone())["result"].clone();
        let progress = || call(json!({"op":"progress","session":id}))["result"]["progress"].clone();
        let labels = |view: &Value| {
            view["decorations"]
                .as_array()
                .unwrap()
                .iter()
                .filter(|g| g["vermilion"] == true)
                .map(|g| g["text"].as_str().unwrap())
                .collect::<String>()
        };
        let cold = contents();
        assert_eq!(progress(), opened["result"]["progress"]);
        assert_eq!(cold["progress"]["total_pages"], 1);
        let text: String = cold["page"]["glyphs"]
            .as_array()
            .unwrap()
            .iter()
            .map(|g| g["text"].as_str().unwrap())
            .collect();
        assert_eq!(text, "　目錄第二卷　　卷二·一　山行第三卷　　卷三·一　山行");
        assert_eq!(labels(&cold), "待排待排待排待排");
        assert_eq!(cold["links"].as_array().unwrap().len(), 2);
        for (i, block) in [0, 1, 4, 5].into_iter().enumerate() {
            assert_eq!(
                cold["pending_links"][i]["target"],
                json!({"block":block,"byte":0})
            );
        }

        let first = call(json!({"op":"book_page","session":id,"part":"body","index":0}));
        let partial = contents();
        assert_eq!(progress(), first["result"]["progress"]);
        assert_eq!(progress()["ready_pages"], 1);
        assert_eq!(labels(&partial), "一一待排待排");
        assert_eq!(
            partial["pending_links"].as_array().unwrap(),
            &cold["pending_links"].as_array().unwrap()[2..]
        );
        let last = &partial["pending_links"][1];
        let jump = call(json!({"op":"locate","session":id,"source":last["target"]}));
        let index = jump["result"]["index"].as_u64().unwrap();
        assert!(index > 1);
        let mut resolved = contents();
        assert_eq!(resolved["links"][3]["index"], index);
        for key in ["x", "y", "width", "height"] {
            assert_eq!(resolved["links"][3][key], last[key]);
        }
        assert_eq!(
            resolved.as_object_mut().unwrap().remove("pending_links"),
            Some(json!([]))
        );
        assert_eq!(resolved["page"], cold["page"]);
        assert_eq!(progress(), jump["result"]["progress"]);

        let edited = call(json!({"op":"remove","session":id,"index":0,"column":0}));
        let changed = contents();
        assert_eq!(
            changed["pending_links"][2]["target"],
            json!({"block":4,"byte":0})
        );
        assert_eq!(progress(), edited["result"]["progress"]);
        assert_eq!(call(json!({"op":"restore","session":id}))["ok"], true);
        assert_eq!(contents(), cold);
        assert_eq!(call(request)["result"], resolved);
        assert_eq!(progress(), jump["result"]["progress"]);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn book_cache_survives_bad_requests_but_not_edits_reflow_or_changed_options() {
        let title = "序".repeat(52);
        let reply = call(json!({"op":"open","document":{"blocks":[
            {"kind":"heading","level":1,"text":title},{"text":"文"},
            {"kind":"heading","level":1,"text":"甲"},{"text":"甲文"},
            {"kind":"heading","level":1,"text":"乙"},{"text":"乙文"}
        ]},"options":{"columns":2}}));
        let id = &reply["result"]["session"];
        let view = |part, index| {
            call(json!({"op":"book_page","session":id,"part":part,
            "index":index}))["result"]
                .clone()
        };
        let later = view("contents", 1);
        assert_eq!(later["progress"]["ready_pages"], 2);
        for book in [
            json!(null),
            json!([]),
            json!({"unknown":true}),
            json!({"scheme":"?"}),
            json!({"face":"iansui"}),
            json!({"face":"sung"}),
            json!({"face":"genryu"}),
            json!({"face":"huninn"}),
            json!({"paper":"unknown"}),
            json!({"defer_targets":true}),
            json!({"cover":false,"rgb":16777216}),
            json!({"title":"甲\n乙"}),
        ] {
            for mut op in [
                json!({"op":"book_page","session":id,"part":"contents","index":0}),
                json!({"op":"export","session":id,"format":"pdf","path":"x.pdf","fonts_dir":"."}),
            ] {
                op["book"] = book.clone();
                let error = call(op);
                assert!(
                    matches!(
                        error["error"]["code"].as_str(),
                        Some("invalid_request" | "invalid_options")
                    ),
                    "{error}"
                );
            }
        }
        let invalid = call(json!({"op":"book_page","session":id,"part":"contents",
            "index":0,"defer_targets":null}));
        assert_eq!(invalid["error"]["code"], "invalid_request");
        assert_eq!(
            call(json!({"op":"configure","session":id,"options":{"columns":0}}))["ok"],
            false
        );
        assert_eq!(view("contents", 0)["progress"], later["progress"]);
        let hidden = call(
            json!({"op":"book_page","session":id,"part":"cover","index":0,
            "book":{"cover":false}}),
        );
        assert_eq!(hidden["result"]["progress"]["total_pages"], 0);
        assert!(hidden["result"]["page"].is_null());
        assert_eq!(view("contents", 0)["progress"]["ready_pages"], 1);
        assert_eq!(view("cover", 0)["cover"]["title"], title);
        // Removing part of a heading changes both index and slip, but not the block count.
        assert_eq!(
            call(json!({"op":"remove","session":id,"index":0,"column":0}))["ok"],
            true
        );
        let shorter = view("cover", 0);
        assert!(shorter["automatic_slip"]["title"].as_str().unwrap().len() < title.len());
        assert_eq!(call(json!({"op":"undo","session":id}))["ok"], true);
        assert_eq!(view("cover", 0)["cover"]["title"], title);
        assert_eq!(
            call(json!({"op":"configure","session":id,"options":{}}))["ok"],
            true
        );
        assert_eq!(view("contents", 0)["progress"]["total_pages"], 1);
        assert_eq!(
            call(json!({"op":"remove","session":id,"index":0}))["ok"],
            true
        );
        assert_eq!(view("cover", 0)["cover"]["title"], "甲");
        assert_eq!(call(json!({"op":"restore","session":id}))["ok"], true);
        assert_eq!(view("cover", 0)["cover"]["title"], title);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn only_export_with_a_book_object_adds_front_matter_and_body_page_count() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("InkLeaf.ttf"),
            include_bytes!("../../../../resources/fonts/InkWood.ttf"),
        )
        .unwrap();
        let reply = call(
            json!({"op":"open","document":{"title":"原題","author":"原署",
            "blocks":[{"kind":"heading","level":1,"text":"甲"},{"text":"一。"}]}}),
        );
        let id = &reply["result"]["session"];
        for format in ["pdf", "epub", "html"] {
            for (i, book) in [None, Some(json!({})), Some(json!({"cover":false}))]
                .into_iter()
                .enumerate()
            {
                let path = dir.path().join(format!("校樣{i}.{format}"));
                let mut request = json!({"op":"export","format":format,"path":path,"session":id,"fonts_dir":dir.path()});
                if let Some(book) = book {
                    request["book"] = book;
                }
                let result = call(request.clone());
                assert_eq!(result["result"]["pages"], [1, 3, 2][i]);
                assert_eq!(
                    result["result"]
                        .get("body_pages")
                        .map(|n| n.as_u64().unwrap()),
                    (i != 0).then_some(1)
                );
                assert_eq!(call(request)["error"]["code"], "already_exists");
                if format == "epub" {
                    let read = call(json!({"op":"open_file","path":path}));
                    assert_eq!(read["result"]["title"], "原題");
                    assert_eq!(read["result"]["author"], "原署");
                    assert_eq!(read["result"]["outline"], reply["result"]["outline"]);
                    assert_eq!(
                        call(json!({"op":"close","session":read["result"]["session"]}))["ok"],
                        true
                    );
                }
            }
        }
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    fn collect_export(session: &Value, job: &Value, mut inspect: impl FnMut(&Value)) -> Value {
        assert!(job.is_u64());
        let start = std::time::Instant::now();
        let mut pages = 0;
        loop {
            let reply = call(json!({"op":"export_poll","session":session,"job":job}));
            let result = &reply["result"];
            if reply["ok"] == false || result["done"] == true {
                return reply;
            }
            assert_eq!(result["job"], *job);
            assert_eq!(result["done"], false);
            let next = result["pages"].as_u64().unwrap();
            assert!(next >= pages);
            pages = next;
            if let Some(total) = result["total_pages"].as_u64() {
                assert!(pages <= total);
            }
            inspect(result);
            assert!(start.elapsed().as_secs() < 15, "{result}");
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
    }

    #[test]
    fn export_stop_during_the_body_releases_the_same_session_for_edit_and_retry() {
        for format in ["pdf", "html"] {
            stop_and_retry(format);
        }
    }

    fn stop_and_retry(format: &str) {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("InkLeaf.ttf"),
            include_bytes!("../../../../resources/fonts/InkWood.ttf"),
        )
        .unwrap();
        let path = dir.path().join(format!("长卷.{format}"));
        let opened = call(
            json!({"op":"open","document":{"blocks":[{"text":"山川".repeat(20000)}]},
            "options":{"columns":1}}),
        );
        let id = &opened["result"]["session"];
        let request = json!({"op":"export_start","session":id,"format":format,"book":{},
            "path":path,"fonts_dir":dir.path()});
        let started = call(request.clone());
        let job = &started["result"]["job"];
        let cancel = json!({"op":"export_cancel","session":id,"job":job});
        assert_eq!(call(request.clone())["error"]["code"], "export_busy");
        assert_eq!(
            call(json!({"op":"page","session":id,"index":0}))["error"]["code"],
            "export_busy"
        );
        let mut stopped = false;
        let reply = collect_export(id, job, |p| {
            if !stopped && p["stage"] == "body" && p["pages"].as_u64().unwrap() > 2 {
                assert_eq!(p.get("total_pages"), Some(&Value::Null));
                assert_eq!(p["stopping"], false);
                assert_eq!(call(cancel.clone())["result"]["accepted"], true);
                stopped = true;
            }
        });
        assert_eq!(reply["error"]["code"], "cancelled");
        assert!(stopped && !path.exists());
        assert_eq!(std::fs::read_dir(dir.path()).unwrap().count(), 1);
        let progress = call(json!({"op":"progress","session":id}));
        assert!(progress["result"]["progress"]["total_pages"].is_null());
        assert_eq!(
            call(json!({"op":"remove","session":id,"index":0}))["ok"],
            true
        );
        assert_eq!(
            call(json!({"op":"configure","session":id,
            "options":{"columns":16,"font_size":12}}))["ok"],
            true
        );
        let retry = call(request);
        let next = &retry["result"]["job"];
        assert_ne!(next, job);
        assert_eq!(call(cancel)["error"]["code"], "unknown_export");
        let reply = collect_export(id, next, |_| {});
        let output = &reply["result"]["output"];
        assert_eq!(reply["result"]["job"], *next);
        assert_eq!(output["path"], json!(path));
        assert_eq!(
            output["pages"].as_u64().unwrap(),
            output["body_pages"].as_u64().unwrap() + 2
        );
        assert_eq!(
            call(json!({"op":"export_poll","session":id,"job":next}))["error"]["code"],
            "unknown_export"
        );
        assert_eq!(call(json!({"op":"undo","session":id}))["ok"], true);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn export_handles_isolate_sessions_and_preserve_terminal_success_and_errors() {
        let dir = tempfile::tempdir().unwrap();
        let path = dir.path().join("正文.epub");
        let draft = json!({"op":"open","document":{"blocks":[{"text":"甲"}]}});
        let first = call(draft.clone());
        let second = call(draft);
        let a = &first["result"]["session"];
        let b = &second["result"]["session"];
        let start = |session: &Value| {
            call(
                json!({"op":"export_start","session":session,"format":"epub","path":path,
                "fonts_dir":dir.path()}),
            )["result"]["job"]
                .clone()
        };
        let failed = start(a);
        assert_eq!(
            collect_export(a, &failed, |_| {})["error"]["code"],
            "export_failed"
        );
        assert!(!path.exists());
        std::fs::write(
            dir.path().join("InkLeaf.ttf"),
            include_bytes!("../../../../resources/fonts/InkWood.ttf"),
        )
        .unwrap();
        let job = start(a);
        assert_eq!(
            call(json!({"op":"export_cancel","session":b,"job":job}))["error"]["code"],
            "unknown_export"
        );
        let since = std::time::Instant::now();
        while !path.exists() {
            assert!(since.elapsed().as_secs() < 10);
            std::thread::sleep(std::time::Duration::from_millis(1));
        }
        assert_eq!(
            call(json!({"op":"export_cancel","session":a,"job":job}))["result"]["accepted"],
            false
        );
        let competing = start(b);
        assert_eq!(
            collect_export(b, &competing, |_| {})["error"]["code"],
            "already_exists"
        );
        let reply = collect_export(a, &job, |_| {});
        let output = &reply["result"]["output"];
        assert_eq!(output["pages"], 1);
        assert!(output.get("body_pages").is_none());
        assert!(output["warnings"].is_array());
        assert_eq!(call(json!({"op":"close","session":a}))["ok"], true);
        let abandoned = start(b);
        assert_eq!(call(json!({"op":"close","session":b}))["ok"], true);
        assert_eq!(
            call(json!({"op":"export_poll","session":b,"job":abandoned}))["error"]["code"],
            "unknown_session"
        );
    }

    #[test]
    fn thread_bound_requires_manuscript_pdf_and_preserves_existing_exports() {
        let dir = tempfile::tempdir().unwrap();
        std::fs::write(
            dir.path().join("InkLeaf.ttf"),
            include_bytes!("../../../../resources/fonts/InkWood.ttf"),
        )
        .unwrap();
        let opened = call(json!({"op":"open","document":{"blocks":[
            {"kind":"heading","level":1,"text":"卷上"},{"text":"甲"},
            {"kind":"heading","level":1,"text":"卷下"},{"text":"乙"}
        ]}}));
        let id = &opened["result"]["session"];
        let original = dir.path().join("保版.pdf");
        let mut op = json!({"op":"export","session":id,"format":"pdf","book":{},
            "path":original,"fonts_dir":dir.path()});
        let normal = call(op.clone());
        assert_eq!(normal["result"]["pages"], 4);
        assert!(normal["result"].get("booklets").is_none());
        let fixed = call(json!({"op":"open_file","allow_edition":true,"path":original}));
        let draft = dir.path().join("保版.moye");
        let saved = call(
            json!({"op":"save_manuscript","session":fixed["result"]["session"],
            "path":draft,"book":{}}),
        );
        assert_eq!(saved["error"]["code"], "read_only_edition");
        assert!(!draft.exists());
        let target = dir.path().join("線裝.pdf");
        op["path"] = json!(target);
        for bad in [
            json!(null),
            json!([]),
            json!({"paper":"tabloid","colophon":false}),
        ] {
            op["binding"] = bad;
            assert_eq!(call(op.clone())["error"]["code"], "invalid_request");
        }
        op["binding"] = json!({"paper":"a4","colophon":true});
        op["format"] = json!("epub");
        assert_eq!(call(op.clone())["error"]["code"], "invalid_request");
        op["format"] = json!("pdf");
        op["session"] = fixed["result"]["session"].clone();
        assert_eq!(call(op.clone())["error"]["code"], "read_only_edition");
        let annotate = json!({"op":"annotate","session":op["session"],"expected":"甲","remove":false,
            "annotation":{"range":{"block":1,"start":0,"end":3},"kind":"circle","ink":"black"}});
        assert_eq!(call(annotate)["error"]["code"], "read_only_edition");
        assert!(!target.exists());
        op["session"] = id.clone();
        let printed = call(op);
        assert_eq!(printed["result"]["booklets"], 2);
        assert_eq!(printed["result"]["pages"], 8);
        assert_eq!(printed["result"]["body_pages"], 2);
        for session in [id, &fixed["result"]["session"]] {
            assert_eq!(call(json!({"op":"close","session":session}))["ok"], true);
        }
    }

    #[test]
    fn file_requests_keep_import_warnings_and_refuse_overwrites() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("江南.txt");
        let text = "# 卷一\n甲□乙。\n";
        std::fs::write(&source, text).unwrap();
        let reply = call(json!({"op":"open_file","path":source}));
        let opened = &reply["result"];
        let id = &opened["session"];
        assert_eq!(opened["title"], "江南");
        assert_eq!(opened["author"], "");
        assert_eq!(opened["outline"][0]["title"], "卷一");
        assert!(opened["warnings"][0].as_str().unwrap().contains('□'));
        for format in ["pdf", "epub", "html"] {
            let export = call(json!({"op":"export","session":id,"format":format,
                "path":source,"fonts_dir":dir.path()}));
            assert_eq!(export["error"]["code"], "already_exists");
            assert_eq!(std::fs::read_to_string(&source).unwrap(), text);
        }
        let out = dir.path().join("新书.pdf");
        let failed = call(json!({"op":"export","session":id,"format":"pdf",
            "path":out,"fonts_dir":dir.path()}));
        assert_eq!(failed["error"]["code"], "export_failed");
        assert!(!out.exists());
        let missing = call(json!({"op":"open_file","path":dir.path().join("缺.txt")}));
        assert_eq!(missing["error"]["code"], "import_failed");
        let page = call(json!({"op":"page","session":id,"index":0}));
        assert_eq!(page["result"]["page"]["glyphs"][3]["text"], "□");
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn annotations_keep_punctuation_and_original_positions_when_toggled() {
        let id = call(
            json!({"op":"open","options":{"traditional":true,"punctuation":"vermilion"},
            "document":{"blocks":[{"text":"㓆聽雨。"}]}}),
        )["result"]["session"]
            .clone();
        let range = json!({"block":0,"start":3,"end":9});
        let page = || {
            call(json!({"op":"book_page","session":id,"part":"body","index":0,"proof":true}))
                ["result"]
                .clone()
        };
        let plain = page();
        assert!(plain.get("annotations").is_none());
        let annotation = json!({"range":range,"kind":"circle","ink":"black"});
        let ink = call(
            json!({"op":"annotate","session":id,"annotation":annotation,"expected":"聽雨","remove":false}),
        );
        assert_eq!(ink["result"]["undo_correction"]["annotation"], true);
        let marked = page();
        assert_eq!(marked["annotations"]["marks"].as_array().unwrap().len(), 2);
        assert_eq!(plain["page"], marked["page"]);
        assert_eq!(plain["page"]["glyphs"][3]["vermilion"], true);
        let at = call(json!({"op":"annotations_at","session":id,"range":range,"expected":"聽雨"}));
        assert_eq!(at["result"]["items"][0], annotation);
        let hidden = call(json!({"op":"show_annotations","session":id,"visible":false}));
        assert_eq!(hidden["result"]["progress"], ink["result"]["progress"]);
        let off = page();
        assert_eq!(off["annotations_visible"], false);
        assert!(off.get("annotations").is_none());
        assert_eq!(plain["page"], off["page"]);
        assert_eq!(
            call(json!({"op":"undo","session":id}))["result"]["can_undo"],
            false
        );
        assert_eq!(page(), plain);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn corrections_guard_original_bytes_and_return_only_the_current_inverse_patch() {
        let id = call(json!({"op":"open","options":{"traditional":true},
            "document":{"blocks":[{"text":"㓆元積與元稹"}]}}))["result"]["session"]
            .as_u64()
            .unwrap();
        let page =
            || call(json!({"op":"book_page","session":id,"index":0,"part":"body","proof":true}));
        let change = json!({"op":"replace","session":id,"range":{"block":0,"start":3,"end":9},
            "expected":"元積","text":"元稹公"});
        let edited = call(change.clone());
        assert_eq!(
            edited["result"]["undo_correction"],
            json!({"range":{"block":0,"start":3,"end":12},"original":"元積"})
        );
        assert_eq!(call(change)["error"]["code"], "stale_selection");
        let named = call(
            json!({"op":"mark_name","session":id,"range":{"block":0,"start":3,"end":9},
            "expected":"元稹","enabled":true}),
        );
        assert_eq!(named["result"]["can_undo"], true);
        assert_eq!(page()["result"]["page"]["glyphs"][1]["name_line"], true);
        let undo = || call(json!({"op":"undo","session":id}));
        assert_eq!(
            undo()["result"]["undo_correction"],
            edited["result"]["undo_correction"]
        );
        assert!(page()["result"]["page"]["glyphs"][1]["name_line"].is_null());
        assert_eq!(undo()["result"]["can_undo"], false);
        assert_eq!(page()["result"]["page"]["glyphs"][2]["text"], "積");
        call(json!({"op":"close","session":id}));
    }

    #[test]
    fn file_edits_keep_the_handle_and_import_warnings_across_reflow_export_and_undo() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("江南.txt");
        let text = "# 卷一\n「𠀀【異，文】。」\n# 卷二\n甲□乙。\n";
        std::fs::write(&source, text).unwrap();
        let reply = call(json!({"op":"open_file","path":source,
            "options":{"columns":2,"punctuation":"vermilion"}}));
        let opened = &reply["result"];
        let id = &opened["session"];
        let removed = call(json!({"op":"remove","session":id,"index":0,"column":1}));
        let mut expected = opened.clone();
        expected["outline"][1]["block"] = json!(1);
        expected["can_undo"] = json!(true);
        expected["can_restore"] = json!(true);
        assert_eq!(removed["result"], expected);
        assert_eq!(
            call(json!({"op":"configure","session":id,"options":{"columns":1}}))["ok"],
            true
        );
        // Exercise a successful export even in a checkout without the large body face.
        std::fs::write(
            dir.path().join("InkLeaf.ttf"),
            include_bytes!("../../../../resources/fonts/InkWood.ttf"),
        )
        .unwrap();
        let exported = call(json!({"op":"export","session":id,"format":"pdf",
            "path":dir.path().join("新书.pdf"),"fonts_dir":dir.path()}));
        assert_eq!(exported["result"]["pages"], 3);
        let restored = call(json!({"op":"undo","session":id}));
        expected = opened.clone();
        expected["can_undo"] = json!(false);
        expected["can_restore"] = json!(false);
        assert_eq!(restored["result"], expected);
        let page = call(json!({"op":"page","session":id,"index":1}));
        assert_eq!(page["result"]["page"]["glyphs"][1]["text"], "𠀀");
        assert_eq!(std::fs::read_to_string(&source).unwrap(), text);
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn invalid_edits_do_not_delete_a_page_or_consume_the_previous_undo() {
        let reply = call(
            json!({"op":"open","document":{"title":"江南","author":"山人",
            "blocks":[{"text":"甲"},{"text":"乙"}]},"options":{"columns":1}}),
        );
        let id = &reply["result"]["session"];
        let removed = call(json!({"op":"remove","session":id,"index":0}));
        assert_eq!(
            removed["result"],
            json!({"session":id,"title":"江南","author":"山人",
            "outline":[],"warnings":[],"progress":reply["result"]["progress"],"can_undo":true,
            "can_restore":true})
        );
        for (request, code) in [
            (
                json!({"op":"remove","session":id,"index":0,"column":null}),
                "invalid_request",
            ),
            (
                json!({"op":"remove","session":id,"index":1}),
                "invalid_page",
            ),
            (
                json!({"op":"remove","session":id,"index":0,"column":1}),
                "invalid_column",
            ),
            (
                json!({"op":"remove","session":id,"index":0}),
                "would_empty_document",
            ),
        ] {
            assert_eq!(call(request)["error"]["code"], code);
        }
        assert_eq!(
            call(json!({"op":"progress","session":id}))["result"]["progress"],
            reply["result"]["progress"]
        );
        let page = call(json!({"op":"page","session":id,"index":0}));
        assert_eq!(page["result"]["page"]["glyphs"][0]["text"], "乙");
        assert_eq!(
            call(json!({"op":"undo","session":id}))["result"]["can_undo"],
            false
        );
        assert_eq!(
            call(json!({"op":"undo","session":id}))["error"]["code"],
            "nothing_to_undo"
        );
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn batch_edits_undo_once_and_restore_the_opened_file_without_reading_it_again() {
        let dir = tempfile::tempdir().unwrap();
        let source = dir.path().join("校樣.txt");
        std::fs::write(
            &source,
            "# 卷首\n𠀀【舊，注】。\n甲。\n乙。\n丙。\n丁。\n# 卷末□\n",
        )
        .unwrap();
        let reply = call(json!({"op":"open_file","path":source,"options":{"columns":1}}));
        let opened = &reply["result"];
        let id = &opened["session"];
        assert!(opened.get("can_restore").is_none());
        assert_eq!(opened["outline"][1]["block"], 6);
        std::fs::write(&source, "另一份原件").unwrap();
        let removed = call(json!({"op":"remove_pages","session":id,
            "ranges":[{"start":4,"end":5},{"start":1,"end":1},{"start":4,"end":4}]}));
        let mut expected = opened.clone();
        expected["outline"][1]["block"] = json!(3);
        expected["can_undo"] = json!(true);
        expected["can_restore"] = json!(true);
        assert_eq!(removed["result"], expected);
        let columns = call(json!({"op":"remove_columns","session":id,
            "start":{"index":2,"column":0},"end":{"index":1,"column":0}}));
        expected["outline"][1]["block"] = json!(1);
        assert_eq!(columns["result"], expected);
        assert_eq!(
            call(json!({"op":"configure","session":id,"options":{"columns":2}}))["ok"],
            true
        );
        expected["outline"][1]["block"] = json!(3);
        expected["can_undo"] = json!(false);
        assert_eq!(call(json!({"op":"undo","session":id}))["result"], expected);
        assert_eq!(
            call(json!({"op":"undo","session":id}))["error"]["code"],
            "nothing_to_undo"
        );
        expected["outline"] = opened["outline"].clone();
        expected["can_restore"] = json!(false);
        assert_eq!(
            call(json!({"op":"restore","session":id}))["result"],
            expected
        );
        let page = call(json!({"op":"page","session":id,"index":0}));
        assert_eq!(page["result"]["page"]["glyphs"][2]["text"], "𠀀");
        assert_eq!(
            call(json!({"op":"restore","session":id}))["error"]["code"],
            "nothing_to_restore"
        );
        assert_eq!(std::fs::read_to_string(&source).unwrap(), "另一份原件");
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn malformed_batches_cannot_widen_a_deletion() {
        let reply = call(json!({"op":"open","options":{"columns":1},
            "document":{"blocks":[{"text":"甲"},{"text":"乙"},{"text":"丙"}]}}));
        let id = &reply["result"]["session"];
        for ranges in [
            json!([]),
            json!([{"start":1,"end":0}]),
            json!([{"start":0,"end":null}]),
            json!([{"start":0,"end":0},{"start":1}]),
            json!([{"start":0,"end":0,"column":0}]),
            json!([[0, 1]]),
        ] {
            let error = call(json!({"op":"remove_pages","session":id,"ranges":ranges}));
            assert_eq!(error["error"]["code"], "invalid_request", "{ranges}");
        }
        for end in [
            json!({"index":1}),
            json!({"index":1,"column":-1}),
            json!({"index":1,"column":0,"extra":false}),
            json!([1, 0]),
        ] {
            let error = call(json!({"op":"remove_columns","session":id,
                "start":{"index":0,"column":0},"end":end}));
            assert_eq!(error["error"]["code"], "invalid_request", "{end}");
        }
        assert_eq!(
            call(json!({"op":"progress","session":id}))["result"]["progress"],
            reply["result"]["progress"]
        );
        assert_eq!(
            call(json!({"op":"restore","session":id}))["error"]["code"],
            "nothing_to_restore"
        );
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn abi_reconfigures_and_locates_without_reopening_the_document() {
        let open = call(json!({"op":"open","document":{"blocks":[
            {"kind":"heading","level":2,"text":"小題"},{"text":"甲【異文】乙。"}
        ]}}));
        let id = &open["result"]["session"];
        let page = call(json!({"op":"page","session":id,"index":0}));
        assert_eq!(page["result"]["progress"]["total_pages"], 1);
        let invalid = call(json!({"op":"configure","session":id,"options":{"columns":0}}));
        assert_eq!(invalid["error"]["code"], "invalid_options");
        let state = call(json!({"op":"progress","session":id}));
        assert_eq!(state["result"]["progress"], page["result"]["progress"]);

        let configured = call(json!({"op":"configure","session":id,
            "options":{"columns":1,"punctuation":"vermilion"}}));
        assert_eq!(configured["result"]["progress"]["ready_pages"], 0);
        let located = call(json!({"op":"locate","session":id,"source":{"block":1,"byte":3}}));
        assert_eq!(located["result"]["index"], 1);
        let second = call(json!({"op":"page","session":id,"index":1}));
        let bracket = &second["result"]["page"]["glyphs"][1];
        assert_eq!(bracket["lane"], "gloss_right");
        assert_eq!(bracket["wood"], true);
        assert_eq!(bracket["vermilion"], false);
        assert_eq!(bracket["hidden"], true);
        assert_eq!(bracket["source"], json!({"block":1,"start":3,"end":6}));
        let invalid = call(json!({"op":"locate","session":id,"source":{"block":1,"byte":4}}));
        assert_eq!(invalid["error"]["code"], "invalid_source");
        let past_end = call(json!({"op":"page","session":id,"index":2}));
        assert_eq!(past_end["ok"], true);
        assert!(past_end["result"]["page"].is_null());
        assert_eq!(call(json!({"op":"close","session":id}))["ok"], true);
    }

    #[test]
    fn abi_distinguishes_bad_buffers_documents_and_empty_pages() {
        for bytes in [None, Some(&b""[..]), Some(&b"\xff"[..]), Some(&b"{}"[..])] {
            let reply = raw(bytes);
            assert_eq!(reply["ok"], false);
            assert_eq!(reply["error"]["code"], "invalid_request");
            assert!(reply.get("result").is_none());
        }
        for blocks in [
            json!([]),
            json!([{"text":"\n"}]),
            json!([{"text":"題","kind":"heading"}]),
        ] {
            let reply = call(json!({"op":"open","document":{"blocks":blocks}}));
            assert_eq!(reply["error"]["code"], "invalid_document");
        }
    }
}
