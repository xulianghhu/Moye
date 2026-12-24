use moye_import::{import_file, ImportError};
use moye_model::Block;
use std::fs;
use tempfile::tempdir;

fn set(data: &mut [u8], at: usize, n: usize) {
    data[at..at + 4].copy_from_slice(&(n as u32).to_be_bytes());
}

fn header(version: usize, length: usize, metadata: &[(usize, &[u8])]) -> Vec<u8> {
    let len = if version == 8 { 264 } else { 232 };
    let mut data = vec![0; 16 + len];
    data[1] = 1;
    data[9] = 1;
    data[10] = 16;
    data[16..20].copy_from_slice(b"MOBI");
    for (at, value) in [
        (4, length),
        (20, len),
        (24, 2),
        (28, 65001),
        (36, version),
        (128, 64),
    ] {
        set(&mut data, at, value);
    }
    let start = data.len();
    data.extend_from_slice(b"EXTH\0\0\0\0");
    data.extend_from_slice(&(metadata.len() as u32).to_be_bytes());
    for (id, value) in metadata {
        data.extend_from_slice(&(*id as u32).to_be_bytes());
        data.extend_from_slice(&((value.len() + 8) as u32).to_be_bytes());
        data.extend_from_slice(value);
    }
    let length = data.len() - start;
    set(&mut data, start + 4, length);
    data
}

fn pdb(records: &[&[u8]]) -> Vec<u8> {
    let mut data = vec![0; 80 + records.len() * 8];
    data[60..68].copy_from_slice(b"BOOKMOBI");
    data[76..78].copy_from_slice(&(records.len() as u16).to_be_bytes());
    for (i, record) in records.iter().enumerate() {
        let pos = data.len();
        set(&mut data, 78 + i * 8, pos);
        data.extend_from_slice(record);
    }
    data
}

fn huff_records(version: usize) -> [Vec<u8>; 6] {
    let html = "<html><body><h1>江上</h1><p>江上。</p></body></html>";
    let mut head = header(version, html.len(), &[(100, "林某".as_bytes())]);
    head[..2].copy_from_slice(&17480u16.to_be_bytes());
    head[9] = 2;
    head[243] = 3;
    set(&mut head, 112, 3);
    set(&mut head, 116, 3);

    // Codes are 1, 01, 001, ... through ten bits, ending with all zeroes.
    let mut codes = vec![0; 1304];
    codes[..4].copy_from_slice(b"HUFF");
    for (at, value) in [(4, 24), (8, 24), (12, 1048), (24, 9)] {
        set(&mut codes, at, value);
    }
    for prefix in 1..=255u8 {
        let n = prefix.leading_zeros() as usize + 1;
        set(&mut codes, 24 + 4 * usize::from(prefix), n << 8 | 0x80 | n);
    }
    for n in 1..=10 {
        set(&mut codes, 1048 + 8 * (n - 1), usize::from(n < 10));
        set(&mut codes, 1052 + 8 * (n - 1), n);
    }
    let cdic = |entries: &[&[u8]], flags: u16| {
        let mut data = vec![0; 16 + entries.len() * 2];
        data[..4].copy_from_slice(b"CDIC");
        set(&mut data, 4, 16);
        set(&mut data, 8, 11);
        set(&mut data, 12, 3);
        for (i, word) in entries.iter().enumerate() {
            let offset = (data.len() - 16) as u16;
            data[16 + i * 2..18 + i * 2].copy_from_slice(&offset.to_be_bytes());
            data.extend_from_slice(&(flags | word.len() as u16).to_be_bytes());
            data.extend_from_slice(word);
        }
        data
    };
    let plain = cdic(
        &[
            b"<html><body>",
            b"</body></html>",
            b"<h1>",
            b"</h1><p>",
            b"</p>",
            "江".as_bytes(),
            "上".as_bytes(),
            "。".as_bytes(),
        ],
        0x8000,
    );
    // Phrase 8 -> [2,9,3], 9 -> [5,6], 10 -> [9,7,4,1].
    let packed = cdic(&[&[0x20, 8, 0x80], &[4, 8], &[0, 0x40, 0x42, 0x80]], 0);
    // Two text records [0,8] and [10], each with overlap and trailing index.
    [
        head,
        vec![0x80, 0x40, 0, 0x81],
        vec![0, 0, 0, 0x81],
        codes,
        plain,
        packed,
    ]
}

#[test]
fn huff_uses_long_codes_nested_phrases_and_relative_kf8_records() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("江上.azw");
    let mut first = header(6, 3, &[(121, &3u32.to_be_bytes())]);
    let [mut head, a, b, codes, plain, packed] = huff_records(8);
    let mut container = vec![0; 60];
    container[..4].copy_from_slice(b"CONT");
    set(&mut container, 4, 60);
    container[48..52].copy_from_slice(b"EXTH");
    set(&mut container, 52, 12);
    let make = |old: &[u8], new: &[u8], tail: &[u8]| {
        pdb(&[
            old,
            b"OLD",
            b"BOUNDARY",
            new,
            &a,
            &b,
            &codes,
            &plain,
            &packed,
            b"BOUNDARY",
            tail,
            b"CONTBOUNDARY",
            b"\xe9\x8e\r\n",
        ])
    };
    let input = make(&first, &head, &container);
    fs::write(&path, &input).unwrap();
    let result = import_file(&path).unwrap();
    assert_eq!(result.document.author, "林某");
    assert_eq!(
        result.document.blocks,
        [Block::heading(1, "江上"), Block::paragraph("江上。")]
    );
    assert_eq!(fs::read(&path).unwrap(), input);
    fs::write(&path, make(&first, &head, &head)).unwrap();
    assert!(import_file(&path).is_err());
    for (old, new) in [(1, 0), (0, 1)] {
        first[13] = old;
        head[171] = new;
        fs::write(&path, make(&first, &head, &container)).unwrap();
        assert!(import_file(&path).unwrap_err().to_string().contains("DRM"));
    }
}

#[test]
fn huff_rejects_corrupt_lookup_dictionary_cycles_and_partial_or_excess_text() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("江上.mobi");
    let original = huff_records(6);
    let read = |parts: &[Vec<u8>]| {
        fs::write(
            &path,
            pdb(&parts.iter().map(Vec::as_slice).collect::<Vec<_>>()),
        )
        .unwrap();
        import_file(&path)
    };
    assert_eq!(read(&original).unwrap().document.blocks.len(), 2);
    for (record, offset, value) in [
        (0, 112, 1),
        (0, 116, 4),
        (0, 4, 56),
        (0, 4, 58),
        (3, 8, 0xffff_ffff),
        (3, 12, 24),
        (3, 24, 0),
        (3, 1048 + 9 * 8, 1),
        (4, 8, 300_000),
        (4, 16, 0xffff_ffff),
        (5, 8, 10),
        (5, 12, 32),
    ] {
        let mut parts = original.clone();
        set(&mut parts[record], offset, value);
        assert!(read(&parts).is_err(), "{record} {offset} {value}");
    }
    let mut cycle = original.clone();
    cycle[5][29..31].copy_from_slice(&[0, 0x80]); // 9 -> 8 -> 9
    assert!(read(&cycle).is_err());
    let mut limited = original.clone();
    limited[0][10..12].copy_from_slice(&16u16.to_be_bytes());
    assert!(read(&limited).is_err());
    for i in [2, 3, 5] {
        let mut truncated = original.clone();
        truncated[i].pop();
        assert!(read(&truncated).is_err());
    }
}

#[test]
fn palmdoc_handles_overlap_encoding_html_and_a_trailing_linked_index() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("遠行.MOBI");
    let first = "<html><body><H1>山居</H1><p>青山";
    let last = "</p><mbp:pagebreak/><h2>海濱</h2><p>潮&amp;汐<br>夜&#x6C70;</p>
        <h2>Table of Contents</h2><p><a filepos=12>山居</a></p>
        <p><a filepos=47>海濱</a></p><p><a filepos=12>此段另見山居。</a></p></body></html>";
    let mut compressed = Vec::new();
    for input in [first, last] {
        for literal in input.as_bytes().chunks(8) {
            compressed.push(literal.len() as u8);
            compressed.extend_from_slice(literal);
        }
        if input == first {
            compressed.extend_from_slice(&[0x80, 0x33]); // copy six bytes from six back
        }
    }
    compressed.extend_from_slice(&[0, 0, 0x82]);
    let mut head = header(
        6,
        first.len() + 6 + last.len(),
        &[(100, "林某".as_bytes()), (503, "行記".as_bytes())],
    );
    head[1] = 2;
    head[243] = 3;
    let input = pdb(&[&head, &compressed]);
    fs::write(&path, &input).unwrap();
    let result = import_file(&path).unwrap();
    assert_eq!(result.document.title, "行記");
    assert_eq!(result.document.author, "林某");
    assert_eq!(
        result.document.blocks,
        [
            Block::heading(1, "山居"),
            Block::paragraph("青山青山"),
            Block::heading(2, "海濱"),
            Block::paragraph("潮&汐"),
            Block::paragraph("夜汰"),
            Block::paragraph("此段另見山居。"),
        ]
    );
    assert_eq!(fs::read(&path).unwrap(), input);
}

#[test]
fn hybrid_selects_only_kf8_and_rejects_protection_in_either_header() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("雙版.azw");
    let old = b"<html><body>OLD</body></html>";
    let new = "<html><body><h1>新編</h1>𠀀。</body></html>".as_bytes();
    let first = header(6, old.len(), &[(121, &3u32.to_be_bytes())]);
    let mut second = header(8, new.len(), &[]);
    second[9] = 2;
    let split = "<html><body><h1>新編</h1>".len() + 2;
    let make = |a: &[u8], b: &[u8]| pdb(&[a, old, b"BOUNDARY", b, &new[..split], &new[split..]]);
    fs::write(&path, make(&first, &second)).unwrap();
    assert_eq!(
        import_file(&path).unwrap().document.blocks,
        [Block::heading(1, "新編"), Block::paragraph("𠀀。")]
    );
    for (edition, offset) in [(0, 13), (1, 13), (0, 171), (1, 175)] {
        let mut heads = [first.clone(), second.clone()];
        heads[edition][offset] = 1;
        fs::write(&path, make(&heads[0], &heads[1])).unwrap();
        assert!(import_file(&path).unwrap_err().to_string().contains("DRM"));
    }
    fs::write(&path, pdb(&[&first, old])).unwrap();
    assert!(import_file(&path).is_err());
}

#[test]
fn imprint_follows_linked_index_removal_and_explicit_kindle_boundaries() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("溪山小記.mobi");
    let html = "<html><body><h1>目录</h1><p><a filepos=10>版权页</a></p><p><a filepos=20>卷一</a></p>
        <mbp:pagebreak/><h1>版权页</h1><p>版权所有，侵权必究。</p><h1>卷一</h1><p>溪上。</p>
        <mbp:pagebreak/><p>版权所有。</p><p>ISBN 978-7-1234-5678-9</p>
        <mbp:pagebreak/><h1>版权信息</h1><p>版权所有。</p><p>本章考察古代出版制度。</p></body></html>";
    fs::write(&path, pdb(&[&header(6, html.len(), &[]), html.as_bytes()])).unwrap();
    let result = import_file(&path).unwrap();
    assert_eq!(result.copyright_ranges, [0..2, 4..6]);
    assert_eq!(result.document.blocks[0], Block::heading(1, "版权页"));
    assert_eq!(result.document.blocks[2], Block::heading(1, "卷一"));
    assert_eq!(result.document.blocks[8].text, "本章考察古代出版制度。");
}

fn index(tags: &[u8], entries: &[&[u8]]) -> [Vec<u8>; 2] {
    let mut meta = vec![0; 192];
    meta[..4].copy_from_slice(b"INDX");
    set(&mut meta, 4, 192);
    set(&mut meta, 24, 1);
    let mut data = meta.clone();
    set(&mut meta, 36, entries.len());
    meta.extend_from_slice(b"TAGX\0\0\0\0\0\0\0\x01");
    set(&mut meta, 196, 16 + tags.len());
    meta.extend_from_slice(tags);
    meta.extend_from_slice(&[0, 0, 0, 1]);
    set(&mut data, 24, entries.len());
    let mut offsets = b"IDXT".to_vec();
    for entry in entries {
        offsets.extend_from_slice(&(data.len() as u16).to_be_bytes());
        data.extend_from_slice(entry);
    }
    let end = data.len();
    set(&mut data, 20, end);
    data.extend_from_slice(&offsets);
    [meta, data]
}

#[test]
fn kf8_inserts_fragments_before_decoding_and_excludes_secondary_styles() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("分片.azw3");
    let mut text = "<html><body></body></html><p>閒居</p>".as_bytes().to_vec();
    let end = text.len();
    text.extend_from_slice(b"p { color: red; }");
    let mut head = header(8, text.len(), &[]);
    for (at, value) in [(192, 2), (196, 2), (252, 3), (248, 5), (244, 7)] {
        set(&mut head, at, value);
    }
    let mut flows = vec![0; 28];
    flows[..4].copy_from_slice(b"FDST");
    for (at, value) in [(4, 12), (8, 2), (16, end), (20, end), (24, text.len())] {
        set(&mut flows, at, value);
    }
    let [a, b] = index(&[1, 1, 1, 0, 6, 2, 2, 0], &[&[1, b'0', 3, 129, 128, 154]]);
    let [c, mut d] = index(
        &[3, 1, 1, 0, 6, 2, 2, 0],
        &[&[2, b'1', b'2', 3, 128, 128, 141]],
    );
    let [mut e, f] = index(&[3, 1, 1, 0, 4, 1, 2, 0], &[&[1, b'0', 3, 128, 129]]);
    set(&mut e, 52, 1);
    let mut strings = vec![134];
    strings.extend_from_slice("閒居".as_bytes());
    let make =
        |fragment: &[u8]| pdb(&[&head, &text, &flows, &a, &b, &c, fragment, &e, &f, &strings]);
    fs::write(&path, make(&d)).unwrap();
    assert_eq!(
        import_file(&path).unwrap().document.blocks,
        [Block::heading(2, "閒居")]
    );
    d[193] = b'9';
    fs::write(&path, make(&d)).unwrap();
    assert!(import_file(&path).is_err());
}

#[test]
fn hierarchical_ncx_can_store_parents_before_children() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("樹序.azw3");
    let html = b"<html><body><p>Lake</p><p>Boat</p><p>Forest</p></body></html>";
    let mut head = header(8, html.len(), &[]);
    set(&mut head, 244, 2);
    let [mut meta, data] = index(
        &[1, 1, 1, 0, 3, 1, 2, 0, 4, 1, 4, 0],
        &[
            &[1, b'0', 7, 140, 128, 128],
            &[1, b'1', 7, 162, 133, 128],
            &[1, b'2', 7, 151, 140, 129],
        ],
    );
    set(&mut meta, 52, 1);
    fs::write(
        &path,
        pdb(&[&head, html, &meta, &data, b"\x84Lake\x86Forest\x84Boat"]),
    )
    .unwrap();
    let result = import_file(&path).unwrap();
    assert!(result.warnings.is_empty());
    assert_eq!(
        result.document.blocks,
        [
            Block::heading(1, "Lake"),
            Block::heading(2, "Boat"),
            Block::heading(1, "Forest")
        ]
    );
}

#[test]
fn kf8_navigation_belongs_to_the_articles_not_to_a_preceding_unlinked_list() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("湖上集.azw3");
    let html = "<html><body><h1>目錄</h1><p>尋梅</p><p>登臺</p><mbp:pagebreak/>\
        <p>尋梅</p><p>南岸梅開。</p><p>登臺</p><p>登高望江。</p></body></html>";
    let mut head = header(8, html.len(), &[]);
    set(&mut head, 244, 2);
    let (mut strings, mut entries) = (Vec::new(), Vec::new());
    for (i, name) in ["尋梅", "登臺"].into_iter().enumerate() {
        let pos = html.rfind(&format!("<p>{name}")).unwrap();
        assert!(pos < 128);
        entries.push([
            1,
            b'0' + i as u8,
            7,
            128 + pos as u8,
            128 + strings.len() as u8,
            129,
        ]);
        strings.push(128 + name.len() as u8);
        strings.extend_from_slice(name.as_bytes());
    }
    let [mut meta, data] = index(
        &[1, 1, 1, 0, 3, 1, 2, 0, 4, 1, 4, 0],
        &[&entries[0], &entries[1]],
    );
    set(&mut meta, 52, 1);
    fs::write(
        &path,
        pdb(&[&head, html.as_bytes(), &meta, &data, &strings]),
    )
    .unwrap();
    let result = import_file(&path).unwrap();
    assert!(result.warnings.is_empty());
    assert_eq!(
        result.document.blocks,
        [
            Block::heading(2, "尋梅"),
            Block::paragraph("南岸梅開。"),
            Block::heading(2, "登臺"),
            Block::paragraph("登高望江。"),
        ]
    );
}

#[test]
fn malformed_oversized_nontext_and_unsupported_files_never_open_as_partial_books() {
    let dir = tempdir().unwrap();
    let path = dir.path().join("異常.mobi");
    let image = b"<html><body><img src='1'></body></html>";
    fs::write(&path, pdb(&[&header(6, image.len(), &[]), image])).unwrap();
    assert!(matches!(import_file(&path), Err(ImportError::Empty)));
    fs::write(&path, vec![0; 128]).unwrap();
    assert!(import_file(&path)
        .unwrap_err()
        .to_string()
        .contains("不支持"));
    let mut bad = header(6, 4, &[]);
    bad[1] = 2;
    fs::write(&path, pdb(&[&bad, &[0x80, 0x30]])).unwrap();
    assert!(import_file(&path).is_err());
    let too_large = header(6, 128 * 1024 * 1024 + 1, &[]);
    fs::write(&path, pdb(&[&too_large, image])).unwrap();
    assert!(matches!(import_file(&path), Err(ImportError::TooLarge)));
    fs::File::create(&path)
        .unwrap()
        .set_len(256 * 1024 * 1024 + 1)
        .unwrap();
    assert!(matches!(import_file(&path), Err(ImportError::TooLarge)));
}
