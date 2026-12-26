//! Moye books are identified by their physical navigation, not by extracting
//! vertical text. Keep the verified bytes so a later path change cannot swap pages.

mod manifest;

use super::{
    checked_pages, field, load_unprotected_pdf, named_destinations, optional, Dictionary, Document,
    File, HashMap, HashSet, ImportError, Object, ObjectId, Result, MAX_BLOCKS, MAX_TEXT,
};
use manifest::Manifest;
use serde::Serialize;
use std::sync::Arc;

pub(super) const MARKER: &[u8] = b"MoyeEdition";
const INVALID: ImportError =
    ImportError::Invalid("无法确认墨叶成书的书名、目录或页目标，请使用原始文档。");
const RESTRICTED: ImportError =
    ImportError::Invalid("此 PDF 有保护、签名或不支持的交互内容，无法调整封面。");

fn rust_font(name: &[u8], font: &Dictionary) -> bool {
    let Ok(base) = font.get(b"BaseFont").and_then(Object::as_name) else {
        return false;
    };
    matches!(base.strip_prefix(b"MOYEA"),
        Some([b'A'..=b'D', b'+', face @ ..]) if face.strip_suffix(b"-Regular") == Some(name))
        && name.starts_with(b"Ink")
        && font.get(b"Subtype").and_then(Object::as_name).ok() == Some(b"Type0")
        && font.get(b"Encoding").and_then(Object::as_name).ok() == Some(b"Identity-H")
}

pub(super) fn rust_body(pdf: &Document, page: ObjectId) -> bool {
    // Only inspect a body leaf: an authentic old book may have a new Rust cover.
    let fonts = pdf
        .get_dictionary(page)
        .and_then(|d| d.get_deref(b"Resources", pdf))
        .and_then(Object::as_dict)
        .and_then(|d| d.get(b"Font"))
        .and_then(Object::as_dict);
    fonts.is_ok_and(|fonts| {
        fonts.iter().any(|(name, value)| {
            value
                .as_reference()
                .and_then(|id| pdf.get_dictionary(id))
                .is_ok_and(|font| rust_font(name, font))
        })
    })
}

/// Body-only bookmarks. `index` is local to the body, including any unmarked preface.
#[derive(Clone, Debug, PartialEq, Eq, Serialize)]
pub struct EditionBookmark {
    pub level: u8,
    pub title: String,
    pub index: usize,
    #[serde(skip)]
    bookmark_only: bool,
}

impl EditionBookmark {
    pub fn is_printed(&self) -> bool {
        !self.bookmark_only
    }
}

/// Rectangles in top-left points. `target` is a zero-based **original** physical page.
#[derive(Clone, Copy, Debug, PartialEq)]
pub struct EditionLink {
    pub x: f32,
    pub y: f32,
    pub width: f32,
    pub height: f32,
    pub target: usize,
}

impl EditionLink {
    fn matches_width(&self, capacity: usize) -> bool {
        if capacity == 11 {
            self.width == 40.
        } else {
            // Non-integral column edges are stored as two separate PDF reals.
            (self.width - (451. / capacity as f32 - 1.)).abs() < 0.001
        }
    }

    fn column(&self, capacity: usize) -> bool {
        self.height > 500. && (self.width >= 35. || self.matches_width(capacity))
    }
}

fn columns(page: &[EditionLink], capacity: usize) -> Vec<&EditionLink> {
    let mut columns: Vec<_> = page.iter().filter(|l| l.column(capacity)).collect();
    columns.sort_by(|a, b| b.x.total_cmp(&a.x));
    columns
}

fn check_columns(
    pages: &[Vec<EditionLink>],
    menu: &[&EditionBookmark],
    capacity: usize,
) -> Result<()> {
    let mut targets = Vec::new();
    for page in pages {
        let row = columns(page, capacity);
        if row.is_empty() {
            return Err(INVALID);
        }
        targets.extend(row.into_iter().map(|l| l.target));
    }
    // Wrapped titles add columns, but not at the expense of another page's entries.
    let mut actual = targets.chunk_by(|a, b| a == b);
    for group in menu.chunk_by(|a, b| a.index == b.index) {
        let hits = actual.next().ok_or(INVALID)?;
        if hits[0] != group[0].index || hits.len() < group.len() {
            return Err(INVALID);
        }
    }
    actual.next().is_none().then_some(()).ok_or(INVALID)
}

fn check_contents(
    links: &[Vec<EditionLink>],
    start: usize,
    body: usize,
    entries: &[EditionBookmark],
    capacity: usize,
) -> Result<()> {
    let menu: Vec<_> = entries.iter().filter(|e| e.is_printed()).collect();
    if menu.is_empty() || !menu.is_sorted_by_key(|entry| entry.index) {
        return Err(INVALID);
    }
    let front = &links[start];
    let heads = columns(front, capacity);
    if !heads.iter().any(|l| l.target < body || l.height == 530.) {
        // At one column the heading 目錄 occupies the first page by itself.
        let skip = usize::from(capacity == 1 && heads.is_empty());
        return check_columns(&links[start + skip..body], &menu, capacity);
    }

    // In a numbered overview the title links to a section index, while its
    // folio directly below links to the first body page of that section.
    let groups: Vec<_> = menu.chunk_by(|_, b| b.level != 1).collect();
    let folios: Vec<_> = front.iter().filter(|l| l.height == 136.).collect();
    if menu.len() <= 2 * capacity
        || !(2..capacity).contains(&groups.len())
        || heads.len() != groups.len()
        || heads.windows(2).any(|w| w[0].x == w[1].x)
        || folios.len() != groups.iter().filter(|g| g.len() > 1).count()
    {
        return Err(INVALID);
    }
    let mut end = body;
    for (group, head) in groups.iter().zip(heads).rev() {
        if head.y != 56. || !head.matches_width(capacity) {
            return Err(INVALID);
        }
        if group.len() == 1 {
            if head.height != 666. || head.target != group[0].index {
                return Err(INVALID);
            }
            continue;
        }
        if head.height != 530.
            || !(start + 1..end).contains(&head.target)
            || !folios.iter().any(|f| {
                f.x == head.x && f.width == head.width && f.y == 586. && f.target == group[0].index
            })
        {
            return Err(INVALID);
        }
        check_columns(&links[head.target..end], group, capacity)?;
        end = head.target;
    }
    (end == start + 1).then_some(()).ok_or(INVALID)
}

pub struct PdfEdition {
    original: Arc<Vec<u8>>,
    title: String,
    author: String,
    credit: String,
    cover_text: Option<String>,
    contents_start: usize,
    body_start: usize,
    outline: Vec<EditionBookmark>,
    links: Vec<Vec<EditionLink>>,
}

impl PdfEdition {
    /// Check a finished file before publishing it, using the same gate as import.
    pub fn read(file: File) -> Result<Self> {
        let (bytes, pdf) = load_unprotected_pdf(file)?;
        Self::parse(bytes, &pdf)
    }

    pub(super) fn parse(original: Vec<u8>, pdf: &Document) -> Result<Self> {
        let info = pdf.trailer.get_deref(b"Info", pdf)?.as_dict()?;
        let creator = field(pdf, info, b"Creator")?;
        let catalog = pdf.catalog()?;
        let marked = catalog.has(MARKER);
        let legacy = matches!(
            creator.strip_prefix("墨叶 · 古籍排印 "),
            Some("1.1" | "1.1.1" | "1.2" | "1.3" | "1.4" | "1.5" | "1.5.1" | "1.5.2" | "1.6")
        );
        if (marked && creator != "墨叶 · Rust") || (!marked && !legacy) {
            return Err(ImportError::PdfEdition);
        }
        let title = field(pdf, info, b"Title")?;
        let author = field(pdf, info, b"Author")?;
        if title.is_empty() || title.chars().any(char::is_control) {
            return Err(INVALID);
        }
        if ["Perms", "AcroForm", "AA", "OpenAction", "Collection"]
            .iter()
            .any(|key| catalog.has(key.as_bytes()))
        {
            return Err(RESTRICTED);
        }
        if let Some(names) = optional(pdf, catalog, b"Names")? {
            if names.as_dict()?.iter().any(|(key, _)| key != b"Dests") {
                return Err(RESTRICTED);
            }
        }
        for object in pdf.objects.values() {
            if matches!(object.type_name().ok(), Some(b"Sig" | b"DocTimeStamp"))
                || object.as_dict().is_ok_and(|d| {
                    d.has(b"ByteRange")
                        || d.has(b"FT")
                            && d.get(b"FT").and_then(Object::as_name).ok() == Some(b"Sig")
                })
            {
                return Err(RESTRICTED);
            }
            if let Object::Stream(stream) = object {
                if stream.dict.has(b"F")
                    || stream.dict.has(b"Filter")
                        && stream.filters()?.contains(&b"Crypt".as_slice())
                {
                    return Err(RESTRICTED);
                }
            }
        }
        let pages = checked_pages(pdf)?;
        let targets = Targets::new(pdf, &pages)?;
        let mut manifest = marked.then(|| Manifest::read(pdf, &pages)).transpose()?;
        let mut links = Vec::with_capacity(pages.len());
        let mut count = 0;
        for &page in &pages {
            links.push(targets.page_links(page, &mut count, manifest.as_mut())?);
        }
        if let Some(book) = &mut manifest {
            book.fonts(pdf)?;
        }
        let mut entries = targets.outline(manifest.as_mut())?;
        let contents_start = usize::from(entries.first().is_some_and(|e| e.title == "封面"));
        let Some(first) = entries.get(contents_start + 1) else {
            return Err(INVALID);
        };
        let toc = &entries[contents_start];
        if entries[0].index != 0
            || toc.level != 1
            || toc.title != "目錄"
            || toc.index != contents_start
            || first.level != 1
            || first.index <= contents_start
        {
            return Err(INVALID);
        }
        if contents_start == 1
            && !matches!(&links[0][..], [link] if link.target == 1 && link.column(11))
        {
            return Err(INVALID);
        }
        let (body_start, capacity) = if let Some(book) = manifest {
            book.verify(pdf, info, contents_start, entries.len(), &links)?
        } else {
            // A legacy book may have unbookmarked preface pages.
            let mut body = first.index;
            while body > contents_start + 1 && !links[body - 1].iter().any(|l| l.column(11)) {
                body -= 1;
            }
            (body, 11)
        };
        if links[contents_start..]
            .iter()
            .flatten()
            .any(|l| l.target < contents_start)
        {
            return Err(INVALID);
        }
        entries.drain(..=contents_start);
        check_contents(&links, contents_start, body_start, &entries, capacity)?;
        // The original cover uses the first bookmarked page, not an unmarked
        // preface. Keep this inferred credit separate from the PDF's /Author.
        let name: String = author.split_whitespace().collect();
        let credit = match crate::credit(&name, "") {
            Some(name) => name,
            None => {
                let lines = super::Reader::new(pdf).lines(pages[entries[0].index])?;
                crate::printed_author(lines.iter().map(|s| (s.as_str(), 0))).unwrap_or_default()
            }
        };
        for entry in &mut entries {
            entry.index = entry.index.checked_sub(body_start).ok_or(INVALID)?;
        }
        // An unreadable slip can still be replaced. Only a full-page link and
        // a bounded, readable text layer can serve as evidence for retaining it.
        let cover_text =
            if contents_start == 1 && links[0][0].width == 550. && links[0][0].height == 778. {
                match super::Reader::new(pdf).runs(pages[0]) {
                    Ok(runs)
                        if !runs.is_empty()
                            && runs.iter().all(|r| r.vertical)
                            && runs.iter().map(|r| r.text.len()).sum::<usize>() <= 8192 =>
                    {
                        Some(runs.into_iter().map(|r| r.text).collect())
                    }
                    _ => None,
                }
            } else {
                None
            };
        Ok(Self {
            original: Arc::new(original),
            title,
            author,
            credit,
            cover_text,
            contents_start,
            body_start,
            outline: entries,
            links,
        })
    }

    pub fn original(&self) -> &[u8] {
        &self.original
    }

    /// Share the validated allocation with a native reader without copying it.
    pub fn snapshot(&self) -> Arc<Vec<u8>> {
        self.original.clone()
    }

    pub fn title(&self) -> &str {
        &self.title
    }

    pub fn author(&self) -> &str {
        &self.author
    }

    pub fn credit(&self) -> String {
        self.credit.clone()
    }

    /// Printed order, not inferred from the PDF metadata or the automatic slip.
    pub fn cover_text(&self) -> Option<&str> {
        self.cover_text.as_deref()
    }

    pub fn contents_start(&self) -> usize {
        self.contents_start
    }

    pub fn body_start(&self) -> usize {
        self.body_start
    }

    pub fn outline(&self) -> &[EditionBookmark] {
        &self.outline
    }

    pub fn links(&self) -> &[Vec<EditionLink>] {
        &self.links
    }
}

struct Targets<'a> {
    pdf: &'a Document,
    pages: HashMap<ObjectId, usize>,
    named: HashMap<&'a [u8], ObjectId>,
}

impl<'a> Targets<'a> {
    fn new(pdf: &'a Document, pages: &[ObjectId]) -> Result<Self> {
        let map: HashMap<_, _> = pages.iter().enumerate().map(|(i, &id)| (id, i)).collect();
        if map.len() != pages.len() {
            return Err(INVALID);
        }
        Ok(Self {
            pdf,
            pages: map,
            named: named_destinations(pdf)?,
        })
    }

    fn resolve(&self, value: &Object) -> Result<usize> {
        let id = match value {
            Object::Name(key) | Object::String(key, _) => self.named.get(key.as_slice()).copied(),
            Object::Array(items) => match items.as_slice() {
                [page, Object::Name(mode)] if mode == b"Fit" => Some(page.as_reference()?),
                [page, Object::Name(mode), x, y, zoom]
                    if mode == b"XYZ"
                        && [x, y, zoom].iter().all(|v| {
                            matches!(v, Object::Null) || v.as_float().is_ok_and(f32::is_finite)
                        }) =>
                {
                    Some(page.as_reference()?)
                }
                _ => None,
            },
            _ => None,
        };
        id.and_then(|id| self.pages.get(&id).copied())
            .ok_or(INVALID)
    }

    fn target(&self, item: &Dictionary) -> Result<usize> {
        if item.has(b"AA") {
            return Err(RESTRICTED);
        }
        let direct = optional(self.pdf, item, b"Dest")?
            .map(|d| self.resolve(d))
            .transpose()?;
        if let Some(action) = optional(self.pdf, item, b"A")? {
            let action = action.as_dict()?;
            if action.get(b"S")?.as_name()? != b"GoTo" || action.has(b"Next") {
                return Err(RESTRICTED);
            }
            let page = self.resolve(action.get_deref(b"D", self.pdf)?)?;
            if direct.is_some_and(|d| d != page) {
                return Err(INVALID);
            }
            return Ok(page);
        }
        direct.ok_or(INVALID)
    }

    fn outline(&self, mut manifest: Option<&mut Manifest>) -> Result<Vec<EditionBookmark>> {
        let root = self.pdf.catalog()?.get(b"Outlines")?.as_reference()?;
        let mut result = Vec::new();
        // Quartz omits /Parent. PDFKit can save copies of siblings under
        // /Prev and /Last. Only /First and /Next encode reading order.
        let child = |item: &Dictionary, key: &[u8]| item.get(key)?.as_reference();
        let first = child(self.pdf.get_dictionary(root)?, b"First")?;
        let mut stack = vec![(root, first, None, 1)];
        let mut seen = HashSet::from([root]);
        let mut bytes = 0;
        while let Some((parent, id, previous, level)) = stack.pop() {
            if level > 32 || result.len() >= MAX_BLOCKS {
                return Err(ImportError::TooLarge);
            }
            let item = self.pdf.get_dictionary(id)?;
            if !seen.insert(id)
                || item.has(b"First") != item.has(b"Last")
                || item.has(b"Prev") != previous.is_some()
            {
                return Err(INVALID);
            }
            let cloned = item.has(b"Parent") && child(item, b"Parent")? != parent;
            if cloned && !item.get_deref(b"Parent", self.pdf)?.as_dict()?.is_empty() {
                return Err(INVALID);
            }
            if let Some(prev) = previous {
                let back = child(item, b"Prev")?;
                if back != prev && (!cloned || self.pdf.get_dictionary(back)?.has(b"Title")) {
                    return Err(INVALID);
                }
            }
            let title = field(self.pdf, item, b"Title")?;
            if title.is_empty() || title.chars().any(char::is_control) {
                return Err(INVALID);
            }
            bytes += title.len();
            if bytes > MAX_TEXT {
                return Err(ImportError::TooLarge);
            }
            let index = self.target(item)?;
            let bookmark_only = match &mut manifest {
                Some(book) => book.bookmark(parent, id, item, result.len(), index)?,
                None => {
                    level > 1
                        && matches!(title.as_str(), "題序" | "段意" | "說明" | "集評" | "注釋")
                }
            };
            if item.has(b"Next") {
                stack.push((parent, child(item, b"Next")?, Some(id), level));
            } else {
                let last = child(self.pdf.get_dictionary(parent)?, b"Last")?;
                if last != id {
                    let copy = self.pdf.get_dictionary(last)?;
                    if !cloned
                        || field(self.pdf, copy, b"Title")? != title
                        || self.target(copy)? != index
                    {
                        return Err(INVALID);
                    }
                }
            }
            if item.has(b"First") {
                stack.push((id, child(item, b"First")?, None, level + 1));
            }
            result.push(EditionBookmark {
                level,
                title,
                index,
                bookmark_only,
            });
        }
        Ok(result)
    }

    fn page_links(
        &self,
        page: ObjectId,
        count: &mut usize,
        mut manifest: Option<&mut Manifest>,
    ) -> Result<Vec<EditionLink>> {
        let dict = self.pdf.get_dictionary(page)?;
        if dict.has(b"AA") || dict.has(b"UserUnit") {
            return Err(RESTRICTED);
        }
        self.check_page_box(dict)?;
        let content = dict.get_deref(b"Contents", self.pdf)?;
        if let Some(book) = &mut manifest {
            book.page(self.pdf, page, dict, content.as_stream()?)?;
        }
        match content {
            Object::Stream(s) if !s.content.is_empty() => {}
            Object::Array(items) if !items.is_empty() => {
                for value in items {
                    self.pdf.dereference(value)?.1.as_stream()?;
                }
            }
            _ => return Err(INVALID),
        }
        let Some(annots) = optional(self.pdf, dict, b"Annots")? else {
            return Ok(Vec::new());
        };
        let annots = annots.as_array()?;
        *count += annots.len();
        if *count > MAX_BLOCKS {
            return Err(ImportError::TooLarge);
        }
        let mut links = Vec::with_capacity(annots.len());
        for a in annots {
            let link = self.pdf.dereference(a)?.1.as_dict()?;
            if link.get(b"Subtype")?.as_name()? != b"Link" {
                return Err(RESTRICTED);
            }
            let [left, bottom, right, top] = rect(link.get_deref(b"Rect", self.pdf)?)?;
            if !(0. <= left
                && left < right
                && right <= 550.
                && 0. <= bottom
                && bottom < top
                && top <= 778.)
            {
                return Err(INVALID);
            }
            let target = self.target(link)?;
            if let Some(book) = &mut manifest {
                book.link(
                    self.pages[&page],
                    a.as_reference()?,
                    link,
                    [left, bottom, right, top],
                    target,
                )?;
            }
            links.push(EditionLink {
                x: left,
                y: 778. - top,
                width: right - left,
                height: top - bottom,
                target,
            });
        }
        Ok(links)
    }

    fn check_page_box(&self, mut page: &'a Dictionary) -> Result<()> {
        // PDFKit re-saves 550 × 778 leaves under a US Letter /Pages node.
        // Each attribute inherits only the nearest explicit value.
        let mut media = None;
        let mut crop = None;
        let mut rotation = None;
        for _ in 0..32 {
            if media.is_none() {
                media = optional(self.pdf, page, b"MediaBox")?
                    .map(rect)
                    .transpose()?;
            }
            if crop.is_none() {
                crop = optional(self.pdf, page, b"CropBox")?
                    .map(rect)
                    .transpose()?;
            }
            if rotation.is_none() {
                rotation = optional(self.pdf, page, b"Rotate")?
                    .map(Object::as_i64)
                    .transpose()?;
            }
            let Some(parent) = optional(self.pdf, page, b"Parent")? else {
                let size = [0., 0., 550., 778.];
                return (media == Some(size)
                    && crop.unwrap_or(size) == size
                    && rotation.unwrap_or(0) == 0)
                    .then_some(())
                    .ok_or(INVALID);
            };
            page = parent.as_dict()?;
        }
        Err(INVALID)
    }
}

fn rect(value: &Object) -> Result<[f32; 4]> {
    let [x, y, right, top] = value.as_array()?.as_slice() else {
        return Err(INVALID);
    };
    Ok([
        x.as_float()?,
        y.as_float()?,
        right.as_float()?,
        top.as_float()?,
    ])
}

#[cfg(test)]
mod tests {
    use super::*;

    #[test]
    fn overview_pairs_title_and_folio_and_checks_each_section_in_order() {
        let link = |column, y, height, target| EditionLink {
            x: 483. - 41. * column as f32,
            y,
            width: 40.,
            height,
            target,
        };
        let section = |target| (0..11).map(|i| link(i, 56., 666., target)).collect();
        let pages = vec![
            vec![
                link(2, 56., 666., 4),
                link(3, 586., 136., 5),
                link(1, 56., 530., 1),
                link(3, 56., 530., 2),
                link(1, 586., 136., 3),
            ],
            section(3),
            section(5),
        ];
        let mut entries: Vec<_> = (0..23)
            .map(|i| EditionBookmark {
                level: if matches!(i, 0 | 11 | 12) { 1 } else { 2 },
                index: match i {
                    0..=10 => 3,
                    11 => 4,
                    _ => 5,
                },
                title: format!("第{i}篇"),
                bookmark_only: false,
            })
            .collect();
        entries.insert(
            2,
            EditionBookmark {
                level: 3,
                index: 3,
                title: "注釋".into(),
                bookmark_only: true,
            },
        );
        check_contents(&pages, 0, 3, &entries, 11).unwrap();
        for (page, hit, wrong) in [(0, 2, 2), (0, 4, 4), (0, 0, 5), (1, 0, 5), (2, 9, 4)] {
            let mut bad = pages.clone();
            bad[page][hit].target = wrong;
            assert!(check_contents(&bad, 0, 3, &entries, 11).is_err());
        }
        let mut missing = pages;
        missing[0].pop();
        assert!(check_contents(&missing, 0, 3, &entries, 11).is_err());
    }
}
