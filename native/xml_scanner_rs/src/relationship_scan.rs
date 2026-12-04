use std::collections::{HashMap, HashSet};
use std::fs;
use std::path::Path;
use std::sync::atomic::{AtomicU64, Ordering};

use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;
use rayon::prelude::*;
use serde::Serialize;

use crate::fingerprint::{compute_fingerprint_from_entries, list_xml_files};

const FIELD_SEPARATOR: char = '\u{0001}';

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct SingleProgramRelScan {
    pub program_name: String,
    pub relationships: Vec<String>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RelationshipDirOutput {
    pub fingerprint: String,
    pub files_scanned: usize,
    pub files_failed: usize,
    pub raw: HashMap<String, Vec<String>>,
    pub program_files: HashMap<String, String>,
}

#[derive(Default)]
struct DbNodeCapture {
    db_obj: Option<String>,
    db_comp: Option<String>,
    do_obj: Option<String>,
    do_comp: Option<String>,
    seen_data_object: bool,
}

impl DbNodeCapture {
    fn resolve_table_key(&self) -> String {
        let obj = self
            .db_obj
            .as_deref()
            .or(self.do_obj.as_deref())
            .unwrap_or("");
        if obj.is_empty() || obj == "0" {
            return String::new();
        }
        let comp = self
            .db_comp
            .as_deref()
            .or(self.do_comp.as_deref())
            .unwrap_or("-1");
        if comp.is_empty() || comp == "-1" {
            obj.to_string()
        } else {
            format!("{comp}:{obj}")
        }
    }
}

struct SelectCapture {
    field_id: String,
    column_isn: String,
    field_type: String,
    is_parameter: String,
    locate_max: String,
    locate_min: String,
    seen_column: bool,
    seen_type: bool,
    seen_is_param: bool,
    seen_locate: bool,
}

impl Default for SelectCapture {
    fn default() -> Self {
        Self {
            field_id: String::new(),
            column_isn: String::new(),
            field_type: "U".to_string(),
            is_parameter: "N".to_string(),
            locate_max: String::new(),
            locate_min: String::new(),
            seen_column: false,
            seen_type: false,
            seen_is_param: false,
            seen_locate: false,
        }
    }
}

enum TaskOp {
    DataviewSrc,
    Lnk(String),
    EndLink,
    Select(SelectCapture),
}

struct TaskFrame {
    task_depth: usize,
    is_first_task: bool,
    seen_header: bool,
    seen_info_db: bool,
    in_information: bool,
    in_resource: bool,
    seen_res_db: bool,
    info_db: Option<String>,
    res_db: Option<String>,
    active_db: Option<DbNodeCapture>,
    active_db_depth: usize,

    // First <Expressions> child block only
    seen_expressions_block: bool,
    in_expressions_block: bool,
    expr_position: usize,
    in_expression: bool,
    seen_exp_syntax: bool,
    bare_expr_refs: HashMap<String, String>,

    // TaskLogic -> LogicUnit -> LogicLines -> LogicLine -> op
    in_task_logic: bool,
    in_logic_unit: bool,
    seen_logic_lines: bool,
    in_logic_lines: bool,
    in_logic_line: bool,
    seen_line_op: bool,
    in_lnk: bool,
    lnk_seen_db: bool,
    active_select: Option<SelectCapture>,
    ops: Vec<TaskOp>,
}

impl TaskFrame {
    fn new(task_depth: usize, is_first_task: bool) -> Self {
        Self {
            task_depth,
            is_first_task,
            seen_header: false,
            seen_info_db: false,
            in_information: false,
            in_resource: false,
            seen_res_db: false,
            info_db: None,
            res_db: None,
            active_db: None,
            active_db_depth: 0,
            seen_expressions_block: false,
            in_expressions_block: false,
            expr_position: 0,
            in_expression: false,
            seen_exp_syntax: false,
            bare_expr_refs: HashMap::new(),
            in_task_logic: false,
            in_logic_unit: false,
            seen_logic_lines: false,
            in_logic_lines: false,
            in_logic_line: false,
            seen_line_op: false,
            in_lnk: false,
            lnk_seen_db: false,
            active_select: None,
            ops: Vec::new(),
        }
    }

    fn flush_into(&mut self, program_name: &mut Option<String>, out: &mut HashSet<String>) {
        let _ = program_name;
        let main_table_key = self
            .info_db
            .take()
            .filter(|s| !s.is_empty())
            .or_else(|| self.res_db.take())
            .unwrap_or_default();

        let mut field_sources: HashMap<String, (String, String)> = HashMap::new();
        let mut current_table_key = main_table_key.clone();
        let mut link_stack: Vec<String> = Vec::new();

        for op in self.ops.drain(..) {
            match op {
                TaskOp::DataviewSrc => {
                    current_table_key = main_table_key.clone();
                    link_stack.clear();
                }
                TaskOp::Lnk(linked) => {
                    link_stack.push(current_table_key.clone());
                    if !linked.is_empty() {
                        current_table_key = linked;
                    }
                }
                TaskOp::EndLink => {
                    current_table_key = link_stack
                        .pop()
                        .unwrap_or_else(|| main_table_key.clone());
                }
                TaskOp::Select(sel) => {
                    let is_real = sel.field_type == "R" && sel.is_parameter != "Y";
                    if is_real
                        && !sel.field_id.is_empty()
                        && !sel.column_isn.is_empty()
                        && !current_table_key.is_empty()
                    {
                        field_sources.insert(
                            sel.field_id,
                            (current_table_key.clone(), sel.column_isn.clone()),
                        );
                    }
                    if !sel.seen_locate || !is_real {
                        continue;
                    }
                    let expr_id = if !sel.locate_max.is_empty() {
                        &sel.locate_max
                    } else {
                        &sel.locate_min
                    };
                    if expr_id.is_empty() {
                        continue;
                    }
                    let Some(target_field_id) = self.bare_expr_refs.get(expr_id) else {
                        continue;
                    };
                    let Some((from_table, from_col)) = field_sources.get(target_field_id) else {
                        continue;
                    };
                    let encoded = format!(
                        "{from_table}{FIELD_SEPARATOR}{from_col}{FIELD_SEPARATOR}{current_table_key}{FIELD_SEPARATOR}{}",
                        sel.column_isn
                    );
                    out.insert(encoded);
                }
            }
        }
    }
}

fn attr_value(e: &BytesStart<'_>, target: &[u8]) -> Option<String> {
    for attr in e.attributes().flatten() {
        if attr.key.as_ref() == target {
            return attr.unescape_value().ok().map(|v| v.into_owned());
        }
    }
    None
}

fn parse_bare_field_ref(syntax: &str) -> Option<String> {
    let inner = syntax.strip_prefix("{0,")?.strip_suffix('}')?;
    if !inner.is_empty() && inner.bytes().all(|b| b.is_ascii_digit()) {
        Some(inner.to_string())
    } else {
        None
    }
}

pub fn is_program_filename(filename: &str) -> bool {
    let bytes = filename.as_bytes();
    if bytes.len() < 9 {
        return false;
    }
    if !bytes[..4].eq_ignore_ascii_case(b"Prg_") {
        return false;
    }
    if !bytes[bytes.len() - 4..].eq_ignore_ascii_case(b".xml") {
        return false;
    }
    let digits = &bytes[4..bytes.len() - 4];
    !digits.is_empty() && digits.iter().all(|b| b.is_ascii_digit())
}

fn handle_start(
    e: &BytesStart<'_>,
    elem_depth: usize,
    is_empty: bool,
    seen_first_task: &mut bool,
    program_name: &mut Option<String>,
    task_stack: &mut Vec<TaskFrame>,
) {
    let local = e.local_name();
    let tag = local.as_ref();

    if tag == b"Task" {
        let is_first = !*seen_first_task;
        *seen_first_task = true;
        if !is_empty {
            task_stack.push(TaskFrame::new(elem_depth, is_first));
        }
        return;
    }

    let Some(frame) = task_stack.last_mut() else {
        return;
    };
    let rel = elem_depth - frame.task_depth;

    match rel {
        1 => match tag {
            b"Header" if frame.is_first_task && !frame.seen_header => {
                frame.seen_header = true;
                if let Some(desc) = attr_value(e, b"Description") {
                    let trimmed = desc.trim();
                    if !trimmed.is_empty() {
                        *program_name = Some(trimmed.to_string());
                    }
                }
            }
            b"Information" if !is_empty => {
                frame.in_information = true;
            }
            b"Resource" if !is_empty => {
                frame.in_resource = true;
            }
            b"Expressions" if !frame.seen_expressions_block => {
                frame.seen_expressions_block = true;
                if !is_empty {
                    frame.in_expressions_block = true;
                }
            }
            b"TaskLogic" if !is_empty => {
                frame.in_task_logic = true;
            }
            _ => {}
        },
        2 => {
            if frame.in_information && tag == b"DB" && !frame.seen_info_db {
                frame.seen_info_db = true;
                let cap = DbNodeCapture {
                    db_obj: attr_value(e, b"obj"),
                    db_comp: attr_value(e, b"comp"),
                    ..Default::default()
                };
                if is_empty {
                    let key = cap.resolve_table_key();
                    if !key.is_empty() {
                        frame.info_db = Some(key);
                    }
                } else {
                    frame.active_db = Some(cap);
                    frame.active_db_depth = elem_depth;
                }
            } else if frame.in_resource && tag == b"DB" && !frame.seen_res_db {
                frame.seen_res_db = true;
                let cap = DbNodeCapture {
                    db_obj: attr_value(e, b"obj"),
                    db_comp: attr_value(e, b"comp"),
                    ..Default::default()
                };
                if is_empty {
                    let key = cap.resolve_table_key();
                    if !key.is_empty() {
                        frame.res_db = Some(key);
                    }
                } else {
                    frame.active_db = Some(cap);
                    frame.active_db_depth = elem_depth;
                }
            } else if frame.in_expressions_block && tag == b"Expression" {
                frame.expr_position += 1;
                if !is_empty {
                    frame.in_expression = true;
                    frame.seen_exp_syntax = false;
                }
            } else if frame.in_task_logic && tag == b"LogicUnit" && !is_empty {
                frame.in_logic_unit = true;
                frame.seen_logic_lines = false;
            }
        }
        3 => {
            if frame.active_db.is_some()
                && frame.active_db_depth == elem_depth - 1
                && tag == b"DataObject"
            {
                if let Some(db) = frame.active_db.as_mut() {
                    if !db.seen_data_object {
                        db.seen_data_object = true;
                        db.do_obj = attr_value(e, b"obj");
                        db.do_comp = attr_value(e, b"comp");
                    }
                }
            } else if frame.in_expression && tag == b"ExpSyntax" && !frame.seen_exp_syntax {
                frame.seen_exp_syntax = true;
                if let Some(val) = attr_value(e, b"val") {
                    if let Some(field_ref) = parse_bare_field_ref(&val) {
                        frame
                            .bare_expr_refs
                            .insert(frame.expr_position.to_string(), field_ref);
                    }
                }
            } else if frame.in_logic_unit
                && tag == b"LogicLines"
                && !frame.seen_logic_lines
            {
                frame.seen_logic_lines = true;
                if !is_empty {
                    frame.in_logic_lines = true;
                }
            }
        }
        4 => {
            if frame.in_logic_lines && tag == b"LogicLine" && !is_empty {
                frame.in_logic_line = true;
                frame.seen_line_op = false;
            }
        }
        5 => {
            if frame.in_logic_line && !frame.seen_line_op {
                frame.seen_line_op = true;
                match tag {
                    b"DATAVIEW_SRC" => frame.ops.push(TaskOp::DataviewSrc),
                    b"END_LINK" => frame.ops.push(TaskOp::EndLink),
                    b"LNK" => {
                        if is_empty {
                            frame.ops.push(TaskOp::Lnk(String::new()));
                        } else {
                            frame.in_lnk = true;
                            frame.lnk_seen_db = false;
                        }
                    }
                    b"Select" => {
                        let cap = SelectCapture {
                            field_id: attr_value(e, b"FieldID").unwrap_or_default(),
                            ..Default::default()
                        };
                        if is_empty {
                            frame.ops.push(TaskOp::Select(cap));
                        } else {
                            frame.active_select = Some(cap);
                        }
                    }
                    _ => {}
                }
            }
        }
        6 => {
            if frame.in_lnk && tag == b"DB" && !frame.lnk_seen_db {
                frame.lnk_seen_db = true;
                let cap = DbNodeCapture {
                    db_obj: attr_value(e, b"obj"),
                    db_comp: attr_value(e, b"comp"),
                    ..Default::default()
                };
                if is_empty {
                    frame.ops.push(TaskOp::Lnk(cap.resolve_table_key()));
                } else {
                    frame.active_db = Some(cap);
                    frame.active_db_depth = elem_depth;
                }
            } else if let Some(sel) = frame.active_select.as_mut() {
                match tag {
                    b"Column" if !sel.seen_column => {
                        sel.seen_column = true;
                        sel.column_isn = attr_value(e, b"val").unwrap_or_default();
                    }
                    b"Type" if !sel.seen_type => {
                        sel.seen_type = true;
                        if let Some(v) = attr_value(e, b"val") {
                            sel.field_type = v;
                        }
                    }
                    b"IsParameter" if !sel.seen_is_param => {
                        sel.seen_is_param = true;
                        if let Some(v) = attr_value(e, b"val") {
                            sel.is_parameter = v;
                        }
                    }
                    b"Locate" if !sel.seen_locate => {
                        sel.seen_locate = true;
                        sel.locate_max = attr_value(e, b"MAX").unwrap_or_default();
                        sel.locate_min = attr_value(e, b"MIN").unwrap_or_default();
                    }
                    _ => {}
                }
            }
        }
        7 if frame.in_lnk
            && frame.active_db.is_some()
            && frame.active_db_depth == elem_depth - 1
            && tag == b"DataObject" =>
        {
            if let Some(db) = frame.active_db.as_mut() {
                if !db.seen_data_object {
                    db.seen_data_object = true;
                    db.do_obj = attr_value(e, b"obj");
                    db.do_comp = attr_value(e, b"comp");
                }
            }
        }
        _ => {}
    }
}

fn handle_end(
    tag: &[u8],
    elem_depth: usize,
    program_name: &mut Option<String>,
    task_stack: &mut Vec<TaskFrame>,
    out: &mut HashSet<String>,
) {
    let Some(frame) = task_stack.last_mut() else {
        return;
    };
    if elem_depth == frame.task_depth && tag == b"Task" {
        let mut finished = task_stack.pop().unwrap();
        finished.flush_into(program_name, out);
        return;
    }

    let rel = elem_depth - frame.task_depth;
    match rel {
        1 => match tag {
            b"Information" => frame.in_information = false,
            b"Resource" => frame.in_resource = false,
            b"Expressions" => frame.in_expressions_block = false,
            b"TaskLogic" => frame.in_task_logic = false,
            _ => {}
        },
        2 => {
            if tag == b"DB" && frame.active_db.is_some() && frame.active_db_depth == elem_depth {
                let db = frame.active_db.take().unwrap();
                let key = db.resolve_table_key();
                if frame.in_information {
                    if !key.is_empty() {
                        frame.info_db = Some(key);
                    }
                } else if frame.in_resource && !key.is_empty() {
                    frame.res_db = Some(key);
                }
            } else if tag == b"Expression" && frame.in_expression {
                frame.in_expression = false;
            } else if tag == b"LogicUnit" && frame.in_logic_unit {
                frame.in_logic_unit = false;
            }
        }
        3 => {
            if tag == b"LogicLines" && frame.in_logic_lines {
                frame.in_logic_lines = false;
            }
        }
        4 => {
            if tag == b"LogicLine" && frame.in_logic_line {
                frame.in_logic_line = false;
            }
        }
        5 => {
            if tag == b"LNK" && frame.in_lnk {
                if !frame.lnk_seen_db {
                    frame.ops.push(TaskOp::Lnk(String::new()));
                }
                frame.in_lnk = false;
            } else if tag == b"Select" {
                if let Some(sel) = frame.active_select.take() {
                    frame.ops.push(TaskOp::Select(sel));
                }
            }
        }
        6 if frame.in_lnk
            && tag == b"DB"
            && frame.active_db.is_some()
            && frame.active_db_depth == elem_depth =>
        {
            let db = frame.active_db.take().unwrap();
            frame.ops.push(TaskOp::Lnk(db.resolve_table_key()));
        }
        _ => {}
    }
}

/// Scans one UniPaaS program's UTF-8 XML bytes for Locate-driven relationships.
/// Matches `RelationshipScanner.scanProgram` in `relationship_scanner_service.dart`.
pub fn scan_program_bytes(bytes: &[u8], fallback_name: &str) -> (String, Vec<String>) {
    let mut reader = Reader::from_reader(bytes);
    reader.config_mut().check_end_names = true;

    let mut depth: usize = 0;
    let mut seen_element = false;
    let mut seen_first_task = false;
    let mut program_name: Option<String> = None;
    let mut task_stack: Vec<TaskFrame> = Vec::new();
    let mut out: HashSet<String> = HashSet::new();

    loop {
        match reader.read_event() {
            Ok(Event::Start(ref e)) => {
                seen_element = true;
                depth += 1;
                handle_start(
                    e,
                    depth,
                    false,
                    &mut seen_first_task,
                    &mut program_name,
                    &mut task_stack,
                );
            }
            Ok(Event::Empty(ref e)) => {
                seen_element = true;
                handle_start(
                    e,
                    depth + 1,
                    true,
                    &mut seen_first_task,
                    &mut program_name,
                    &mut task_stack,
                );
            }
            Ok(Event::End(ref e)) => {
                if depth == 0 {
                    return (fallback_name.to_string(), Vec::new());
                }
                let local = e.local_name();
                handle_end(
                    local.as_ref(),
                    depth,
                    &mut program_name,
                    &mut task_stack,
                    &mut out,
                );
                depth -= 1;
            }
            Ok(Event::Eof) => break,
            Err(_) => {
                return (fallback_name.to_string(), Vec::new());
            }
            _ => {}
        }
    }

    if !seen_element || depth != 0 {
        return (fallback_name.to_string(), Vec::new());
    }

    let final_name = program_name.unwrap_or_else(|| fallback_name.to_string());
    let relationships: Vec<String> = out.into_iter().collect();
    (final_name, relationships)
}

pub fn scan_relationships_dir(
    dir_path: &Path,
    progress_done: Option<&AtomicU64>,
    progress_total: Option<&AtomicU64>,
) -> Option<RelationshipDirOutput> {
    let entries = list_xml_files(dir_path)?;
    let fingerprint = compute_fingerprint_from_entries(dir_path, &entries, 2, false);

    let mut prg_entries: Vec<_> = entries
        .into_iter()
        .filter(|e| is_program_filename(&e.filename))
        .collect();
    prg_entries.sort_by(|a, b| a.path.cmp(&b.path));

    let files_scanned = prg_entries.len();
    if let Some(total) = progress_total {
        total.store(files_scanned as u64, Ordering::Relaxed);
    }

    if prg_entries.is_empty() {
        return Some(RelationshipDirOutput {
            fingerprint,
            files_scanned: 0,
            files_failed: 0,
            raw: HashMap::new(),
            program_files: HashMap::new(),
        });
    }

    struct FileRelResult {
        filename: String,
        program_name: String,
        relationships: Vec<String>,
    }

    let per_file: Vec<Option<FileRelResult>> = prg_entries
        .par_iter()
        .map(|entry| {
            let res = match fs::read(&entry.path) {
                Ok(bytes) => {
                    if std::str::from_utf8(&bytes).is_err() {
                        None
                    } else {
                        let (program_name, relationships) =
                            scan_program_bytes(&bytes, &entry.filename);
                        Some(FileRelResult {
                            filename: entry.filename.clone(),
                            program_name,
                            relationships,
                        })
                    }
                }
                Err(_) => None,
            };
            if let Some(done) = progress_done {
                done.fetch_add(1, Ordering::Relaxed);
            }
            res
        })
        .collect();

    let mut raw: HashMap<String, Vec<String>> = HashMap::new();
    let mut raw_seen: HashMap<String, HashSet<String>> = HashMap::new();
    let mut program_files: HashMap<String, String> = HashMap::new();
    let mut files_failed = 0usize;

    for item in per_file {
        match item {
            None => files_failed += 1,
            Some(FileRelResult {
                filename,
                program_name: prog_name,
                relationships: rels,
            }) => {
                if rels.is_empty() {
                    continue;
                }
                program_files.entry(prog_name.clone()).or_insert(filename);
                for rel_key in rels {
                    let seen_set = raw_seen.entry(rel_key.clone()).or_default();
                    if seen_set.insert(prog_name.clone()) {
                        raw.entry(rel_key).or_default().push(prog_name.clone());
                    }
                }
            }
        }
    }

    Some(RelationshipDirOutput {
        fingerprint,
        files_scanned,
        files_failed,
        raw,
        program_files,
    })
}
