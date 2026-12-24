use crate::{children, BookLink, BookPart, Bookmark, ExportControl, ExportError, Result};

/// Physical sections of a verified, non-reflowable book. The source supplies
/// one PNG at a time and part-local links in 550 × 778 pt.
pub struct ImageBook<'a> {
    pub title: &'a str,
    pub author: &'a str,
    pub cover: bool,
    pub contents_pages: usize,
    pub body_pages: usize,
}

impl ImageBook<'_> {
    pub(super) fn count(&self) -> Result<usize> {
        self.contents_pages
            .checked_add(self.body_pages)
            .and_then(|n| n.checked_add(usize::from(self.cover)))
            .ok_or(ExportError::TooLarge)
    }

    pub(super) fn pages<'a>(
        &self,
        outline: impl IntoIterator<Item = (u8, &'a str, usize)>,
        control: &ExportControl,
        mut page: impl FnMut(BookPart, usize) -> Result<(Vec<u8>, Vec<BookLink>)>,
        mut emit: impl FnMut(usize, &[u8], &[BookLink]) -> Result<()>,
    ) -> Result<Vec<Bookmark>> {
        let count = self.count()?;
        if self.contents_pages == 0 || self.body_pages == 0 {
            return Err(ExportError::Invalid("图版缺少目录或正文"));
        }
        control.written(0, Some(count))?;
        let cover = usize::from(self.cover);
        let body = cover + self.contents_pages;
        let mut bookmarks = Vec::new();
        if self.cover {
            bookmarks.push(Bookmark::front("封面", 0));
        }
        bookmarks.push(Bookmark::front("目錄", cover));
        let mut entries = Vec::new();
        for (level, title, index) in outline {
            if !(1..=32).contains(&level) || index >= self.body_pages {
                return Err(ExportError::Invalid("图版书签目标无效"));
            }
            entries.push((level, Bookmark::front(title, body + index)));
        }
        bookmarks.extend(children(&mut entries.into_iter().peekable(), 0));
        let mut n = 0;
        for (part, total) in [
            (BookPart::Cover, cover),
            (BookPart::Contents, self.contents_pages),
            (BookPart::Body, self.body_pages),
        ] {
            if total == 0 {
                continue;
            }
            control.stage(part.into())?;
            for index in 0..total {
                let (png, mut links) = page(part, index)?;
                control.check()?;
                for link in &mut links {
                    link.index += match link.part {
                        BookPart::Contents if link.index < self.contents_pages => cover,
                        BookPart::Body if link.index < self.body_pages => body,
                        _ => return Err(ExportError::Invalid("图版链接目标无效")),
                    };
                }
                n += 1;
                emit(n, &png, &links)?;
                control.written(n, Some(count))?;
            }
        }
        Ok(bookmarks)
    }
}
