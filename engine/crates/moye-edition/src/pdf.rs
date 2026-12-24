use lopdf::{dictionary, text_string, Document, Object, ObjectId};
use moye_export::{ExportControl, ExportError, ExportStage};
use moye_import::PdfEdition;
use std::collections::HashSet;
use std::fs::File;
use std::io::{BufWriter, Read, Seek, Write};

const INVALID: ExportError =
    ExportError::Invalid("墨叶成书的封面、目录或页目标无法保留，未保存成品。");

// Byte equality with the verified snapshot checks even objects outside the
// page tree, without building another copy of the PDF object graph.
pub(super) fn copy(
    source: &PdfEdition,
    mut file: &File,
    control: &ExportControl,
) -> Result<(), ExportError> {
    control.stage(ExportStage::Copy)?;
    let bytes = source.original();
    for chunk in bytes.chunks(1024 * 1024) {
        control.check()?;
        file.write_all(chunk)?;
    }
    let pages = source.links().len();
    control.written(pages, Some(pages))?;
    control.stage(ExportStage::Verify)?;
    if file.metadata()?.len() != bytes.len() as u64 {
        return Err(INVALID);
    }
    file.rewind()?;
    let mut buffer = [0; 64 * 1024];
    for chunk in bytes.chunks(buffer.len()) {
        control.check()?;
        let read = &mut buffer[..chunk.len()];
        file.read_exact(read)?;
        if read != chunk {
            return Err(INVALID);
        }
    }
    Ok(())
}

pub(super) fn write(
    source: &PdfEdition,
    mut file: &File,
    cover: Option<&[u8]>,
    control: &ExportControl,
) -> Result<(), ExportError> {
    control.stage(ExportStage::Rebind)?;
    let had_cover = source.contents_start() != 0;
    {
        let mut pdf = Document::load_mem(source.original()).map_err(|_| INVALID)?;
        control.check()?;
        let old_cover = rebind(&mut pdf, had_cover, cover).map_err(|_| INVALID)?;
        retain_reachable(&mut pdf, control)?;
        if old_cover.is_some_and(|id| pdf.objects.contains_key(&id)) {
            return Err(INVALID);
        }
        control.check()?;
        let mut output = BufWriter::new(file);
        pdf.save_to(&mut output)?;
        output.flush()?;
    }
    let before = source.contents_start();
    let after = usize::from(cover.is_some());
    let pages = source.links().len() - before + after;
    control.written(pages, Some(pages))?;
    control.stage(ExportStage::Verify)?;
    file.rewind()?;
    let saved = PdfEdition::read(file.try_clone()?).map_err(|_| INVALID)?;
    if saved.title() != source.title()
        || saved.author() != source.author()
        || saved.contents_start() != after
        || saved.body_start() - after != source.body_start() - before
        || saved.outline() != source.outline()
        || saved.links().len() - after != source.links().len() - before
    {
        return Err(INVALID);
    }
    for (old, new) in source.links()[before..].iter().zip(&saved.links()[after..]) {
        control.check()?;
        if !old
            .iter()
            .copied()
            .map(|mut link| {
                link.target = link.target - before + after;
                link
            })
            .eq(new.iter().copied())
        {
            return Err(INVALID);
        }
    }
    Ok(())
}

fn rebind(
    pdf: &mut Document,
    had_cover: bool,
    cover: Option<&[u8]>,
) -> lopdf::Result<Option<ObjectId>> {
    let mut pages = pdf.page_iter();
    let first = pages.next().ok_or(lopdf::Error::PageNumberNotFound(1))?;
    let contents = if had_cover {
        pages.next().ok_or(lopdf::Error::PageNumberNotFound(2))?
    } else {
        first
    };
    drop(pages);
    let parent = pdf.get_dictionary(first)?.get(b"Parent")?.as_reference()?;
    let new_page = if let Some(bytes) = cover {
        let mut leaf = Document::load_mem(bytes)?;
        leaf.renumber_objects_with(pdf.max_id + 1);
        let id = leaf
            .page_iter()
            .next()
            .ok_or(lopdf::Error::PageNumberNotFound(1))?;
        pdf.max_id = leaf.max_id;
        pdf.objects.extend(leaf.objects);
        let link = pdf.add_object(dictionary! {
            "Type" => "Annot", "Subtype" => "Link",
            "Rect" => vec![0.into(), 0.into(), 550.into(), 778.into()],
            "Border" => vec![0.into(), 0.into(), 0.into()],
            "Dest" => vec![contents.into(), "XYZ".into(), 0.into(), 778.into(), Object::Null],
        });
        let page = pdf.get_dictionary_mut(id)?;
        page.set("Parent", parent);
        page.set("Annots", vec![link.into()]);
        Some(id)
    } else {
        None
    };
    let change = i64::from(new_page.is_some()) - i64::from(had_cover);
    change_first_leaf(pdf, first, parent, had_cover, new_page, change)?;
    let root = pdf.catalog()?.get(b"Outlines")?.as_reference()?;
    let first_mark = pdf.get_dictionary(root)?.get(b"First")?.as_reference()?;
    let toc = if had_cover {
        pdf.get_dictionary(first_mark)?
            .get(b"Next")?
            .as_reference()?
    } else {
        first_mark
    };
    let head = if let Some(id) = new_page {
        pdf.add_object(dictionary! {
            "Title" => text_string("封面"), "Next" => toc,
            "Dest" => vec![id.into(), "Fit".into()]
        })
    } else {
        toc
    };
    pdf.get_dictionary_mut(root)?.set("First", head);
    repair_outline(pdf, root)?;
    if pdf.catalog()?.has(b"MoyeEdition") {
        let edition = pdf.catalog_mut()?.get_mut(b"MoyeEdition")?.as_dict_mut()?;
        if let Some(id) = new_page {
            edition.set("Cover", id);
        } else {
            edition.remove(b"Cover");
        }
    }
    Ok(had_cover.then_some(first))
}

// Restore reverse links from the validated forward tree (depth <= 32).
// PDFKit can save disconnected copies in /Last and empty parents in /Prev.
fn repair_outline(pdf: &mut Document, parent: ObjectId) -> lopdf::Result<i64> {
    let mut id = pdf.get_dictionary(parent)?.get(b"First")?.as_reference()?;
    let mut previous = None;
    let mut visible = 0;
    loop {
        let item = pdf.get_dictionary_mut(id)?;
        item.set("Parent", parent);
        if let Some(prev) = previous {
            item.set("Prev", prev);
        } else {
            item.remove(b"Prev");
        }
        let next = item
            .get(b"Next")
            .ok()
            .map(Object::as_reference)
            .transpose()?;
        visible += 1;
        if item.has(b"First") {
            visible += repair_outline(pdf, id)?;
        }
        let Some(next) = next else { break };
        previous = Some(id);
        id = next;
    }
    let node = pdf.get_dictionary_mut(parent)?;
    let closed = node.has(b"Title")
        && node
            .get(b"Count")
            .ok()
            .map(Object::as_i64)
            .transpose()?
            .is_some_and(|count| count < 0);
    node.set("Last", id);
    node.set("Count", if closed { -visible } else { visible });
    Ok(if closed { 0 } else { visible })
}

// Quartz uses multiple /Pages levels for long books. Change only the first
// branch and its ancestor counts so inherited resources and page IDs survive.
fn change_first_leaf(
    pdf: &mut Document,
    mut child: ObjectId,
    mut parent: ObjectId,
    remove: bool,
    insert: Option<ObjectId>,
    change: i64,
) -> lopdf::Result<()> {
    let mut splice = true;
    loop {
        let node = pdf.get_dictionary(parent)?;
        let count = node.get(b"Count")?.as_i64()? + change;
        let mut kids = node.get_deref(b"Kids", pdf)?.as_array()?.clone();
        if kids.first().map(Object::as_reference).transpose()? != Some(child) {
            return Err(lopdf::Error::PageNumberNotFound(1));
        }
        let node = pdf.get_dictionary_mut(parent)?;
        if splice {
            kids.splice(..usize::from(remove), insert.map(Object::from));
            node.set("Kids", kids);
        }
        node.set("Count", count);
        if change == 0 || !node.has(b"Parent") {
            return Ok(());
        }
        splice = count == 0;
        child = parent;
        parent = node.get(b"Parent")?.as_reference()?;
    }
}

// Do not leave the old inscription or duplicate subset fonts in the new
// file. lopdf's Vec-based prune scans all preceding references per object.
fn retain_reachable(pdf: &mut Document, control: &ExportControl) -> Result<(), ExportError> {
    let mut seen = HashSet::new();
    let mut pending = pdf.trailer.iter().map(|(_, o)| o).collect::<Vec<_>>();
    while let Some(object) = pending.pop() {
        match object {
            Object::Reference(id) if seen.insert(*id) => {
                if seen.len() % 1024 == 0 {
                    control.check()?;
                }
                pending.push(pdf.objects.get(id).ok_or(INVALID)?);
            }
            Object::Array(values) => pending.extend(values),
            Object::Dictionary(dict) => pending.extend(dict.iter().map(|(_, o)| o)),
            Object::Stream(stream) => pending.extend(stream.dict.iter().map(|(_, o)| o)),
            _ => {}
        }
    }
    pdf.objects.retain(|id, _| seen.contains(id));
    // lopdf writes /Size from max_id. A replacement cover can own the last IDs.
    pdf.max_id = pdf.objects.keys().next_back().ok_or(INVALID)?.0;
    Ok(())
}
