mod notes;

use crate::archive::{attr, parse, text, Archive};
use crate::{contents, copyright, is_contents_title, trim, Book, ImportError, Result, Unit};
use flate2::Crc;
use moye_model::{Block, BlockKind};
use percent_encoding::percent_decode_str;
use roxmltree::{Node, NodeId};
use std::collections::{HashMap, HashSet};
use std::ops::Range;
use unicode_normalization::UnicodeNormalization;

fn decode(s: &str) -> Result<String> {
    let path = percent_decode_str(s)
        .decode_utf8()
        .map_err(|_| ImportError::Invalid("EPUB 资源路径编码错误"))?;
    if path.len() > 4096 {
        return Err(ImportError::TooLarge);
    }
    Ok(path.nfc().collect())
}

// Resolve OCF URLs as member names only, never as host file paths or URLs.
fn resolve(base: &str, href: &str) -> Result<(String, String)> {
    let (file, fragment) = href.split_once('#').unwrap_or((href, ""));
    let file = decode(file.split('?').next().unwrap_or_default())?;
    let fragment = decode(fragment)?;
    if file.is_empty() {
        return Ok((base.to_owned(), fragment));
    }
    let bad_path = ImportError::Invalid("EPUB 资源引用不是书内路径");
    if file.starts_with("//") || file.contains([':', '\\', '\0']) {
        return Err(bad_path);
    }
    let mut parts = Vec::new();
    if !file.starts_with('/') {
        if let Some((dir, _)) = base.rsplit_once('/') {
            parts.extend(dir.split('/'));
        }
    }
    for part in file.split('/') {
        match part {
            "" | "." => {}
            ".." if parts.pop().is_none() => return Err(bad_path),
            ".." => {}
            name => parts.push(name),
        }
    }
    Ok((parts.join("/"), fragment))
}

fn has(n: Node<'_, '_>, key: &str, value: &str) -> bool {
    attr(n, key).is_some_and(|s| s.split_whitespace().any(|part| part == value))
}

fn is_toc(n: Node<'_, '_>) -> bool {
    has(n, "type", "toc") || has(n, "role", "doc-toc")
}

fn is_copyright(n: Node<'_, '_>) -> bool {
    has(n, "type", "copyright-page") || has(n, "role", "doc-copyright")
}

struct Heading {
    title: String,
    level: u8,
}

type Targets = HashMap<String, Heading>;
type Navigation = HashMap<String, Targets>;

fn navigation(archive: &mut Archive, path: &str, ncx: bool, toc: &mut Navigation) -> Result<()> {
    let raw = archive.read(path)?;
    let doc = parse(&raw)?;
    let (root, item, ancestor) = if ncx {
        (doc.root_element(), "navPoint", "navPoint")
    } else {
        let mut navs = doc.descendants().filter(|n| n.tag_name().name() == "nav");
        let nav = navs
            .clone()
            .find(|n| is_toc(*n))
            .or_else(|| navs.next())
            .ok_or(ImportError::Invalid("EPUB 导航文件缺少目录"))?;
        (nav, "a", "li")
    };
    for n in root.descendants().filter(|n| n.tag_name().name() == item) {
        let (href, label) = if ncx {
            let link = n.children().find(|c| c.tag_name().name() == "content");
            let label = n.children().find(|c| c.tag_name().name() == "navLabel");
            (link.and_then(|c| attr(c, "src")), label)
        } else {
            (attr(n, "href"), Some(n))
        };
        let (Some(href), Some(label)) = (href, label) else {
            continue;
        };
        let title = text(label);
        if trim(&title).is_empty() {
            continue;
        }
        let (file, fragment) = resolve(path, href)?;
        let level = n
            .ancestors()
            .take(128)
            .filter(|a| a.tag_name().name() == ancestor)
            .count()
            .max(1);
        toc.entry(file).or_default().insert(
            fragment,
            Heading {
                title: trim(&title).to_owned(),
                level: level as u8,
            },
        );
    }
    Ok(())
}

struct Package {
    spine: Vec<String>,
    nav: Option<String>,
    ncx: Option<String>,
    guide: HashSet<String>,
    s2t: Option<(Crc, u32)>,
}

const SVG: &str = "http://www.w3.org/2000/svg";
const OPF: &str = "http://www.idpf.org/2007/opf";
const INVALID_S2T: &str = "简转繁标记与书稿不符，按普通文字稿处理。若已转换，请关闭简转繁。";

fn s2t_marker(book: &mut Book, metadata: Node<'_, '_>, opf: &str) -> Option<(Crc, u32)> {
    let mut markers = metadata.children().filter(|n| {
        n.tag_name().name() == "meta" && n.attribute("property") == Some("moye:conversion")
    });
    let marker = markers.next()?;
    let root = metadata.document().root_element();
    let fixed = metadata.children().any(|n| {
        n.has_tag_name((OPF, "meta"))
            && n.attribute("property") == Some("rendition:layout")
            && n.text() == Some("pre-paginated")
    });
    let valid = fixed
        && root.has_tag_name((OPF, "package"))
        && root.attribute("version") == Some("3.0")
        && root.attribute("prefix") == Some("moye: https://github.com/xulianghhu/Moye#")
        && marker.has_tag_name((OPF, "meta"))
        && marker.attributes().len() == 1
        && marker.children().count() == 1
        && markers.next().is_none()
        && metadata.last_element_child() == Some(marker);
    let Some(expected) = marker
        .text()
        .and_then(|s| s.strip_prefix("s2t-v1:"))
        .filter(|s| valid && s.len() == 8 && s.bytes().all(|b| b.is_ascii_hexdigit()))
        .and_then(|s| u32::from_str_radix(s, 16).ok())
    else {
        book.warn(INVALID_S2T);
        return None;
    };
    let mut check = Crc::new();
    check.update(&opf.as_bytes()[..marker.range().start]);
    Some((check, expected))
}

fn package(book: &mut Book, archive: &mut Archive) -> Result<Package> {
    let container = archive.read("META-INF/container.xml")?;
    let container = parse(&container)?;
    let path = container
        .descendants()
        .find(|n| n.tag_name().name() == "rootfile")
        .and_then(|n| attr(n, "full-path"))
        .ok_or(ImportError::Invalid("EPUB 缺少 OPF 入口"))?;
    let (path, _) = resolve("", path)?;
    let opf = archive.read(&path)?;
    let doc = parse(&opf)?;
    let root = doc.root_element();
    if root.tag_name().name() != "package" {
        return Err(ImportError::Invalid("EPUB 包文件无效"));
    }
    let child = |name| root.children().find(|n| n.tag_name().name() == name);
    let mut s2t = None;
    if let Some(metadata) = child("metadata") {
        s2t = s2t_marker(book, metadata, &opf);
        if let Some(title) = metadata.children().find(|n| n.tag_name().name() == "title") {
            let title = text(title);
            if !trim(&title).is_empty() {
                book.document.title = trim(&title).to_owned();
            }
        }
        for creator in metadata
            .children()
            .filter(|n| n.tag_name().name() == "creator")
        {
            if attr(creator, "role").is_none_or(|role| role == "aut") {
                let name = text(creator);
                if !trim(&name).is_empty() {
                    if !book.document.author.is_empty() {
                        book.document.author.push('、');
                    }
                    book.document.author.push_str(trim(&name));
                }
            }
        }
    }
    let mut items = HashMap::new();
    let mut nav = None;
    let mut ncx = None;
    let manifest = child("manifest").ok_or(ImportError::Invalid("EPUB 缺少资源清单"))?;
    for item in manifest
        .children()
        .filter(|n| n.tag_name().name() == "item")
    {
        let (Some(id), Some(href)) = (attr(item, "id"), attr(item, "href")) else {
            return Err(ImportError::Invalid("EPUB 资源清单缺少编号或路径"));
        };
        if items.insert(id, href).is_some() {
            return Err(ImportError::Invalid("EPUB 资源编号重复"));
        }
        if has(item, "properties", "nav") {
            nav = Some(resolve(&path, href)?.0);
        }
        if attr(item, "media-type") == Some("application/x-dtbncx+xml") {
            ncx = Some(resolve(&path, href)?.0);
        }
    }
    let mut spine = Vec::new();
    let order = child("spine").ok_or(ImportError::Invalid("EPUB 没有阅读顺序"))?;
    for item in order
        .children()
        .filter(|n| n.tag_name().name() == "itemref")
    {
        let href = attr(item, "idref")
            .and_then(|id| items.get(id))
            .ok_or(ImportError::Invalid("EPUB 阅读顺序指向不存在的章节"))?;
        if spine.len() >= 50_000 {
            return Err(ImportError::TooLarge);
        }
        spine.push(resolve(&path, href)?.0);
    }
    if spine.is_empty() {
        return Err(ImportError::Invalid("EPUB 没有阅读顺序"));
    }
    if archive.contains("META-INF/encryption.xml") {
        let data = archive.read("META-INF/encryption.xml")?;
        let chapters: HashSet<_> = spine.iter().map(String::as_str).collect();
        for n in parse(&data)?
            .descendants()
            .filter(|n| n.tag_name().name() == "CipherReference")
        {
            let uri = attr(n, "URI").ok_or(ImportError::Invalid("EPUB 加密清单不完整"))?;
            if chapters.contains(resolve("", uri)?.0.as_str()) {
                return Err(ImportError::Invalid("EPUB 正文已加密，无法导入"));
            }
        }
    }
    let mut guide = HashSet::new();
    if let Some(element) = child("guide") {
        for link in element.children().filter(|n| has(*n, "type", "toc")) {
            if let Some(href) = attr(link, "href") {
                guide.insert(resolve(&path, href)?.0);
            }
        }
    }
    Ok(Package {
        spine,
        nav,
        ncx,
        guide,
        s2t,
    })
}

// A nested <li> may contain its own whole-line link followed by a sublist.
// Skip only the link, never the enclosing list or any surrounding prose.
fn whole_link<'a, 'input>(row: Node<'a, 'input>) -> Option<Node<'a, 'input>> {
    let mut parts = row.children().filter(|n| {
        (n.is_element() && !matches!(n.tag_name().name(), "ul" | "ol"))
            || (n.is_text() && !trim(n.text().unwrap_or_default()).is_empty())
    });
    let first = parts.next()?;
    if parts.next().is_some() {
        return None;
    }
    first
        .descendants()
        .find(|n| n.tag_name().name() == "a")
        .filter(|a| *a == first || trim(&text(first)) == trim(&text(*a)))
}

fn unit(node: Node<'_, '_>, labelled: bool) -> Unit {
    // A link to an imprint is not the imprint itself. A fixed-layout SVG
    // can also contain only a continuation of a block on a different page.
    if node
        .first_element_child()
        .is_some_and(|n| n.tag_name().name() == "svg")
        || whole_link(node).is_some()
    {
        Unit::Uncertain
    } else if labelled {
        Unit::CopyrightPage
    } else {
        Unit::Page
    }
}

fn looks_like_prose(s: &str) -> bool {
    s.contains(['。', '！', '？', '；']) || s.chars().nth(48).is_some()
}

// A dedicated list can contain titles as long as prose. Require independent
// navigation for every row; never relax the prose guard on a mixed page.
fn verified_list<'a, 'input: 'a>(
    body: Node<'a, 'input>,
    rows: impl Iterator<Item = Node<'a, 'input>>,
    mut skip: HashSet<NodeId>,
    path: &str,
    spine: &HashMap<&str, usize>,
    toc: &Navigation,
) -> Option<HashSet<NodeId>> {
    let mut seen = HashSet::new();
    for row in rows {
        let link = whole_link(row)?;
        let (file, fragment) = resolve(path, attr(link, "href")?).ok()?;
        if file == path || !spine.contains_key(file.as_str()) {
            return None;
        }
        let targets = toc.get(&file)?;
        // NCX may name the entire chapter while the printed list names its
        // opening anchor. Reuse that entry, including its original depth.
        let (key, heading) = targets
            .get_key_value(&fragment)
            .or_else(|| targets.get_key_value(""))?;
        if trim(&text(link)) != heading.title || !seen.insert((file, key)) {
            return None;
        }
        skip.insert(link.id());
    }
    let pure = seen.len() >= 2
        && body.descendants().filter(|n| n.is_text()).all(|n| {
            trim(n.text().unwrap_or_default()).is_empty()
                || n.ancestors().take(97).any(|p| skip.contains(&p.id()))
        });
    pure.then_some(skip)
}

fn linked_contents(
    body: Node<'_, '_>,
    path: &str,
    spine: &HashMap<&str, usize>,
    guide: bool,
    toc: &mut Navigation,
    book_title: &str,
) -> HashSet<NodeId> {
    if body
        .first_element_child()
        .is_some_and(|n| n.tag_name().name() == "svg")
        || body
            .descendants()
            .any(|n| n.tag_name().name() == "nav" && is_toc(n))
    {
        return HashSet::new();
    }
    let rows = body.descendants().filter(|n| match n.tag_name().name() {
        "p" | "li" | "dt" | "dd" | "h1" | "h2" | "h3" | "h4" | "h5" | "h6" => true,
        "div" => !n
            .children()
            .any(|c| matches!(c.tag_name().name(), "div" | "ul" | "ol" | "p" | "section")),
        _ => false,
    });
    let captioned = |s: &str| is_contents_title(s, book_title);
    let caption = rows.clone().take(4).position(|row| captioned(&text(row)));
    let named = guide
        || is_toc(body)
        || toc
            .get(path)
            .and_then(|t| t.get(""))
            .is_some_and(|h| captioned(&h.title));
    if caption.is_none() && !named {
        return HashSet::new();
    }
    let mut rows = rows.skip(caption.unwrap_or(0)).peekable();
    let mut skip = HashSet::new();
    while let Some(row) = rows.next_if(|n| captioned(&text(*n))) {
        skip.insert(row.id());
    }
    if let Some(verified) = verified_list(body, rows.clone(), skip.clone(), path, spine, toc) {
        if let Some(targets) = toc.get_mut(path) {
            targets.retain(|key, heading| !key.is_empty() || !captioned(&heading.title));
        }
        return verified;
    }
    let mut anchors = None;
    let mut links = Vec::new();
    let mut level = 1;
    while let Some(row) = rows.peek() {
        let Some(link) = whole_link(*row) else {
            if caption.is_some() && contents::volume(trim(&text(*row))) {
                level = 2;
                rows.next();
                continue;
            }
            break;
        };
        let Some(href) = attr(link, "href") else {
            break;
        };
        let Ok((file, fragment)) = resolve(path, href) else {
            break;
        };
        let label = text(link);
        let title = trim(&label);
        if !spine.contains_key(file.as_str())
            || title.is_empty()
            || looks_like_prose(title)
            || title.ends_with(['.', '!', '?', ';'])
        {
            break;
        }
        if file == path {
            let ids = anchors.get_or_insert_with(|| {
                body.descendants()
                    .filter_map(|n| attr(n, "id").or_else(|| attr(n, "name")))
                    .collect::<HashSet<_>>()
            });
            if fragment.is_empty() || !ids.contains(fragment.as_str()) {
                break;
            }
        }
        links.push(((file, fragment), label, link.id(), level));
        rows.next();
    }
    // A new label for a listed address may be a cross-reference. Leave it
    // and everything after it in the text, not in the inferred navigation.
    let mut listed = HashMap::new();
    let mut count = 0;
    for (target, label, link, _) in &links {
        let title = trim(label);
        if listed.insert(target, title).is_some_and(|old| old != title) {
            break;
        }
        skip.insert(*link);
        count += 1;
    }
    if listed.len() < 2 || (caption.is_none() && (count < links.len() || rows.peek().is_some())) {
        return HashSet::new();
    }
    if let Some(targets) = toc.get_mut(path) {
        targets.retain(|key, heading| !key.is_empty() || !captioned(&heading.title));
    }
    // Preserve the unlinked volume headings and their rows together until
    // the complete ordered list can be checked against the assembled book.
    if links.iter().take(count).any(|link| link.3 == 2) {
        skip.clear();
    }
    for ((file, fragment), label, _, level) in links.into_iter().take(count) {
        let targets = toc.entry(file).or_default();
        targets.entry(fragment).or_insert_with(|| Heading {
            title: trim(&label).into(),
            level,
        });
    }
    skip
}

fn fixed_position_bytes(letter: Node<'_, '_>) -> usize {
    if letter.tag_name().namespace() != Some(SVG) {
        return 0;
    }
    let Some(attr) = letter.attribute_node("transform") else {
        return 0;
    };
    let Some((x, y)) = attr
        .value()
        .strip_prefix("translate(")
        .and_then(|v| {
            v.strip_suffix(") rotate(90)")
                .or_else(|| v.strip_suffix(") rotate(0)"))
        })
        .and_then(|xy| xy.split_once(' '))
    else {
        return 0;
    };
    if [x, y]
        .iter()
        .all(|n| n.parse::<f32>().is_ok_and(f32::is_finite))
    {
        attr.range().len().min(64)
    } else {
        0
    }
}

fn next_content<'a, 'input>(node: Node<'a, 'input>) -> Option<Node<'a, 'input>> {
    node.next_siblings()
        .skip(1)
        .find(|n| n.is_element() || (n.is_text() && !trim(n.text().unwrap_or_default()).is_empty()))
}

fn heading_size(heading: Node<'_, '_>) -> Option<f32> {
    // Compare explicit absolute sizes only, not class names or inherited CSS.
    let span = heading
        .first_element_child()
        .filter(|n| n.has_tag_name("span") && next_content(*n).is_none());
    let style = span
        .and_then(|n| attr(n, "style"))
        .or_else(|| attr(heading, "style"))?;
    let value = style
        .split(';')
        .filter_map(|s| s.split_once(':'))
        .find(|(key, _)| key.trim().eq_ignore_ascii_case("font-size"))?
        .1
        .trim();
    let size = value.strip_suffix("px")?.parse::<f32>().ok()?;
    (size.is_finite() && size > 0.0).then_some(size)
}

// Some conversions split a single spine-level title into sibling headings,
// sometimes with an empty wrapper between them. Never infer this from page
// numbers or from the spelling of a title elsewhere in the book.
fn opening_title(body: Node<'_, '_>, label: &str, blocks: &mut Vec<Block>, start: usize) {
    let [head, next, rest @ ..] = &mut blocks[start..] else {
        return;
    };
    if head.level == 0 || next.level == 0 {
        return;
    }
    let mut nodes = body.descendants().skip(1).filter(|n| {
        !(n.has_tag_name("div") && attr(*n, "hidden").is_none())
            && (n.is_element() || n.is_text() && !trim(n.text().unwrap_or_default()).is_empty())
    });
    let Some(a) = nodes.next() else { return };
    let Some(b) = nodes.find(|n| !n.ancestors().any(|p| p == a)) else {
        return;
    };
    if !matches!(a.tag_name().name(), "h1" | "h2" | "h3" | "h4" | "h5" | "h6")
        || a.tag_name() != b.tag_name()
        || trim(&text(b)) != next.text
        || [a, b].iter().any(|h| attr(*h, "hidden").is_some())
    {
        return;
    }
    let marker = |s: &str| moye_model::note_markers(s).next() == Some(0..s.len());
    let definition = |s: &str| {
        let mut hits = rest
            .iter()
            .take_while(|b| b.level == 0)
            .filter(|b| b.text.contains(s));
        hits.next().is_some_and(|b| {
            b.text
                .strip_prefix(s)
                .is_some_and(|tail| !tail.trim().is_empty() && !tail.contains(s))
        }) && hits.next().is_none()
    };
    if marker(&head.text) && label.strip_suffix(&head.text) == Some(&next.text) {
        let mut linked = String::new();
        for link in a.descendants().filter(|n| n.has_tag_name("a")) {
            let Some(id) = attr(link, "id").filter(|id| !id.is_empty()) else {
                return;
            };
            if attr(link, "href").and_then(|v| v.strip_prefix('#')) != Some(id) {
                return;
            }
            linked.push_str(&text(link));
        }
        if linked == head.text && definition(&head.text) {
            head.text = label.to_owned();
            blocks.remove(start + 1);
        }
    } else if let Some(suffix) = head.text.strip_prefix(label).map(trim) {
        if marker(suffix)
            && definition(suffix)
            && a.descendants().any(|n| {
                (has(n, "type", "noteref") || has(n, "role", "doc-noteref"))
                    && trim(&text(n)) == suffix
            })
            && heading_size(a)
                .zip(heading_size(b))
                .is_some_and(|(main, sub)| main > sub)
            && !b
                .descendants()
                .any(|n| attr(n, "id").or_else(|| attr(n, "name")).is_some() || n.has_tag_name("a"))
            && next.text.chars().all(char::is_alphabetic)
            && !next
                .text
                .chars()
                .all(|c| "〇零一二三四五六七八九十百千".contains(c))
            && crate::heading(&next.text).1 == 0
            && !looks_like_prose(&next.text)
        {
            next.kind = BlockKind::Paragraph;
            next.level = 0;
        }
    }
}

fn gloss_class(node: Node<'_, '_>) -> bool {
    ["note", "annotation", "jiazhu", "夹注", "夾注"]
        .iter()
        .any(|key| has(node, "class", key))
}

// Rules, links and section boundaries can disappear when flattening XHTML.
fn work_tail<'a>(head: Node<'a, '_>) -> Option<&'a str> {
    let plain = |p: Node<'_, '_>| {
        p.has_tag_name("p") && attr(p, "hidden").is_none() && !is_copyright(p) && !gloss_class(p)
    };
    let tail = next_content(head)?;
    // Prose links can target paragraphs not listed in the TOC.
    if !plain(head)
        || !plain(tail)
        || tail.first_element_child().is_some()
        || attr(tail, "id").or_else(|| attr(tail, "name")).is_some()
    {
        return None;
    }
    let text = trim(tail.text()?);
    if !text.ends_with('】') {
        return None;
    }
    // Only empty paragraphs may separate the title from its credit.
    let mut credit = next_content(tail)?;
    while plain(credit)
        && credit.first_element_child().is_none()
        && trim(credit.text().unwrap_or_default()).is_empty()
    {
        credit = next_content(credit)?;
    }
    plain(credit).then_some(text)
}

fn commentary_container(node: Node<'_, '_>) -> bool {
    node.has_tag_name("div") && matches!(attr(node, "class"), Some("ref" | "ref2"))
}

// A number can restart in every paragraph. This evidence only classifies the
// next sibling, never creates a link or changes the spelling of either end.
#[derive(Default)]
struct NoteRun {
    next: Option<NodeId>,
    marks: HashSet<String>,
    series: Option<String>,
}

impl NoteRun {
    fn superscript(&mut self, line: &str, start: usize) {
        let Some(mark) = line.get(start..).map(trim) else {
            return;
        };
        let numbered = match mark.as_bytes() {
            [b'[', digits @ .., b']'] => {
                (1..=3).contains(&digits.len()) && digits.iter().all(u8::is_ascii_digit)
            }
            _ => {
                let mut chars = mark.chars();
                matches!((chars.next(), chars.next()), (Some('①'..='⑳'), None))
            }
        };
        if numbered && !line[..start].trim_end().is_empty() {
            self.marks.insert(mark.to_owned());
        }
    }

    fn finish(&mut self, node: Node<'_, '_>, previous: Self, blocks: &mut [Block]) {
        let [block] = blocks else { return };
        if block.kind == BlockKind::Paragraph {
            let starts = |prefix: &str| {
                block.text.strip_prefix(prefix).is_some_and(|rest| {
                    let rest = trim(rest);
                    !rest.is_empty() && !rest.starts_with(['，', '。', '；', '？', '！', '、'])
                })
            };
            let class = attr(node, "class").unwrap_or_default().trim();
            let adjacent = previous.next == Some(node.id());
            let numbered = adjacent && previous.marks.iter().any(|mark| starts(mark));
            let continued = previous.series.filter(|base| {
                adjacent && matches!(class.strip_prefix(base), Some("-np" | "-last-np"))
            });
            if numbered
                || continued.is_some()
                || ["【集解】", "【索隐】", "【索隱】", "【正义】", "【正義】"]
                    .into_iter()
                    .any(starts)
            {
                block.kind = BlockKind::Note;
                self.series = if numbered {
                    class
                        .strip_suffix("-first-np")
                        .filter(|s| !s.is_empty() && !s.contains(char::is_whitespace))
                        .map(str::to_owned)
                } else {
                    continued.filter(|_| !class.ends_with("-last-np"))
                };
            }
        }
        if matches!(block.kind, BlockKind::Heading | BlockKind::Note) {
            self.marks.clear();
        }
        if self.series.is_some() || !self.marks.is_empty() {
            self.next = next_content(node).map(|n| n.id());
        }
    }
}

// Navigation and note runs can still reclassify a paragraph. A matching
// ref container may also follow the prose. Defer only the candidate ranges.
#[derive(Default)]
struct InlineReferences {
    line: Vec<(Range<usize>, bool)>,
    pending: Vec<(usize, Range<usize>, bool)>,
    confirmed: bool,
}

impl InlineReferences {
    fn span(&mut self, node: Node<'_, '_>, line: &str, start: usize, commentary: bool) {
        let Some(p) = node.parent_element().filter(|p| p.has_tag_name("p")) else {
            return;
        };
        if start == 0
            || node.first_element_child().is_some()
            || node.ancestors().any(|n| n.has_tag_name("svg"))
        {
            return;
        }
        let s = trim(&line[start..]);
        // Never turn a number into a new 【1】 link or nest existing glosses.
        if !s.chars().any(char::is_alphabetic)
            || s.contains([
                '【', '】', '（', '）', '(', ')', '〔', '〕', '[', ']', '［', '］',
            ])
        {
            return;
        }
        let explicit = ["详《", "詳《", "见《", "見《", "旧注：", "舊注：", "按："]
            .iter()
            .any(|prefix| s.starts_with(prefix));
        if explicit || (commentary && p.parent_element().is_some_and(|n| n.has_tag_name("body"))) {
            self.line.push((start..line.len(), explicit));
        }
    }

    fn paragraph(&mut self, raw: &str, s: &str, block: usize) {
        let leading = raw.find(s).unwrap();
        let (mut scanned, mut depth) = (0, 0usize);
        for (range, explicit) in self.line.drain(..) {
            // Delimiters can be outside the span. Scan each gap just once.
            for ch in raw[scanned..range.start].chars() {
                match ch {
                    '【' | '（' | '(' | '〔' | '[' | '［' => depth += 1,
                    '】' | '）' | ')' | '〕' | ']' | '］' => depth = depth.saturating_sub(1),
                    _ => {}
                }
            }
            scanned = range.end;
            if depth == 0 && range.start > leading && range.start < leading + s.len() {
                let bytes = range.start - leading..(range.end - leading).min(s.len());
                self.pending.push((block, bytes, explicit));
            }
        }
    }

    fn finish(&mut self, book: &mut Book, links: &mut notes::ChapterLinks<'_>) -> Result<()> {
        if !self.confirmed {
            self.pending.retain(|(_, _, explicit)| *explicit);
        }
        for spans in self.pending.chunk_by(|a, b| a.0 == b.0) {
            let block = spans[0].0;
            if book.document.blocks[block].kind != BlockKind::Paragraph {
                continue;
            }
            let text = std::mem::take(&mut book.document.blocks[block].text);
            let mut marked = String::with_capacity(text.len() + spans.len() * "【】".len());
            let mut copied = 0;
            for (_, range, _) in spans {
                book.count_text("【】")?;
                marked.push_str(&text[copied..range.start]);
                marked.push('【');
                marked.push_str(&text[range.clone()]);
                marked.push('】');
                copied = range.end;
            }
            marked.push_str(&text[copied..]);
            book.document.blocks[block].text = marked;
            links.glosses(block, spans);
        }
        self.pending.clear();
        self.confirmed = false;
        Ok(())
    }
}

#[derive(Clone, Copy, Default)]
struct Style {
    level: u8,
    kind: BlockKind,
    pre: bool,
}

struct Chapter<'a> {
    book: &'a mut Book,
    work_heads: &'a mut Vec<usize>,
    nav_document: bool,
    contents: HashSet<NodeId>,
    svg_positions: usize,
    only_s2t: bool,
    targets: Targets,
    next: Option<Heading>,
    line: String,
    notes: NoteRun,
    links: notes::ChapterLinks<'a>,
    references: InlineReferences,
    stylesheet: bool,
    commentary: bool,
}

impl Chapter<'_> {
    fn work_paragraph(&mut self, node: Node<'_, '_>, style: &mut Style, first: usize) {
        let head = trim(&self.line);
        if style.kind != BlockKind::Paragraph || self.book.document.blocks.len() != first {
            return;
        }
        let Some(name) = crate::work_opening(head) else {
            return;
        };
        let Some(tail) = work_tail(node) else {
            return;
        };
        self.work_heads.push(first);
        // The full stop in the first half doesn't make this prose. Otherwise
        // flush would insert an exact navigation label as another heading.
        if let Some(target) = &self.next {
            if target.title.strip_prefix(head) == Some(tail)
                || target.title.strip_prefix(name) == tail.strip_suffix('】')
            {
                style.level = target.level;
            }
        }
    }

    fn commentary_block(&mut self, node: Node<'_, '_>, first: usize) -> Result<()> {
        if !self.stylesheet
            || !node
                .parent_element()
                .is_some_and(|p| p.has_tag_name("body"))
        {
            return Ok(());
        }
        let blocks = &mut self.book.document.blocks[first..];
        let name = node.tag_name().name();
        if blocks.iter().any(|b| b.level != 0) || matches!(name, "section" | "article" | "hr") {
            self.references.finish(self.book, &mut self.links)?;
            self.commentary = matches!(name, "h1" | "h2" | "h3" | "h4" | "h5" | "h6")
                && attr(node, "class").is_some_and(|c| c.starts_with("heading-0"));
        } else if self.commentary && commentary_container(node) {
            for block in blocks.iter_mut().filter(|b| b.kind == BlockKind::Paragraph) {
                block.kind = BlockKind::Note;
            }
            self.references.confirmed |= blocks.iter().any(|b| b.kind == BlockKind::Note);
        }
        Ok(())
    }

    // Join a Moye SVG block across page breaks without trimming spaces or
    // interpreting the fallback navigation title as part of the source.
    fn fixed_block(&mut self, node: Node<'_, '_>, style: Style) -> Result<()> {
        self.next = None;
        if self.only_s2t {
            self.only_s2t = node.has_tag_name((SVG, "g"))
                && node.parent_element().is_some_and(|svg| {
                    svg.has_tag_name((SVG, "svg")) && svg.attribute("class") == Some("moye-s2t")
                });
        }
        let invalid = ImportError::Invalid("定版 EPUB 段落编号或层级无效");
        let Some(index) = attr(node, "id")
            .and_then(|id| id.strip_prefix('b'))
            .and_then(|n| n.parse::<usize>().ok())
        else {
            return Err(invalid);
        };
        let mut text = String::new();
        for letter in node.children().filter(|n| n.tag_name().name() == "text") {
            let Some(s) = letter.text() else { continue };
            if let Some(id) = letter.attribute("id") {
                self.targets.remove(id);
            }
            let bytes = fixed_position_bytes(letter);
            self.only_s2t &= bytes != 0;
            self.svg_positions += bytes;
            text.push_str(s);
        }
        if text.is_empty() || style.level > 6 {
            return Err(invalid);
        }
        self.book.count_text(&text)?;
        let kind = if style.level > 0 {
            BlockKind::Heading
        } else {
            style.kind
        };
        let blocks = &mut self.book.document.blocks;
        let count = blocks.len();
        if index == count {
            self.book.push(Block {
                text,
                kind,
                level: style.level,
            })
        } else if let Some(prev) = blocks
            .last_mut()
            .filter(|b| index == count - 1 && b.kind == kind && b.level == style.level)
        {
            prev.text.push_str(&text);
            Ok(())
        } else {
            Err(invalid)
        }
    }

    fn flush(&mut self, style: Style) -> Result<()> {
        let s = trim(&self.line);
        if !s.is_empty() {
            self.only_s2t = false;
            let mut level = style.level;
            if let Some(target) = self.next.take() {
                if level == 0 && !s.starts_with(&target.title) && looks_like_prose(s) {
                    self.references.finish(self.book, &mut self.links)?;
                    self.book
                        .append(&target.title, target.level, BlockKind::Paragraph)?;
                } else {
                    level = target.level;
                }
            }
            let first = self.book.document.blocks.len();
            self.book.append(s, level, style.kind)?;
            let added = &self.book.document.blocks[first..];
            self.links.flush(&self.line, first, added);
            if !self.references.line.is_empty()
                && matches!(added, [b] if b.kind == BlockKind::Paragraph && b.text == s)
            {
                self.references.paragraph(&self.line, s, first);
            }
        }
        self.references.line.clear();
        self.line.clear();
        Ok(())
    }

    fn walk(&mut self, node: Node<'_, '_>, mut style: Style, depth: usize) -> Result<()> {
        if depth > 96 {
            return Err(ImportError::TooLarge);
        }
        if node.is_text() {
            let s = node.text().unwrap_or_default();
            if !style.pre && s.contains(['\n', '\r', '\t']) {
                for (i, word) in s.split_whitespace().enumerate() {
                    if i > 0 {
                        self.line.push(' ');
                    }
                    self.line.push_str(word);
                }
            } else {
                self.line.push_str(s);
            }
            return Ok(());
        }
        let name = node.tag_name().name();
        if self.contents.contains(&node.id()) {
            // The row, its wrapper or the removed link itself may be an
            // NCX target. It must not turn the next prose into its chapter.
            self.next = None;
            for child in node.descendants() {
                if let Some(id) = attr(child, "id").or_else(|| attr(child, "name")) {
                    self.targets.remove(id);
                }
            }
            return Ok(());
        }
        if !node.is_element()
            || matches!(
                name,
                "script" | "noscript" | "style" | "title" | "rp" | "defs"
            )
            || attr(node, "hidden").is_some()
            || (name == "nav" && is_toc(node))
        {
            return Ok(());
        }
        if name == "svg"
            && (has(node, "class", "moye-cover") || has(node, "class", "moye-contents"))
        {
            // The navigation entries for these full-page targets are real,
            // but none of the lettering is an editable source block.
            self.next = None;
            return Ok(());
        }
        if name == "g" && has(node, "class", "moye-decoration") {
            return Ok(());
        }
        // Some spine nav documents put the caption immediately before <nav>.
        // Do not discard a preface, another section, or a linked chapter
        // merely because it shares that document or has the same title.
        if self.nav_document
            && matches!(name, "h1" | "h2" | "h3" | "h4" | "h5" | "h6")
            && next_content(node).is_some_and(|n| n.tag_name().name() == "nav" && is_toc(n))
            && !attr(node, "id")
                .or_else(|| attr(node, "name"))
                .is_some_and(|id| self.targets.contains_key(id))
            && is_contents_title(&text(node), &self.book.document.title)
        {
            return Ok(());
        }
        if matches!(name, "img" | "image" | "object" | "canvas") {
            self.book.image();
            return Ok(());
        }
        let block = matches!(
            name,
            "div"
                | "section"
                | "article"
                | "header"
                | "footer"
                | "aside"
                | "p"
                | "li"
                | "dt"
                | "dd"
                | "blockquote"
                | "pre"
                | "tr"
                | "td"
                | "br"
                | "hr"
                | "h1"
                | "h2"
                | "h3"
                | "h4"
                | "h5"
                | "h6"
                | "g"
        );
        let rights = matches!(name, "section" | "article") && is_copyright(node);
        if block {
            self.flush(style)?;
            if rights {
                self.book.end_unit(Unit::Page);
            }
        }
        if let Some(id) = attr(node, "id").or_else(|| attr(node, "name")) {
            if let Some(heading) = self.targets.remove(id) {
                self.next = Some(heading);
            }
        }
        if matches!(name, "h1" | "h2" | "h3" | "h4" | "h5" | "h6") {
            style.level = name.as_bytes()[1] - b'0';
        } else if has(node, "role", "heading") {
            style.level = attr(node, "aria-level")
                .and_then(|s| s.parse().ok())
                .unwrap_or(1)
                .max(1);
        }
        if block {
            if ["note", "footnote", "endnote"]
                .iter()
                .any(|key| has(node, "class", key) || has(node, "type", key))
                || has(node, "role", "doc-footnote")
                || has(node, "role", "doc-endnote")
            {
                style.kind = BlockKind::Note;
            } else if has(node, "class", "verse") {
                style.kind = BlockKind::Verse;
            } else if has(node, "class", "lyric") {
                style.kind = BlockKind::Lyric;
            }
            if name == "g" && has(node, "class", "moye-block") {
                return self.fixed_block(node, style);
            }
        }
        let noteref = has(node, "type", "noteref") || has(node, "role", "doc-noteref");
        if noteref {
            self.book.warn("书内脚注按原书出现顺序保留，未自动合并。");
        }
        let inline = name == "rt" || (name == "span" && gloss_class(node));
        let wrap = inline && !node.text().is_some_and(|s| trim(s).starts_with('【'));
        if wrap {
            self.line.push('【');
        }
        let before = self.book.document.blocks.len();
        let previous = (name == "p").then(|| std::mem::take(&mut self.notes));
        let start = self.line.len();
        style.pre |= name == "pre";
        for child in node.children() {
            self.walk(child, style, depth + 1)?;
        }
        if name == "a" && before == self.book.document.blocks.len() {
            self.links.link(node, &self.line, start)?;
        }
        if (name == "sup" || (name == "span" && has(node, "class", "sup")))
            && before == self.book.document.blocks.len()
        {
            self.notes.superscript(&self.line, start);
        } else if name == "span"
            && attr(node, "class") == Some("text-1")
            && style.level == 0
            && style.kind == BlockKind::Paragraph
            && !style.pre
            && !noteref
        {
            self.references
                .span(node, &self.line, start, self.commentary);
        }
        if wrap {
            self.line.push('】');
        }
        if block {
            if name == "p" {
                self.work_paragraph(node, &mut style, before);
            }
            self.flush(style)?;
            if style.kind == BlockKind::Note {
                self.links
                    .footnote(node, before, &self.book.document.blocks);
            }
            if let Some(previous) = previous {
                self.notes
                    .finish(node, previous, &mut self.book.document.blocks[before..]);
            }
            self.commentary_block(node, before)?;
            if rights {
                self.book.end_unit(unit(node, true));
            }
        }
        Ok(())
    }
}

pub(super) fn read(book: &mut Book, mut archive: Archive) -> Result<()> {
    let mut package = package(book, &mut archive)?;
    let mut toc = Navigation::new();
    for (path, ncx) in [
        (package.ncx.as_deref(), true),
        (package.nav.as_deref(), false),
    ] {
        if let Some(path) = path {
            match navigation(&mut archive, path, ncx, &mut toc) {
                Ok(()) => {}
                Err(ImportError::TooLarge) => return Err(ImportError::TooLarge),
                Err(e) => book.warn(&format!("原书目录无法完整读取，将按正文标题补充：{e}。")),
            }
        }
    }
    let mut unmatched = 0;
    let mut work_heads = Vec::new();
    let mut only_s2t = package.s2t.is_some();
    let spine = package
        .spine
        .iter()
        .enumerate()
        .map(|(i, path)| (path.as_str(), i))
        .collect();
    let mut links = notes::Links::default();
    for path in &package.spine {
        let mut data = archive.read(path)?;
        if let Some((check, _)) = &mut package.s2t {
            check.update(data.as_bytes());
        }
        for (entity, value) in [
            ("&nbsp;", "\u{a0}"),
            ("&emsp;", "\u{2003}"),
            ("&ensp;", "\u{2002}"),
        ] {
            if data.contains(entity) {
                data = data.replace(entity, value);
            }
        }
        let doc = parse(&data)?;
        let body = doc
            .descendants()
            .find(|n| n.tag_name().name() == "body")
            .ok_or(ImportError::Invalid("EPUB 章节缺少正文"))?;
        let head = doc
            .root_element()
            .children()
            .find(|n| n.tag_name().name() == "head");
        let title = head
            .and_then(|head| head.children().find(|n| n.tag_name().name() == "title"))
            .map(text)
            .unwrap_or_default();
        let stylesheet = body.children().any(commentary_container)
            && head.is_some_and(|h| {
                h.children().any(|link| {
                    link.has_tag_name("link")
                        && has(link, "rel", "stylesheet")
                        && attr(link, "href").is_some_and(|url| {
                            resolve(path, url)
                                .is_ok_and(|(file, _)| file != *path && archive.contains(&file))
                        })
                })
            });
        let contents = linked_contents(
            body,
            path,
            &spine,
            package.guide.contains(path) || is_contents_title(&title, &book.document.title),
            &mut toc,
            &book.document.title,
        );
        let mut targets = toc.remove(path).unwrap_or_default();
        let start = book.document.blocks.len();
        let opening = targets
            .get("")
            .filter(|_| targets.len() == 1)
            .map(|h| h.title.clone());
        let labelled = is_copyright(body)
            || copyright::titled(&title)
            || targets.get("").is_some_and(|h| copyright::titled(&h.title));
        let mut chapter = Chapter {
            book,
            work_heads: &mut work_heads,
            nav_document: package.nav.as_deref() == Some(path.as_str()),
            contents,
            svg_positions: 0,
            only_s2t,
            next: targets.remove(""),
            targets,
            line: String::new(),
            notes: NoteRun::default(),
            links: notes::ChapterLinks::new(path, &spine, links.marks_remaining()),
            references: InlineReferences::default(),
            stylesheet,
            commentary: false,
        };
        chapter.walk(body, Style::default(), 0)?;
        chapter.flush(Style::default())?;
        chapter
            .references
            .finish(chapter.book, &mut chapter.links)?;
        if let Some(label) = opening {
            // Do not shift existing unit boundaries or pending work indices.
            if chapter
                .book
                .units
                .last()
                .is_none_or(|&(end, _)| end <= start)
                && chapter.work_heads.last().is_none_or(|&i| i < start)
            {
                let blocks = &mut chapter.book.document.blocks;
                let before = blocks.len();
                opening_title(body, &label, blocks, start);
                if blocks.len() < before {
                    chapter.links.joined_opening(start);
                }
            }
        }
        chapter.book.end_unit(unit(body, labelled));
        chapter.links.finish(body, &mut links);
        only_s2t = chapter.only_s2t;
        archive.account_svg_positions(chapter.svg_positions);
        unmatched += chapter.targets.len() + usize::from(chapter.next.is_some());
    }
    if let Some((check, expected)) = package.s2t {
        if only_s2t && check.sum() == expected {
            book.s2t_applied = true;
        } else {
            book.warn(INVALID_S2T);
        }
    }
    unmatched += toc.values().map(HashMap::len).sum::<usize>();
    if unmatched > 0 {
        book.warn(&format!(
            "有 {unmatched} 个目录目标未匹配，将按正文标题重建。"
        ));
    }
    book.note_anchors = links.resolve(&book.document.blocks);
    book.join_work_titles(work_heads);
    Ok(())
}
