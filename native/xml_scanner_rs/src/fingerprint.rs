use std::fs;
use std::path::{Path, PathBuf};
use std::time::{SystemTime, UNIX_EPOCH};

pub struct XmlDirEntry {
    pub path: PathBuf,
    pub filename: String,
    pub size: u64,
    pub modified_ms: i64,
    pub is_dataless: bool,
}

#[cfg(target_os = "macos")]
fn is_dataless_file(meta: &fs::Metadata) -> bool {
    use std::os::macos::fs::MetadataExt;
    const SF_DATALESS: u32 = 0x4000_0000;
    (meta.st_flags() & SF_DATALESS) != 0
}

#[cfg(not(target_os = "macos"))]
fn is_dataless_file(_meta: &fs::Metadata) -> bool {
    false
}

fn ends_with_xml_ci(name: &str) -> bool {
    let bytes = name.as_bytes();
    bytes.len() >= 4 && bytes[bytes.len() - 4..].eq_ignore_ascii_case(b".xml")
}

fn modified_millis(meta: &fs::Metadata) -> i64 {
    meta.modified()
        .ok()
        .map(system_time_to_ms)
        .unwrap_or(0)
}

fn system_time_to_ms(t: SystemTime) -> i64 {
    match t.duration_since(UNIX_EPOCH) {
        Ok(d) => d.as_millis() as i64,
        Err(e) => -(e.duration().as_millis() as i64),
    }
}

/// Lists all `.xml` files directly inside `dir_path`, following symlinks just
/// like Dart's `Directory.list()`. Returns `None` if `dir_path` does not exist
/// or is not a directory.
pub fn list_xml_files(dir_path: &Path) -> Option<Vec<XmlDirEntry>> {
    if !dir_path.is_dir() {
        return None;
    }

    let read_dir = fs::read_dir(dir_path).ok()?;
    let mut entries = Vec::new();

    for item in read_dir.flatten() {
        let os_name = item.file_name();
        let filename = os_name.to_string_lossy();
        if !ends_with_xml_ci(&filename) {
            continue;
        }
        let path = item.path();
        if let Ok(meta) = fs::metadata(&path) {
            if meta.is_file() {
                entries.push(XmlDirEntry {
                    path,
                    filename: filename.into_owned(),
                    size: meta.len(),
                    modified_ms: modified_millis(&meta),
                    is_dataless: is_dataless_file(&meta),
                });
            }
        }
    }

    Some(entries)
}

pub fn compute_fingerprint_from_entries(
    dir_path: &Path,
    entries: &[XmlDirEntry],
    format_version: i32,
    include_parent_program_headers: bool,
) -> String {
    if entries.is_empty() && include_parent_program_headers {
        return String::new();
    }

    let mut total_size: u64 = 0;
    let mut newest: i64 = 0;

    for entry in entries {
        total_size = total_size.saturating_add(entry.size);
        if entry.modified_ms > newest {
            newest = entry.modified_ms;
        }
    }

    if include_parent_program_headers {
        if let Some(parent) = dir_path.parent() {
            let parent_headers = parent.join("ProgramHeaders.xml");
            if let Ok(meta) = fs::metadata(&parent_headers) {
                if meta.is_file() {
                    total_size = total_size.saturating_add(meta.len());
                    let m = modified_millis(&meta);
                    if m > newest {
                        newest = m;
                    }
                }
            }
        }
    }

    format!("v{format_version}:{}:{total_size}:{newest}", entries.len())
}

pub fn compute_fingerprint(
    dir_path: &Path,
    format_version: i32,
    include_parent_program_headers: bool,
) -> String {
    let Some(entries) = list_xml_files(dir_path) else {
        return String::new();
    };
    compute_fingerprint_from_entries(
        dir_path,
        &entries,
        format_version,
        include_parent_program_headers,
    )
}
