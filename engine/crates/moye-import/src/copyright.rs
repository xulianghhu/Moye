use crate::Book;
use moye_model::Block;
use regex_lite::Regex;
use std::ops::Range;
use std::sync::LazyLock;

#[derive(Clone, Copy, PartialEq)]
pub(super) enum Unit {
    Page,
    Chapters,
    CopyrightPage,
    Uncertain,
}

impl Book {
    pub(super) fn end_unit(&mut self, kind: Unit) {
        let end = self.document.blocks.len();
        if end > self.units.last().map_or(0, |u| u.0) {
            self.units.push((end, kind));
        }
    }

    // Keep source boundaries strictly increasing: a Kindle link pass can
    // remove a whole unit before printed lists are reconciled.
    pub(super) fn remove_contents(&mut self, omit: impl Fn(usize) -> bool) {
        let mut ends = self.units.iter_mut().peekable();
        let mut anchors = self.note_anchors.iter_mut().peekable();
        let (mut read, mut kept) = (0, 0);
        self.document.blocks.retain(|_| {
            let keep = !omit(read);
            while let Some(anchor) = anchors.next_if(|a| a.source.block == read) {
                anchor.source.block = if keep { kept } else { usize::MAX };
            }
            read += 1;
            kept += usize::from(keep);
            if let Some(unit) = ends.next_if(|u| u.0 == read) {
                unit.0 = kept;
            }
            keep
        });
        self.note_anchors.retain(|a| a.source.block != usize::MAX);
        let mut last = 0;
        self.units.retain(|&(end, _)| {
            let nonempty = end != last;
            last = end;
            nonempty
        });
    }

    pub(super) fn copyright_ranges(&self) -> Vec<Range<usize>> {
        let mut ranges = Vec::new();
        let blocks = &self.document.blocks;
        let title = compact(&self.document.title);
        let mut start = 0;
        for &(end, kind) in &self.units {
            let unit = &blocks[start..end];
            if kind != Unit::Uncertain && is_imprint(unit, kind == Unit::CopyrightPage, &title) {
                ranges.push(start..end);
            } else if kind == Unit::Chapters {
                // A PDF bookmark or a Word heading cannot split a physical page.
                // In flowing text only a named section can stand on its own.
                let mut first = start;
                for i in (start + 1..end)
                    .filter(|&i| blocks[i].level > 0)
                    .chain([end])
                {
                    if first < i
                        && titled(&blocks[first].text)
                        && is_imprint(&blocks[first..i], false, &title)
                    {
                        ranges.push(first..i);
                    }
                    first = i;
                }
            }
            start = end;
        }
        ranges
    }
}

fn compact(s: &str) -> String {
    s.chars()
        .filter(|c| !c.is_whitespace())
        .flat_map(char::to_lowercase)
        .collect()
}

pub(super) fn titled(text: &str) -> bool {
    text.len() < 100
        && matches!(
            compact(text).as_str(),
            "版权"
                | "版權"
                | "版权页"
                | "版權頁"
                | "版权信息"
                | "版權信息"
                | "版權資訊"
                | "版权声明"
                | "版權聲明"
                | "copyright"
                | "copyrightpage"
                | "copyrightinformation"
        )
}

fn is_imprint(blocks: &[Block], labelled: bool, title: &str) -> bool {
    if blocks.is_empty() || blocks.len() > 48 || blocks.iter().any(|b| b.text.len() > 480) {
        return false;
    }
    let caption = titled(&blocks[0].text);
    let named = caption || labelled;
    let first = usize::from(caption);
    let cip = named
        && blocks.get(first).is_some_and(|block| {
            matches!(
                compact(&block.text).as_str(),
                "图书在版编目（cip）数据" | "图书在版编目(cip)数据"
            )
        });
    static CONTRACT: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^著作权合同登记号[:：]?图字[:：]?[0-9-]+号$").unwrap());
    let translated = named
        && blocks
            .iter()
            .any(|b| b.text.starts_with('著') && CONTRACT.is_match(&compact(&b.text)));
    static ISBN: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"^isbn(?:-1[03])?[:：]?[0-9][0-9x-]{8,21}$").unwrap());
    static FIELD: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
            r"^(?:书名|書名|作者|著者|译者|譯者|编者|編者|出版(?:社|者|日期|时间|時間|发行|發行)?|发行|發行|",
            r"印刷|印次|版次|定价|定價|开本|開本|字数|字數|责任编辑|責任編輯|版[权權](?:所有者|方|人|所有)|",
            r"publisher|author|publishedby)[:：][^。！？!?]{1,80}$"
        )).unwrap()
    });
    static REGISTRATION: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"^中国版本图书馆cip数据核字[（(][0-9]{4}[）)]第[0-9]+号$").unwrap()
    });
    let (mut legal, mut isbn, mut registered, mut fields) = (false, false, false, 0);
    // Account for every line. A second heading, even one that happens to
    // match the book title, can start a preface on the very same page.
    for (i, block) in blocks.iter().enumerate().skip(first + usize::from(cip)) {
        if i > 0 && block.level > 0 {
            return false;
        }
        let raw = block.text.as_str();
        let s = compact(raw);
        if cip && REGISTRATION.is_match(&s) {
            registered = true;
        } else if notice(raw, &s) {
            legal = true;
        } else if ISBN.is_match(&s) {
            isbn = true;
        } else if FIELD.is_match(&s) || (cip || translated) && spaced_field(raw, cip) {
            fields += 1;
        } else if s != title
            && !(s.len() <= 4 && s.bytes().all(|b| b.is_ascii_digit()))
            && !(cip && cip_detail(&s))
            && !(translated && (CONTRACT.is_match(&s) || translation_detail(raw, &s, i)))
        {
            return false;
        }
    }
    if cip {
        registered && isbn && fields >= 2
    } else if translated {
        legal && isbn && fields >= 2
    } else if named {
        legal || isbn || fields >= 2
    } else {
        legal && (isbn || fields >= 2)
    }
}

// A permission clause or year can introduce a quotation just as easily as a
// notice. Match a complete restriction or credit, never a free-form suffix.
fn notice(raw: &str, s: &str) -> bool {
    static NOTICE: LazyLock<Regex> = LazyLock::new(|| {
        let action = "(?:翻印|影印|复制|複製|转载|轉載|摘编|摘編|重印|出版|发行|發行|传播|傳播)";
        Regex::new(&format!(concat!(
            r"^(?:(?:版权所有|版權所有|侵[权權]必究|保留所有[权權]利|allrightsreserved)[，,。.!！、；;·©]*",
            r"(?:侵[权權]必究|翻印必究|不得翻印|保留所有[权權]利)?",
            r"|(?:未经|未經)(?:作者|出版者|出版社|本社|版[权權]人)?(?:许可|許可|授权|授權|同意)[,，]?",
            r"(?:不得|禁止|严禁|嚴禁)(?:以任何(?:形式|方式))?(?:擅自)?",
            r"{0}(?:[、,，或及]{0})*(?:本[书書](?:的?(?:全部或部分|任何部分)?[内內]容)?)?",
            r"(?:[,，](?:侵[权權]|[违違]者)必究)?)[。.!！]*$",
        ), action)).unwrap()
    });
    // Keep word boundaries and case for names; compacting would also accept prose.
    static CREDIT: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
            r"^(?i:copyright[:：]?[ 　]*©?|©)[ 　]*(?:",
            r"[12][0-9]{3}(?:[ 　]+[一-龥]{1,8}(?:出版社|[书書]局|出版公司|有限公司)|",
            r"[。.]?[ 　]*(?:版权所有|版權所有|(?i:all rights reserved)))[。.]?",
            r"|(?:",
            r"(?:[12][0-9]{3} +)?(?i:by) +[A-Z][a-zA-Z'’-]*(?: +[A-Z][a-zA-Z'’-]*){0,3}",
            r"|[12][0-9]{3} +(?:[A-Z][a-zA-Z'’-]* +){1,4}(?i:press|publishers|publishing)",
            r")(?:\.? +(?i:all rights reserved))?\.?)$"
        ))
        .unwrap()
    });
    NOTICE.is_match(s) || CREDIT.is_match(raw)
}

fn spaced_field(raw: &str, cip: bool) -> bool {
    static CIP: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
            r"^(?:责任编辑|装帧设计|责任印制|出版发行|社 *址|邮政编码|网 *址|印 *刷|经 *销|字 *数|开 *本|",
            r"印 *张|印 *数|版 *次|印 *次|书 *号|定 *价)[ :：]+[^。！？!?]{1,80}$"
        )).unwrap()
    });
    static TRANSLATION: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(r"^(?:书 *名|作 *者|译 *者|责任编辑|出版发行) +[^。！？!?]{1,80}$").unwrap()
    });
    let normalized = raw.replace(char::is_whitespace, " ");
    if cip {
        CIP.is_match(&normalized)
    } else {
        TRANSLATION.is_match(&normalized)
    }
}

fn cip_detail(s: &str) -> bool {
    static DETAIL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
            r"^(?:[^。！？]{1,100}出版社[，,][0-9]{4}(?:[.年][0-9]{1,2}月?)?|[（(][^。！？]{1,64}[）)]|",
            r"ⅰ[.．、].*ⅱ[.．、].*ⅲ[.．、].*|如有印装质量问题[，,][^。！？]{1,50}调换。?(?:电话[:：][0-9-]+)?)$"
        )).unwrap()
    });
    DETAIL.is_match(s)
}

fn translation_detail(raw: &str, s: &str, i: usize) -> bool {
    static DETAIL: LazyLock<Regex> = LazyLock::new(|| {
        Regex::new(concat!(
            r"^(?:(?:关注我们的微[博信]|意见反馈微信)[:：]@?[一-龥a-z0-9_.-]{1,50}|",
            r"(?:(?:simplified|traditional)chineseeditioncopyright©?[0-9]{4}by|thiseditionarrangedwith|through)[a-z&.,'’-]{2,140})$"
        )).unwrap()
    });
    static ORIGINAL: LazyLock<Regex> =
        LazyLock::new(|| Regex::new(r"(?i)^[a-z][a-z0-9 ,:.'’&-]{1,100} by [a-z .’'-]+$").unwrap());
    DETAIL.is_match(s) || (i == 1 && ORIGINAL.is_match(raw))
}
