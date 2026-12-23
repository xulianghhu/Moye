use crate::{ImportError, Result, MIB};
use roxmltree::{Document, Node, ParsingOptions};
use std::collections::HashMap;
use std::fs::File;
use std::io::{BufReader, Read, Take};
use unicode_normalization::UnicodeNormalization;
use zip::ZipArchive;

pub(super) struct Archive {
    zip: ZipArchive<BufReader<File>>,
    members: HashMap<String, usize>,
    remaining: usize,
    svg_positions: usize,
}

impl Archive {
    pub fn new(file: File) -> Result<Self> {
        let zip = ZipArchive::new(BufReader::new(file))?;
        if zip.len() > 50_000 {
            return Err(ImportError::TooLarge);
        }
        let mut members = HashMap::new();
        for (i, name) in zip.file_names().enumerate() {
            if name.len() > 4096 || members.insert(name.nfc().collect(), i).is_some() {
                return Err(ImportError::Invalid("压缩包内文件名过长或重复"));
            }
        }
        Ok(Self {
            zip,
            members,
            remaining: 128 * MIB,
            svg_positions: 256 * MIB,
        })
    }

    pub fn contains(&self, name: &str) -> bool {
        self.members.contains_key(name)
    }

    // Fixed pages repeat a positioning attribute per grapheme. Move only
    // bytes actually parsed as such to a separate bounded budget; a filename,
    // OPF declaration or untrusted uncompressed size is not sufficient.
    pub fn account_svg_positions(&mut self, bytes: usize) {
        let positions = bytes.min(self.svg_positions);
        self.svg_positions -= positions;
        self.remaining += positions;
    }

    pub fn open(&mut self, name: &str) -> Result<Take<impl Read + '_>> {
        let index = self
            .members
            .get(name)
            .ok_or(ImportError::Invalid("文档缺少所需的正文或元数据文件"))?;
        let file = self.zip.by_index(*index)?;
        if !file.is_file() || file.encrypted() {
            return Err(ImportError::Invalid("不支持加密或非普通文件的文档条目"));
        }
        let size = file.size();
        if size > self.remaining.min(48 * MIB) as u64 {
            return Err(ImportError::TooLarge);
        }
        self.remaining -= size as usize;
        // Leave a spare byte to detect overruns and read through EOF for CRC.
        Ok(file.take(size + 1))
    }

    pub fn read(&mut self, name: &str) -> Result<String> {
        let mut part = self.open(name)?;
        let mut data = String::with_capacity(part.limit() as usize);
        part.read_to_string(&mut data)?;
        check_length(&part)?;
        Ok(data)
    }
}

pub(super) fn check_length(part: &Take<impl Read>) -> Result<()> {
    if part.limit() != 1 {
        return Err(ImportError::Invalid("压缩包内文件长度不匹配"));
    }
    Ok(())
}

pub(super) fn parse(data: &str) -> Result<Document<'_>> {
    // XHTML and NCX often declare an external DTD. No resolver is installed
    // and custom entity declarations are not part of the text import format.
    if data.contains("<!ENTITY") {
        return Err(ImportError::Invalid("不支持自定义 XML 实体"));
    }
    Ok(Document::parse_with_options(
        data,
        ParsingOptions {
            nodes_limit: 500_000,
            allow_dtd: true,
            ..Default::default()
        },
    )?)
}

pub(super) fn attr<'a>(node: Node<'a, '_>, key: &str) -> Option<&'a str> {
    node.attributes()
        .find(|a| a.name() == key)
        .map(|a| a.value())
}

pub(super) fn text(node: Node<'_, '_>) -> String {
    node.descendants()
        .filter(|n| n.is_text())
        .filter_map(|n| n.text())
        .collect()
}
