//! InkLeaf 1.0 alone wrote rotated runs in source order. The fixed grid,
//! linked contents pages and matching bookmarks are required evidence.
use super::{trim, Book, Heading, ImportError, ObjectId, Reader, Result};
use moye_model::Block;

const UNKNOWN: ImportError =
    ImportError::Invalid("无法可靠还原墨叶 1.0 PDF 的目录、栏位或文字，请使用原始文档。");

fn is_index(reader: &Reader<'_>, page: ObjectId) -> Result<bool> {
    for link in reader.pdf.get_page_annotations(page)? {
        if link.get(b"Subtype").and_then(|k| k.as_name()).ok() != Some(b"Link") {
            continue;
        }
        let rect = link.get_deref(b"Rect", reader.pdf)?.as_array()?;
        if let [left, bottom, _, top] = rect.as_slice() {
            if left.as_float()? > 72. && top.as_float()? - bottom.as_float()? > 650. {
                return Ok(true);
            }
        }
    }
    Ok(false)
}

struct Lane {
    column: i32,
    top: f32,
    bottom: f32,
    text: String,
}

fn lanes(reader: &mut Reader<'_>, page: ObjectId) -> Result<Vec<Lane>> {
    let mut lanes: Vec<Lane> = Vec::new();
    for run in reader.runs(page)? {
        if (run.x - 49.75).abs() < 1. {
            continue;
        }
        let y = 778. - run.y;
        let column = ((503. - run.x) / 41.).round() as i32;
        if !run.vertical
            || !(0..=10).contains(&column)
            || !(80.0..=515.).contains(&run.x)
            || !(0.0..778.).contains(&y)
            || run.size <= 0.
            || run.size > 40.
        {
            return Err(UNKNOWN);
        }
        if lanes.last().is_none_or(|lane| lane.column != column) {
            lanes.push(Lane {
                column,
                top: y,
                bottom: y,
                text: String::new(),
            });
        }
        let lane = lanes.last_mut().ok_or(UNKNOWN)?;
        let width: f32 = run
            .text
            .chars()
            .map(|c| match c {
                '，' | '。' | '、' => 320. / 1024.,
                c if "【】（）()《》〈〉「」『』“”‘’〔〕〖〗：,.:;·．".contains(c) => {
                    730. / 1024.
                }
                _ => 1.,
            })
            .sum();
        lane.bottom = lane.bottom.max(y + width * 1.035 * run.size);
        lane.text.push_str(&run.text);
    }
    if lanes.is_empty() {
        return Err(UNKNOWN);
    }
    Ok(lanes)
}

pub(super) fn read(
    book: &mut Book,
    reader: &mut Reader<'_>,
    pages: &[ObjectId],
    marks: &[Vec<Heading>],
) -> Result<()> {
    if !matches!(marks[0].first(), Some((title, 1)) if title == "目錄") {
        return Err(UNKNOWN);
    }
    let first_mark = (1..pages.len())
        .find(|&i| !marks[i].is_empty())
        .ok_or(UNKNOWN)?;
    let mut first = 0;
    while first < first_mark && is_index(reader, pages[first])? {
        first += 1;
    }
    if first == 0 {
        return Err(UNKNOWN);
    }
    let mut bottom = 0.;
    let mut matched = 0;
    let mut missed = 0;
    for i in first..pages.len() {
        let columns = lanes(reader, pages[i])?;
        let mut headings = &marks[i][..];
        let mut j = 0;
        while let Some(lane) = columns.get(j) {
            if let Some((title, level)) = headings.first() {
                let mut candidate = trim(&lane.text).to_owned();
                let mut end = j + 1;
                while end < columns.len()
                    && candidate.len() < title.len()
                    && title.starts_with(&candidate)
                {
                    candidate.push_str(trim(&columns[end].text));
                    end += 1;
                }
                if candidate == *title {
                    book.count_text(title)?;
                    book.push(Block::heading((*level).min(6), title))?;
                    headings = &headings[1..];
                    matched += 1;
                    bottom = 0.;
                    j = end;
                    continue;
                }
            }
            let text = &lane.text;
            let new_line = lane.top >= 90.
                || (bottom < 645.
                    && !text.starts_with(['（', '(', '，', '。', '！', '？', '；', '”', ']']));
            book.count_text(text)?;
            if let Some(prev) = book
                .document
                .blocks
                .last_mut()
                .filter(|p| p.level == 0 && !new_line)
            {
                prev.text.push_str(text);
            } else {
                book.push(Block::paragraph(text))?;
            }
            bottom = lane.bottom;
            j += 1;
        }
        missed += headings.len();
    }
    if matched == 0 {
        return Err(UNKNOWN);
    }
    if missed > 0 {
        book.warn(&format!("有 {missed} 个书签未与正文标题对齐，已保留原文。"));
    }
    book.warn("已按墨叶 1.0 的原栏序还原文字，请核对换行与书签位置。");
    Ok(())
}
