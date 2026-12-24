use crate::archive::{attr, check_length, parse, text, Archive};
use crate::{trim, Book, ImportError, Result, Unit, MAX_TEXT};
use quick_xml::events::{BytesStart, Event};
use quick_xml::{Reader, XmlVersion};
use std::collections::HashMap;
use std::io::BufReader;

type Styles = HashMap<String, (Option<u8>, Option<String>)>;
type Notes = HashMap<String, String>;

fn outline(value: &str) -> Option<u8> {
    match value.parse().ok()? {
        n @ 0..=8 => Some(n + 1),
        9 => Some(0),
        _ => None,
    }
}

fn heading(name: &str) -> Option<u8> {
    let name = name.replace(' ', "").to_ascii_lowercase();
    for prefix in ["heading", "title", "标题", "標題"] {
        if let Some(n) = name.strip_prefix(prefix) {
            return if n.is_empty() {
                Some(1)
            } else {
                n.parse().ok().filter(|n| (1..=9).contains(n))
            };
        }
    }
    None
}

fn styles(archive: &mut Archive) -> Result<Styles> {
    let mut styles = Styles::new();
    let path = "word/styles.xml";
    if archive.contains(path) {
        let data = archive.read(path)?;
        for style in parse(&data)?
            .descendants()
            .filter(|n| n.tag_name().name() == "style")
        {
            let Some(id) = attr(style, "styleId") else {
                continue;
            };
            let child = |key| {
                style
                    .children()
                    .find(|n| n.tag_name().name() == key)
                    .and_then(|n| attr(n, "val"))
            };
            let level = style
                .children()
                .find(|n| n.tag_name().name() == "pPr")
                .and_then(|p| p.children().find(|n| n.tag_name().name() == "outlineLvl"))
                .and_then(|n| attr(n, "val"))
                .and_then(outline)
                .or_else(|| child("name").and_then(heading))
                .or_else(|| heading(id));
            styles.insert(id.to_owned(), (level, child("basedOn").map(str::to_owned)));
        }
    }
    Ok(styles)
}

fn style_level<'a>(mut id: &'a str, styles: &'a Styles) -> Result<u8> {
    for _ in 0..64 {
        match styles.get(id) {
            Some((Some(level), _)) => return Ok(*level),
            Some((None, Some(parent))) => id = parent,
            _ => return Ok(heading(id).unwrap_or(0)),
        }
    }
    Err(ImportError::Invalid("Word 段落样式引用循环或层级过深"))
}

fn notes(archive: &mut Archive, kind: &str) -> Result<Notes> {
    let mut notes = Notes::new();
    let path = format!("word/{kind}s.xml");
    if archive.contains(&path) {
        let data = archive.read(&path)?;
        for note in parse(&data)?
            .descendants()
            .filter(|n| n.tag_name().name() == kind)
        {
            let Some(id) = attr(note, "id") else { continue };
            let content: String = note
                .descendants()
                .filter(|n| n.tag_name().name() == "t")
                .filter_map(|n| n.text())
                .collect();
            if !trim(&content).is_empty() {
                notes.insert(id.to_owned(), content);
            }
        }
    }
    Ok(notes)
}

fn optional_value(tag: &BytesStart<'_>, name: &[u8]) -> Result<Option<String>> {
    for a in tag.attributes() {
        let a = a.map_err(quick_xml::Error::from)?;
        if a.key.local_name().as_ref() == name {
            return Ok(Some(
                a.normalized_value(XmlVersion::Implicit1_0)?.into_owned(),
            ));
        }
    }
    Ok(None)
}

fn value(tag: &BytesStart<'_>, name: &[u8]) -> Result<String> {
    optional_value(tag, name)?.ok_or(ImportError::Invalid("Word 段落属性或注释编号缺失"))
}

pub(super) fn read(book: &mut Book, mut archive: Archive) -> Result<()> {
    if archive.contains("docProps/core.xml") {
        let core = archive.read("docProps/core.xml")?;
        for n in parse(&core)?
            .root_element()
            .children()
            .filter(|n| n.is_element())
        {
            let value = text(n);
            match n.tag_name().name() {
                "title" if !trim(&value).is_empty() => book.document.title = trim(&value).into(),
                "creator" => book.document.author = trim(&value).into(),
                _ => {}
            }
        }
    }
    let styles = styles(&mut archive)?;
    let footnotes = notes(&mut archive, "footnote")?;
    let endnotes = notes(&mut archive, "endnote")?;

    // The main part can contain millions of short runs. Keep one paragraph
    // and parse events instead of building a tree of all the runs.
    let mut reader = Reader::from_reader(BufReader::new(archive.open("word/document.xml")?));
    reader.config_mut().expand_empty_elements = true;
    let mut buffer = Vec::new();
    let mut depth = 0usize;
    let mut ignored = None;
    let mut seen_body = false;
    let mut body = false;
    let mut paragraph = false;
    let mut properties = None;
    let mut in_text = false;
    let mut line = String::new();
    let mut style = 0;
    let mut explicit = None;
    let mut missing = 0;
    loop {
        buffer.clear();
        match reader.read_event_into(&mut buffer)? {
            Event::Start(tag) => {
                depth += 1;
                if depth > 128 {
                    return Err(ImportError::TooLarge);
                }
                if ignored.is_some() {
                    continue;
                }
                let name = tag.local_name();
                match name.as_ref() {
                    b"document" if depth == 1 && !seen_body => {}
                    _ if depth == 1 => return Err(ImportError::Invalid("Word 文档根元素无效")),
                    b"body" if depth == 2 && !seen_body => {
                        body = true;
                        seen_body = true;
                    }
                    _ if !body => {}
                    b"del" | b"moveFrom" | b"pPrChange" | b"rPrChange" => ignored = Some(depth),
                    b"drawing" | b"pict" | b"object" => {
                        book.image();
                        ignored = Some(depth);
                    }
                    b"p" => {
                        if paragraph {
                            return Err(ImportError::Invalid("Word 段落嵌套无效"));
                        }
                        paragraph = true;
                        style = 0;
                        explicit = None;
                        line.clear();
                    }
                    _ if !paragraph => {}
                    b"pPr" => properties = Some(depth),
                    b"pageBreakBefore" if properties == Some(depth - 1) => {
                        if matches!(
                            optional_value(&tag, b"val")?.as_deref(),
                            None | Some("true" | "on" | "1")
                        ) {
                            book.end_unit(Unit::Page);
                        }
                    }
                    b"pStyle" => style = style_level(&value(&tag, b"val")?, &styles)?,
                    b"outlineLvl" => explicit = outline(&value(&tag, b"val")?),
                    b"t" => in_text = true,
                    b"tab" => line.push(' '),
                    b"cr" => line.push('\n'),
                    b"br" => line.push(
                        if optional_value(&tag, b"type")?.as_deref() == Some("page") {
                            '\u{c}'
                        } else {
                            '\n'
                        },
                    ),
                    b"noBreakHyphen" => line.push('\u{2011}'),
                    b"footnoteReference" | b"endnoteReference" => {
                        let notes = if name.as_ref() == b"footnoteReference" {
                            &footnotes
                        } else {
                            &endnotes
                        };
                        if let Some(note) = notes.get(&value(&tag, b"id")?) {
                            if line.len() + note.len() > MAX_TEXT {
                                return Err(ImportError::TooLarge);
                            }
                            line.push('【');
                            line.push_str(note);
                            line.push('】');
                        } else {
                            missing += 1;
                        }
                    }
                    _ => {}
                }
            }
            Event::End(tag) => {
                if ignored == Some(depth) {
                    ignored = None;
                } else if ignored.is_none() {
                    match tag.local_name().as_ref() {
                        b"p" if paragraph => {
                            book.paged_text(&line, explicit.unwrap_or(style), Unit::Page)?;
                            paragraph = false;
                        }
                        b"pPr" => properties = None,
                        b"t" => in_text = false,
                        b"body" => body = false,
                        _ => {}
                    }
                }
                depth -= 1;
            }
            Event::Text(s) if in_text => {
                line.push_str(&s.decode().map_err(quick_xml::Error::from)?)
            }
            Event::CData(s) if in_text => {
                line.push_str(&s.decode().map_err(quick_xml::Error::from)?)
            }
            Event::GeneralRef(entity) if in_text => {
                if let Some(c) = entity.resolve_char_ref()? {
                    line.push(c);
                } else {
                    let name = entity.decode().map_err(quick_xml::Error::from)?;
                    line.push_str(
                        quick_xml::escape::resolve_xml_entity(&name)
                            .ok_or(ImportError::Invalid("Word 正文含有未知 XML 实体"))?,
                    );
                }
            }
            Event::DocType(_) => return Err(ImportError::Invalid("Word 正文不支持 DTD")),
            Event::Eof => break,
            _ => {}
        }
    }
    check_length(reader.get_ref().get_ref())?;
    if depth != 0 || !seen_body {
        return Err(ImportError::Invalid("Word 正文缺失或不完整"));
    }
    if missing > 0 {
        book.warn(&format!("有 {missing} 条脚注或尾注无法定位。"));
    }
    book.end_unit(Unit::Page);
    Ok(())
}
