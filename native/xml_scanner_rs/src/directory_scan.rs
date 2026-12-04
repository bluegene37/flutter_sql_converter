use std::collections::HashSet;
use std::fs::{self, File};
use std::io::Read;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};

use memchr::memmem;
use rayon::prelude::*;
use serde::Serialize;

use crate::fingerprint::{compute_fingerprint_from_entries, list_xml_files};

const CHUNK_SIZE: usize = 64 * 1024;
const MAX_TAG_CARRY: usize = 64 * 1024;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct ScannedFileEntry {
    pub filename: String,
    pub has_tables: bool,
    pub cloud_evicted: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct DirectoryScanOutput {
    pub fingerprint: String,
    pub files: Vec<ScannedFileEntry>,
    pub program_order: Vec<String>,
    pub skipped_cloud_files: usize,
}

struct Needles {
    lnk: memmem::Finder<'static>,
    sql_form: memmem::Finder<'static>,
    sql_val_dq: memmem::Finder<'static>,
    sql_val_sq: memmem::Finder<'static>,
    db_tag: memmem::Finder<'static>,
    data_obj_tag: memmem::Finder<'static>,
    obj_attr: memmem::Finder<'static>,
}

impl Needles {
    fn new() -> Self {
        Self {
            lnk: memmem::Finder::new(b"<LNK "),
            sql_form: memmem::Finder::new(b"<SQL_FORM"),
            sql_val_dq: memmem::Finder::new(b"<SQL val=\"Y\""),
            sql_val_sq: memmem::Finder::new(b"<SQL val='Y'"),
            db_tag: memmem::Finder::new(b"<DB"),
            data_obj_tag: memmem::Finder::new(b"<DataObject"),
            obj_attr: memmem::Finder::new(b"obj=\""),
        }
    }
}

#[inline]
fn is_ws(b: u8) -> bool {
    matches!(b, b' ' | b'\t' | b'\n' | b'\r' | 0x0b | 0x0c)
}

/// Checks whether a `<DB` or `<DataObject` tag in `buf` has a closing `>` and an
/// `obj="..."` attribute whose value is non-empty and not `"0"`.
/// Returns `Ok(true)` if a valid table reference is found, `Ok(false)` if not,
/// or `Err(tag_start)` if a matching `<DB`/`<DataObject` tag started near the end
/// of `buf` without a closing `>` yet (needed across 64 KB chunks).
fn scan_db_tags(buf: &[u8], tag_finder: &memmem::Finder<'_>, tag_len: usize, needles: &Needles) -> Result<bool, usize> {
    let mut offset = 0;
    while let Some(rel) = tag_finder.find(&buf[offset..]) {
        let tag_start = offset + rel;
        let after_name = tag_start + tag_len;
        if after_name >= buf.len() {
            return Err(tag_start);
        }
        if !is_ws(buf[after_name]) {
            offset = after_name;
            continue;
        }
        let Some(gt_rel) = memchr::memchr(b'>', &buf[after_name..]) else {
            return Err(tag_start);
        };
        let tag_end = after_name + gt_rel;
        let attrs = &buf[after_name..tag_end];

        let mut attr_off = 0;
        while let Some(obj_rel) = needles.obj_attr.find(&attrs[attr_off..]) {
            let val_start = attr_off + obj_rel + 5; // past `obj="`
            if let Some(q_rel) = memchr::memchr(b'"', &attrs[val_start..]) {
                let val = &attrs[val_start..val_start + q_rel];
                if !val.is_empty() && val != b"0" {
                    return Ok(true);
                }
                attr_off = val_start + q_rel + 1;
            } else {
                break;
            }
        }
        offset = tag_end + 1;
    }
    Ok(false)
}

/// Streams a single XML file in 64 KB chunks and returns `true` on the first
/// sign of database usage, matching `main_view.dart`'s `_scanSourceDirectory`.
/// Returns `true` on read errors so unreadable files stay visible in the list.
pub fn file_has_tables(path: &Path) -> bool {
    let needles = Needles::new();
    file_has_tables_with_needles(path, &needles)
}

fn file_has_tables_with_needles(path: &Path, needles: &Needles) -> bool {
    let Ok(mut file) = File::open(path) else {
        return true;
    };

    let mut buf = Vec::with_capacity(CHUNK_SIZE + 4096);
    let mut tmp = [0u8; CHUNK_SIZE];
    let mut carry_len = 0usize;

    loop {
        buf.truncate(carry_len);
        let n = match file.read(&mut tmp) {
            Ok(0) => {
                // Validate full buffer UTF-8 only matters if Dart threw; quick check:
                // still check whatever remained in buf at EOF.
                if !buf.is_empty() && check_buffer_for_tables(&buf, needles, true).unwrap_or(false) {
                    return true;
                }
                return false;
            }
            Ok(n) => n,
            Err(_) => return true,
        };
        buf.extend_from_slice(&tmp[..n]);

        match check_buffer_for_tables(&buf, needles, false) {
            Ok(true) => return true,
            Ok(false) => {
                // Keep enough trailing bytes so split tags like `<SQL val="Y"` or `<DB` are not missed.
                let keep = buf.len().min(32);
                let start = buf.len() - keep;
                buf.copy_within(start.., 0);
                carry_len = keep;
            }
            Err(tag_start) => {
                let keep = (buf.len() - tag_start).max(buf.len().min(32));
                if keep <= MAX_TAG_CARRY {
                    let start = buf.len() - keep;
                    buf.copy_within(start.., 0);
                    carry_len = keep;
                } else {
                    let keep = buf.len().min(32);
                    let start = buf.len() - keep;
                    buf.copy_within(start.., 0);
                    carry_len = keep;
                }
            }
        }
    }
}

fn check_buffer_for_tables(buf: &[u8], needles: &Needles, is_eof: bool) -> Result<bool, usize> {
    if needles.lnk.find(buf).is_some()
        || needles.sql_form.find(buf).is_some()
        || needles.sql_val_dq.find(buf).is_some()
        || needles.sql_val_sq.find(buf).is_some()
    {
        return Ok(true);
    }

    let mut pending_tag: Option<usize> = None;

    match scan_db_tags(buf, &needles.db_tag, 3, needles) {
        Ok(true) => return Ok(true),
        Ok(false) => {}
        Err(pos) => {
            if !is_eof {
                pending_tag = Some(pos);
            }
        }
    }

    match scan_db_tags(buf, &needles.data_obj_tag, 11, needles) {
        Ok(true) => return Ok(true),
        Ok(false) => {}
        Err(pos) => {
            if !is_eof {
                pending_tag = Some(pending_tag.map_or(pos, |p| p.min(pos)));
            }
        }
    }

    if let Some(pos) = pending_tag {
        Err(pos)
    } else {
        Ok(false)
    }
}

/// Extracts ordered program IDs from `<Program>\s*<Header\s+[^>]*?id="([^"]+)"`.
pub fn parse_program_headers_bytes(bytes: &[u8]) -> Vec<String> {
    if std::str::from_utf8(bytes).is_err() {
        return Vec::new();
    }

    let prog_finder = memmem::Finder::new(b"<Program>");
    let id_finder = memmem::Finder::new(b"id=\"");
    let mut order = Vec::new();
    let mut seen = HashSet::new();
    let mut offset = 0;

    while let Some(rel) = prog_finder.find(&bytes[offset..]) {
        let mut pos = offset + rel + 9; // after `<Program>`
        while pos < bytes.len() && is_ws(bytes[pos]) {
            pos += 1;
        }
        if !bytes[pos..].starts_with(b"<Header") {
            offset = offset + rel + 9;
            continue;
        }
        let after_hdr = pos + 7;
        if after_hdr >= bytes.len() || !is_ws(bytes[after_hdr]) {
            offset = after_hdr;
            continue;
        }
        let Some(gt_rel) = memchr::memchr(b'>', &bytes[after_hdr..]) else {
            break;
        };
        let attrs = &bytes[after_hdr..after_hdr + gt_rel];
        if let Some(id_rel) = id_finder.find(attrs) {
            let val_start = id_rel + 4;
            if let Some(q_rel) = memchr::memchr(b'"', &attrs[val_start..]) {
                let id_bytes = &attrs[val_start..val_start + q_rel];
                if !id_bytes.is_empty() {
                    let id_str = String::from_utf8_lossy(id_bytes).into_owned();
                    if seen.insert(id_str.clone()) {
                        order.push(id_str);
                    }
                }
            }
        }
        offset = after_hdr + gt_rel + 1;
    }

    order
}

fn load_program_order(dir_path: &Path) -> Vec<String> {
    let mut candidates = vec![
        dir_path.join("ProgramHeaders.xml"),
        dir_path.join("source").join("ProgramHeaders.xml"),
    ];
    if let Some(parent) = dir_path.parent() {
        candidates.push(parent.join("ProgramHeaders.xml"));
    }

    for candidate in candidates {
        if let Ok(bytes) = fs::read(&candidate) {
            let order = parse_program_headers_bytes(&bytes);
            if !order.is_empty() {
                return order;
            }
        }
    }
    Vec::new()
}

pub fn scan_directory(
    dir_path: &Path,
    progress_done: Option<&AtomicU64>,
    progress_total: Option<&AtomicU64>,
) -> Option<DirectoryScanOutput> {
    let entries = list_xml_files(dir_path)?;
    let fingerprint = compute_fingerprint_from_entries(dir_path, &entries, 1, true);

    if let Some(total) = progress_total {
        total.store(entries.len() as u64, Ordering::Relaxed);
    }

    let needles = Needles::new();
    let files: Vec<ScannedFileEntry> = entries
        .par_iter()
        .map(|entry| {
            let (has_tables, cloud_evicted) = if entry.is_dataless {
                (true, true)
            } else {
                (file_has_tables_with_needles(&entry.path, &needles), false)
            };
            if let Some(done) = progress_done {
                done.fetch_add(1, Ordering::Relaxed);
            }
            ScannedFileEntry {
                filename: entry.filename.clone(),
                has_tables,
                cloud_evicted,
            }
        })
        .collect();

    let skipped_cloud_files = files.iter().filter(|f| f.cloud_evicted).count();
    let program_order = if files.is_empty() {
        Vec::new()
    } else {
        load_program_order(dir_path)
    };

    Some(DirectoryScanOutput {
        fingerprint,
        files,
        program_order,
        skipped_cloud_files,
    })
}
