use std::collections::HashSet;
use std::fs;
use std::path::Path;

use quick_xml::events::{BytesStart, Event};
use quick_xml::Reader;
use serde::Serialize;

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RawDataSourceColumn {
    pub id: String,
    pub name: String,
    pub db_name: String,
    pub attr_obj: String,
    pub picture: String,
    pub whole: i32,
    pub dec: i32,
    pub size: i32,
    pub model_obj: String,
    pub model_comp: String,
    pub allows_null: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RawDataSourceIndexSegment {
    pub column_isn: String,
    pub descending: bool,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RawDataSourceIndex {
    pub id: String,
    pub name: String,
    pub unique: bool,
    pub segments: Vec<RawDataSourceIndexSegment>,
}

#[derive(Serialize)]
#[serde(rename_all = "camelCase")]
pub struct RawDataSourceTable {
    pub id: String,
    pub name: String,
    pub physical_name: String,
    pub data_source: String,
    pub is_view: bool,
    pub columns: Vec<RawDataSourceColumn>,
    pub indexes: Vec<RawDataSourceIndex>,
}

struct RawSegmentPos {
    position: usize,
    descending: bool,
}

fn attr_value(e: &BytesStart<'_>, target: &[u8]) -> Option<String> {
    for attr in e.attributes().flatten() {
        if attr.key.as_ref() == target {
            return attr.unescape_value().ok().map(|v| v.into_owned());
        }
    }
    None
}

/// Parses `DataSources.xml` bytes with a streaming pull-parser matching
/// `SchemaService._consumeDataSourceEvents` in `schema_service.dart`.
pub fn parse_data_sources_bytes(bytes: &[u8]) -> Option<Vec<RawDataSourceTable>> {
    if std::str::from_utf8(bytes).is_err() {
        return None;
    }

    let mut reader = Reader::from_reader(bytes);
    reader.config_mut().check_end_names = false;

    let mut tables = Vec::new();

    let mut obj_id: Option<String> = None;
    let mut obj_name = String::new();
    let mut obj_physical = String::new();
    let mut obj_data_source = String::new();
    let mut obj_is_view = false;
    let mut columns: Vec<RawDataSourceColumn> = Vec::new();
    let mut column_ids: HashSet<String> = HashSet::new();
    let mut indexes: Vec<RawDataSourceIndex> = Vec::new();

    let mut column_id: Option<String> = None;
    let mut column_name = String::new();
    let mut column_db_name = String::new();
    let mut column_attr_obj = String::new();
    let mut column_picture = String::new();
    let mut column_whole: i32 = 0;
    let mut column_dec: i32 = 0;
    let mut column_size: i32 = 0;
    let mut column_model_obj = String::new();
    let mut column_model_comp = "-1".to_string();
    let mut column_allows_null = false;

    let mut index_id: Option<String> = None;
    let mut index_name = String::new();
    let mut index_segments: Vec<RawSegmentPos> = Vec::new();
    let mut index_unique = false;
    let mut segment_column_pos: Option<usize> = None;
    let mut segment_descending = false;

    let mut in_columns = false;
    let mut in_segment = false;
    let mut in_indexes = false;
    let mut column_prop_depth: i32 = 0;
    let mut in_field_prop_list = false;

    let flush_table = |tables: &mut Vec<RawDataSourceTable>,
                       obj_id: &mut Option<String>,
                       obj_name: &mut String,
                       obj_physical: &mut String,
                       obj_data_source: &mut String,
                       obj_is_view: &mut bool,
                       columns: &mut Vec<RawDataSourceColumn>,
                       column_ids: &mut HashSet<String>,
                       indexes: &mut Vec<RawDataSourceIndex>| {
        let Some(id) = obj_id.take() else {
            return;
        };
        let name = std::mem::take(obj_name);
        let physical = std::mem::take(obj_physical);
        let ds = std::mem::take(obj_data_source);
        tables.push(RawDataSourceTable {
            id,
            physical_name: if physical.is_empty() {
                name.clone()
            } else {
                physical
            },
            name,
            data_source: ds,
            is_view: *obj_is_view,
            columns: std::mem::take(columns),
            indexes: std::mem::take(indexes),
        });
        *obj_is_view = false;
        column_ids.clear();
    };

    let commit_column = |columns: &mut Vec<RawDataSourceColumn>,
                         column_ids: &mut HashSet<String>,
                         col_id: Option<String>,
                         col_name: &str,
                         col_db_name: &str,
                         col_attr_obj: &str,
                         col_picture: &str,
                         col_whole: i32,
                         col_dec: i32,
                         col_size: i32,
                         col_model_obj: &str,
                         col_model_comp: &str,
                         col_allows_null: bool| {
        let Some(id) = col_id else {
            return;
        };
        if id.is_empty() {
            return;
        }
        column_ids.insert(id.clone());
        columns.push(RawDataSourceColumn {
            id,
            name: col_name.to_string(),
            db_name: col_db_name.to_string(),
            attr_obj: col_attr_obj.to_string(),
            picture: col_picture.to_string(),
            whole: col_whole,
            dec: col_dec,
            size: col_size,
            model_obj: col_model_obj.to_string(),
            model_comp: col_model_comp.to_string(),
            allows_null: col_allows_null,
        });
    };

    loop {
        let (start_elem, is_empty) = match reader.read_event() {
            Ok(Event::Start(e)) => (Some(e), false),
            Ok(Event::Empty(e)) => (Some(e), true),
            Ok(Event::End(e)) => {
                let tag = e.local_name();
                match tag.as_ref() {
                    b"DataObject" => {
                        flush_table(
                            &mut tables,
                            &mut obj_id,
                            &mut obj_name,
                            &mut obj_physical,
                            &mut obj_data_source,
                            &mut obj_is_view,
                            &mut columns,
                            &mut column_ids,
                            &mut indexes,
                        );
                    }
                    b"Columns" => {
                        in_columns = false;
                        column_id = None;
                        column_prop_depth = 0;
                        in_field_prop_list = false;
                    }
                    b"Indexes" => {
                        in_indexes = false;
                        index_id = None;
                    }
                    b"PropertyList" => {
                        if column_id.is_some()
                            && in_columns
                            && !in_segment
                            && column_prop_depth > 0
                        {
                            column_prop_depth -= 1;
                            if column_prop_depth == 0 {
                                in_field_prop_list = false;
                            }
                        }
                    }
                    b"Column" => {
                        if !in_segment && in_columns && column_id.is_some() {
                            commit_column(
                                &mut columns,
                                &mut column_ids,
                                column_id.take(),
                                &column_name,
                                &column_db_name,
                                &column_attr_obj,
                                &column_picture,
                                column_whole,
                                column_dec,
                                column_size,
                                &column_model_obj,
                                &column_model_comp,
                                column_allows_null,
                            );
                            column_prop_depth = 0;
                            in_field_prop_list = false;
                            column_allows_null = false;
                        }
                    }
                    b"Segment" => {
                        if let Some(pos) = segment_column_pos.take() {
                            index_segments.push(RawSegmentPos {
                                position: pos,
                                descending: segment_descending,
                            });
                        }
                        in_segment = false;
                    }
                    b"Index" => {
                        if let Some(id) = index_id.take() {
                            let mut resolved = Vec::with_capacity(index_segments.len());
                            for seg in index_segments.drain(..) {
                                if seg.position >= 1 && seg.position <= columns.len() {
                                    resolved.push(RawDataSourceIndexSegment {
                                        column_isn: columns[seg.position - 1].id.clone(),
                                        descending: seg.descending,
                                    });
                                } else {
                                    let key = seg.position.to_string();
                                    if column_ids.contains(&key) {
                                        resolved.push(RawDataSourceIndexSegment {
                                            column_isn: key,
                                            descending: seg.descending,
                                        });
                                    }
                                }
                            }
                            indexes.push(RawDataSourceIndex {
                                id,
                                name: std::mem::take(&mut index_name),
                                unique: index_unique,
                                segments: resolved,
                            });
                            index_unique = false;
                        }
                    }
                    _ => {}
                }
                continue;
            }
            Ok(Event::Eof) => break,
            Err(_) => return None,
            _ => continue,
        };
        let Some(e) = start_elem else {
            continue;
        };
        let tag = e.local_name();
        let tag_bytes = tag.as_ref();

        let direct_field_props = column_id.is_some()
            && in_columns
            && !in_segment
            && column_prop_depth <= 1
            && (column_prop_depth == 0 || in_field_prop_list);

        match tag_bytes {
            b"DataObject" => {
                flush_table(
                    &mut tables,
                    &mut obj_id,
                    &mut obj_name,
                    &mut obj_physical,
                    &mut obj_data_source,
                    &mut obj_is_view,
                    &mut columns,
                    &mut column_ids,
                    &mut indexes,
                );
                obj_id = attr_value(&e, b"id");
                obj_name = attr_value(&e, b"name").unwrap_or_default();
                obj_physical = attr_value(&e, b"PhysicalName").unwrap_or_default();
                obj_data_source = attr_value(&e, b"data_source").unwrap_or_default();
                obj_is_view = false;
                columns.clear();
                column_ids.clear();
                indexes.clear();
                in_columns = false;
                in_indexes = false;
                in_segment = false;
                column_id = None;
                column_prop_depth = 0;
                in_field_prop_list = false;
                column_allows_null = false;
                index_id = None;
                if is_empty {
                    flush_table(
                        &mut tables,
                        &mut obj_id,
                        &mut obj_name,
                        &mut obj_physical,
                        &mut obj_data_source,
                        &mut obj_is_view,
                        &mut columns,
                        &mut column_ids,
                        &mut indexes,
                    );
                }
            }
            b"ObjectType" => {
                if obj_id.is_some() {
                    obj_is_view = attr_value(&e, b"val").as_deref() == Some("V");
                }
            }
            b"Columns" => {
                if !is_empty {
                    in_columns = true;
                }
            }
            b"Indexes" => {
                if !is_empty {
                    in_indexes = true;
                }
            }
            b"Segment" => {
                if !is_empty {
                    in_segment = true;
                    segment_column_pos = None;
                    segment_descending = false;
                }
            }
            b"Column" => {
                if in_segment {
                    segment_column_pos = attr_value(&e, b"val")
                        .and_then(|v| v.trim().parse::<usize>().ok());
                } else if in_columns {
                    column_id = attr_value(&e, b"id");
                    column_name = attr_value(&e, b"name").unwrap_or_default();
                    column_db_name.clear();
                    column_attr_obj.clear();
                    column_picture.clear();
                    column_whole = 0;
                    column_dec = 0;
                    column_size = 0;
                    column_model_obj.clear();
                    column_model_comp = "-1".to_string();
                    column_allows_null = false;
                    column_prop_depth = 0;
                    in_field_prop_list = false;
                    if is_empty {
                        commit_column(
                            &mut columns,
                            &mut column_ids,
                            column_id.take(),
                            &column_name,
                            &column_db_name,
                            "",
                            "",
                            0,
                            0,
                            0,
                            "",
                            "-1",
                            false,
                        );
                    }
                }
            }
            b"PropertyList" => {
                if column_id.is_some() && in_columns && !in_segment && !is_empty {
                    column_prop_depth += 1;
                    if column_prop_depth == 1 {
                        let kind = attr_value(&e, b"model");
                        in_field_prop_list =
                            kind.is_none() || kind.as_deref() == Some("FIELD");
                    }
                }
            }
            b"DbColumnName" => {
                if direct_field_props {
                    column_db_name = attr_value(&e, b"val")
                        .map(|v| v.trim().to_string())
                        .unwrap_or_default();
                }
            }
            b"Model" => {
                if direct_field_props {
                    column_attr_obj = attr_value(&e, b"attr_obj").unwrap_or_default();
                    column_model_obj = attr_value(&e, b"obj").unwrap_or_default();
                    column_model_comp =
                        attr_value(&e, b"comp").unwrap_or_else(|| "-1".to_string());
                }
            }
            b"Picture" => {
                if direct_field_props {
                    column_picture = attr_value(&e, b"valUnicode")
                        .or_else(|| attr_value(&e, b"val"))
                        .unwrap_or_default();
                }
            }
            b"_Whole" => {
                if direct_field_props {
                    column_whole = attr_value(&e, b"val")
                        .and_then(|v| v.trim().parse::<i32>().ok())
                        .unwrap_or(0);
                }
            }
            b"_Dec" => {
                if direct_field_props {
                    column_dec = attr_value(&e, b"val")
                        .and_then(|v| v.trim().parse::<i32>().ok())
                        .unwrap_or(0);
                }
            }
            b"Size" => {
                if direct_field_props {
                    column_size = attr_value(&e, b"val")
                        .and_then(|v| v.trim().parse::<i32>().ok())
                        .unwrap_or(0);
                }
            }
            b"NullAllowed" => {
                if direct_field_props && attr_value(&e, b"val").as_deref() == Some("Y") {
                    column_allows_null = true;
                }
            }
            b"_FieldPhysical" => {
                if direct_field_props {
                    if let Some(an) = attr_value(&e, b"allowed_null") {
                        if an == "Y" {
                            column_allows_null = true;
                        } else if an == "N" {
                            column_allows_null = false;
                        }
                    }
                }
            }
            b"Order" => {
                if in_segment {
                    segment_descending = attr_value(&e, b"val").as_deref() == Some("D");
                }
            }
            b"Mode" => {
                if index_id.is_some()
                    && !in_segment
                    && in_indexes
                    && attr_value(&e, b"val").as_deref() == Some("S")
                {
                    index_unique = true;
                }
            }
            b"Primary" => {
                if index_id.is_some()
                    && !in_segment
                    && in_indexes
                    && attr_value(&e, b"val").as_deref() == Some("Y")
                {
                    index_unique = true;
                }
            }
            b"Index" => {
                index_id = attr_value(&e, b"id");
                index_name = attr_value(&e, b"name").unwrap_or_default();
                index_segments.clear();
                index_unique = false;
                if is_empty {
                    if let Some(id) = index_id.take() {
                        indexes.push(RawDataSourceIndex {
                            id,
                            name: std::mem::take(&mut index_name),
                            unique: false,
                            segments: Vec::new(),
                        });
                    }
                }
            }
            _ => {}
        }
    }

    flush_table(
        &mut tables,
        &mut obj_id,
        &mut obj_name,
        &mut obj_physical,
        &mut obj_data_source,
        &mut obj_is_view,
        &mut columns,
        &mut column_ids,
        &mut indexes,
    );

    Some(tables)
}

pub fn parse_data_sources_file(file_path: &Path) -> Option<Vec<RawDataSourceTable>> {
    let bytes = fs::read(file_path).ok()?;
    parse_data_sources_bytes(&bytes)
}
