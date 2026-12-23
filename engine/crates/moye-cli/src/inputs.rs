use std::collections::HashSet;
use std::fs;
use std::path::{Path, PathBuf};

const FORMATS: &[&str] = &["txt", "epub", "docx", "pdf", "mobi", "azw", "azw3"];
const PACKAGES: &[&str] = &[
    "app",
    "appex",
    "bundle",
    "framework",
    "kext",
    "pkg",
    "plugin",
    "prefpane",
    "xpc",
    "playground",
    "xcodeproj",
    "xcworkspace",
    "docx",
    "epub",
    "key",
    "numbers",
    "pages",
    "photoslibrary",
    "rtfd",
];

fn skip_name(path: &Path) -> bool {
    path.file_name().is_some_and(|name| {
        let bytes = name.as_encoded_bytes();
        bytes.starts_with(b".") || bytes.starts_with(b"~$")
    })
}

fn matches_extension(path: &Path, choices: &[&str]) -> bool {
    path.extension()
        .is_some_and(|ext| choices.iter().any(|s| ext.eq_ignore_ascii_case(s)))
}

#[derive(Default)]
pub struct Inputs {
    pub files: Vec<PathBuf>,
    pub errors: Vec<String>,
    seen: HashSet<PathBuf>,
}

impl Inputs {
    // Resolve only explicit roots. Descendants of a canonical directory have
    // stable keys as long as we don't follow directory links or junctions.
    pub fn scan(roots: Vec<PathBuf>) -> Self {
        let mut inputs = Self::default();
        let mut folders = Vec::new();
        for root in roots {
            if skip_name(&root) {
                continue;
            }
            match root.canonicalize() {
                Ok(path) => inputs.add(path, &mut folders),
                Err(e) => inputs
                    .errors
                    .push(format!("找不到或无法读取 {}：{e}", root.display())),
            }
            while let Some(dir) = folders.pop() {
                let entries = match fs::read_dir(&dir) {
                    Ok(entries) => entries,
                    Err(e) => {
                        inputs.errors.push(format!("{}：{e}", dir.display()));
                        continue;
                    }
                };
                let mut children = Vec::new();
                for entry in entries {
                    match entry {
                        Ok(item) => children.push(item.path()),
                        Err(e) => inputs.errors.push(format!("{}：{e}", dir.display())),
                    }
                }
                children.sort_unstable();
                let first = folders.len();
                for path in children {
                    inputs.add(path, &mut folders);
                }
                // Files first, then visit subfolders in the same sorted order.
                folders[first..].reverse();
            }
        }
        inputs
    }

    fn add(&mut self, path: PathBuf, folders: &mut Vec<PathBuf>) {
        if skip_name(&path) {
            return;
        }
        let metadata = match path.symlink_metadata() {
            Ok(metadata) => metadata,
            Err(e) => {
                self.errors.push(format!("{}：{e}", path.display()));
                return;
            }
        };
        #[cfg(windows)]
        {
            use std::os::windows::fs::MetadataExt;
            // FILE_ATTRIBUTE_HIDDEN and FILE_ATTRIBUTE_REPARSE_POINT.
            if metadata.file_attributes() & (0x02 | 0x400) != 0 {
                return;
            }
        }
        #[cfg(target_os = "macos")]
        {
            use std::os::macos::fs::MetadataExt;
            if metadata.st_flags() & 0x8000 != 0 {
                // UF_HIDDEN
                return;
            }
        }
        let list = if metadata.is_file() && matches_extension(&path, FORMATS) {
            &mut self.files
        } else if metadata.is_dir() && !matches_extension(&path, PACKAGES) {
            folders
        } else {
            return;
        };
        if self.seen.insert(path.clone()) {
            list.push(path);
        }
    }
}
