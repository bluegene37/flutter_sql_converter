pub mod datasources_scan;
pub mod directory_scan;
pub mod fingerprint;
pub mod relationship_scan;

use std::ffi::{CStr, CString};
use std::os::raw::c_char;
use std::panic::catch_unwind;
use std::path::Path;
use std::ptr;
use std::sync::atomic::AtomicU64;

const ABI_VERSION: i32 = 1;

unsafe fn cstr_to_str<'a>(ptr: *const c_char) -> Option<&'a str> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: Caller passes a valid null-terminated UTF-8 C string.
    unsafe { CStr::from_ptr(ptr) }.to_str().ok()
}

unsafe fn atomic_opt<'a>(ptr: *mut u64) -> Option<&'a AtomicU64> {
    if ptr.is_null() {
        return None;
    }
    // SAFETY: Caller passes a pointer to an initialized, aligned u64 valid for the duration of the FFI call.
    Some(unsafe { AtomicU64::from_ptr(ptr) })
}

fn to_c_string(s: String) -> *mut c_char {
    match CString::new(s) {
        Ok(cs) => cs.into_raw(),
        Err(_) => ptr::null_mut(),
    }
}

#[no_mangle]
pub extern "C" fn xml_scanner_version() -> i32 {
    ABI_VERSION
}

/// Frees a C string previously returned by this library.
///
/// # Safety
/// `ptr` must be null or a pointer returned by one of the `xml_scanner_*`
/// functions in this library and must not be freed more than once.
#[no_mangle]
pub unsafe extern "C" fn xml_scanner_free_string(ptr: *mut c_char) {
    if ptr.is_null() {
        return;
    }
    // SAFETY: `ptr` was created with `CString::into_raw` by this library.
    drop(unsafe { CString::from_raw(ptr) });
}

/// Computes the directory fingerprint string, or null on invalid input.
///
/// # Safety
/// `dir_path` must be a valid null-terminated UTF-8 string or null.
#[no_mangle]
pub unsafe extern "C" fn xml_scanner_fingerprint(
    dir_path: *const c_char,
    format_version: i32,
    include_parent_program_headers: i32,
) -> *mut c_char {
    let result = catch_unwind(|| {
        // SAFETY: Checked for null inside helper.
        let dir = unsafe { cstr_to_str(dir_path) }?;
        let fp = fingerprint::compute_fingerprint(
            Path::new(dir),
            format_version,
            include_parent_program_headers != 0,
        );
        Some(to_c_string(fp))
    });
    result.ok().flatten().unwrap_or(ptr::null_mut())
}

/// Scans all `.xml` files in `dir_path` in parallel and returns JSON.
///
/// # Safety
/// `dir_path` must be a valid null-terminated UTF-8 string.
/// `progress_done` and `progress_total` must be null or aligned `u64` pointers
/// that outlive this call.
#[no_mangle]
pub unsafe extern "C" fn xml_scanner_scan_directory(
    dir_path: *const c_char,
    progress_done: *mut u64,
    progress_total: *mut u64,
) -> *mut c_char {
    let done_addr = progress_done as usize;
    let total_addr = progress_total as usize;
    let result = catch_unwind(|| {
        // SAFETY: Checked for null inside helper.
        let dir = unsafe { cstr_to_str(dir_path) }?;
        // SAFETY: Pointers remain valid across the synchronous FFI call.
        let done = unsafe { atomic_opt(done_addr as *mut u64) };
        // SAFETY: Pointers remain valid across the synchronous FFI call.
        let total = unsafe { atomic_opt(total_addr as *mut u64) };
        let output = directory_scan::scan_directory(Path::new(dir), done, total)?;
        let json = serde_json::to_string(&output).ok()?;
        Some(to_c_string(json))
    });
    result.ok().flatten().unwrap_or(ptr::null_mut())
}

/// Scans all `Prg_*.xml` files in `dir_path` in parallel for table relationships.
///
/// # Safety
/// `dir_path` must be a valid null-terminated UTF-8 string.
/// `progress_done` and `progress_total` must be null or aligned `u64` pointers
/// that outlive this call.
#[no_mangle]
pub unsafe extern "C" fn xml_scanner_scan_relationships(
    dir_path: *const c_char,
    progress_done: *mut u64,
    progress_total: *mut u64,
) -> *mut c_char {
    let done_addr = progress_done as usize;
    let total_addr = progress_total as usize;
    let result = catch_unwind(|| {
        // SAFETY: Checked for null inside helper.
        let dir = unsafe { cstr_to_str(dir_path) }?;
        // SAFETY: Pointers remain valid across the synchronous FFI call.
        let done = unsafe { atomic_opt(done_addr as *mut u64) };
        // SAFETY: Pointers remain valid across the synchronous FFI call.
        let total = unsafe { atomic_opt(total_addr as *mut u64) };
        let output = relationship_scan::scan_relationships_dir(Path::new(dir), done, total)?;
        let json = serde_json::to_string(&output).ok()?;
        Some(to_c_string(json))
    });
    result.ok().flatten().unwrap_or(ptr::null_mut())
}

/// Scans an in-memory XML string for program relationships (JSON).
///
/// # Safety
/// `xml_utf8` and `fallback_name` must be valid null-terminated UTF-8 strings.
#[no_mangle]
pub unsafe extern "C" fn xml_scanner_scan_program_xml(
    xml_utf8: *const c_char,
    fallback_name: *const c_char,
) -> *mut c_char {
    let result = catch_unwind(|| {
        // SAFETY: Checked for null inside helper.
        let xml = unsafe { cstr_to_str(xml_utf8) }?;
        // SAFETY: Checked for null inside helper.
        let fallback = unsafe { cstr_to_str(fallback_name) }?;
        let (program_name, relationships) =
            relationship_scan::scan_program_bytes(xml.as_bytes(), fallback);
        let output = relationship_scan::SingleProgramRelScan {
            program_name,
            relationships,
        };
        let json = serde_json::to_string(&output).ok()?;
        Some(to_c_string(json))
    });
    result.ok().flatten().unwrap_or(ptr::null_mut())
}

/// Parses `DataSources.xml` at `file_path` and returns raw table definitions JSON.
///
/// # Safety
/// `file_path` must be a valid null-terminated UTF-8 string.
#[no_mangle]
pub unsafe extern "C" fn xml_scanner_parse_data_sources_file(
    file_path: *const c_char,
) -> *mut c_char {
    let result = catch_unwind(|| {
        // SAFETY: Checked for null inside helper.
        let path = unsafe { cstr_to_str(file_path) }?;
        let tables = datasources_scan::parse_data_sources_file(Path::new(path))?;
        let json = serde_json::to_string(&tables).ok()?;
        Some(to_c_string(json))
    });
    result.ok().flatten().unwrap_or(ptr::null_mut())
}

#[cfg(test)]
mod tests {
    use super::*;
    use std::collections::HashSet;
    use std::fs;
    use std::time::{SystemTime, UNIX_EPOCH};

    fn temp_dir(name: &str) -> std::path::PathBuf {
        let nanos = SystemTime::now()
            .duration_since(UNIX_EPOCH)
            .unwrap()
            .as_nanos();
        let dir = std::env::temp_dir().join(format!("xml_scanner_rs_{name}_{nanos}"));
        fs::create_dir_all(&dir).unwrap();
        dir
    }

    #[test]
    fn directory_has_tables_variants_and_chunk_boundary() {
        let dir = temp_dir("has_tables");
        let p_zero = dir.join("Prg_1.xml");
        let p_valid = dir.join("Prg_2.xml");
        let p_data_obj = dir.join("Prg_3.xml");
        let p_lnk = dir.join("Prg_4.xml");
        let p_sql_form = dir.join("Prg_5.xml");
        let p_sql_dq = dir.join("Prg_6.xml");
        let p_sql_sq = dir.join("Prg_7.xml");
        let p_boundary = dir.join("Prg_8.xml");

        fs::write(&p_zero, r#"<Application><DB obj="0"/></Application>"#).unwrap();
        fs::write(&p_valid, r#"<Application><DB comp="-1" obj="5"/></Application>"#).unwrap();
        fs::write(&p_data_obj, r#"<Application><DataObject comp="3" obj="9"/></Application>"#).unwrap();
        fs::write(&p_lnk, r#"<Application><LNK Mode="O"/></Application>"#).unwrap();
        fs::write(&p_sql_form, r#"<Application><SQL_FORM/></Application>"#).unwrap();
        fs::write(&p_sql_dq, r#"<Application><SQL val="Y"/></Application>"#).unwrap();
        fs::write(&p_sql_sq, r#"<Application><SQL val='Y'/></Application>"#).unwrap();

        // Span `<DB ... obj="42"/>` right across the 64 KB chunk boundary.
        let mut big = vec![b' '; 65533];
        big.extend_from_slice(br#"<DB comp="-1" obj="42"/>"#);
        fs::write(&p_boundary, big).unwrap();

        assert!(!directory_scan::file_has_tables(&p_zero));
        assert!(directory_scan::file_has_tables(&p_valid));
        assert!(directory_scan::file_has_tables(&p_data_obj));
        assert!(directory_scan::file_has_tables(&p_lnk));
        assert!(directory_scan::file_has_tables(&p_sql_form));
        assert!(directory_scan::file_has_tables(&p_sql_dq));
        assert!(directory_scan::file_has_tables(&p_sql_sq));
        assert!(directory_scan::file_has_tables(&p_boundary));

        let _ = fs::remove_dir_all(&dir);
    }

    #[test]
    fn program_headers_order_deduplicates_preserving_first_seen() {
        let xml = br#"
<Application>
  <Program><Header id="10" name="A"/></Program>
  <Program>
    <Header Description="B" id="2"/>
  </Program>
  <Program><Header id="10" name="Dup"/></Program>
</Application>"#;
        let order = directory_scan::parse_program_headers_bytes(xml);
        assert_eq!(order, vec!["10".to_string(), "2".to_string()]);
    }

    #[test]
    fn relationship_scan_matches_dart_semantics() {
        let xml = r#"
<Application><ProgramsRepository><Programs>
  <Task MainProgram="N">
    <Header Description="  Batch &amp; Reprice  " id="99"/>
    <Information><DB comp="-1" obj="1"/></Information>
    <TaskLogic>
      <LogicUnit id="1">
        <LogicLines>
          <LogicLine><DATAVIEW_SRC IDX="2" Type="M"/></LogicLine>
          <LogicLine><Select FieldID="1"><Column val="7"/><Type val="R"/><IsParameter val="N"/></Select></LogicLine>
          <LogicLine><LNK Mode="O"><DB comp="3" obj="5"/></LNK></LogicLine>
          <LogicLine><Select FieldID="2"><Column val="3"/><Type val="R"/><IsParameter val="N"/><Locate MAX="1"/></Select></LogicLine>
          <LogicLine><END_LINK/></LogicLine>
          <LogicLine><Select FieldID="3"><Column val="4"/><Type val="R"/><IsParameter val="N"/><Locate MIN="2"/></Select></LogicLine>
          <LogicLine><Select FieldID="4"><Column val="9"/><Type val="R"/><IsParameter val="N"/><Locate MAX="3"/></Select></LogicLine>
          <LogicLine><Select FieldID="5"><Column val="8"/><Type val="V"/><IsParameter val="N"/></Select></LogicLine>
          <LogicLine><Select FieldID="6"><Column val="10"/><Type val="R"/><IsParameter val="Y"/><Locate MAX="1"/></Select></LogicLine>
        </LogicLines>
      </LogicUnit>
    </TaskLogic>
    <Expressions>
      <Expression id="9"><ExpSyntax val="{0,1}"/></Expression>
      <Expression id="8"><ExpSyntax val="{0,1}"/></Expression>
      <Expression id="7"><ExpSyntax val="{0,1}+1"/></Expression>
    </Expressions>
    <Task>
      <Header Description="Subtask" id="2"/>
      <Resource><DB><DataObject comp="-1" obj="11"/></DB></Resource>
      <TaskLogic>
        <LogicUnit>
          <LogicLines>
            <LogicLine><Select FieldID="1"><Column val="2"/><Type val="R"/><IsParameter val="N"/></Select></LogicLine>
            <LogicLine><LNK Mode="O"><DB><DataObject comp="2" obj="12"/></DB></LNK></LogicLine>
            <LogicLine><Select FieldID="2"><Column val="5"/><Type val="R"/><IsParameter val="N"/><Locate MIN="1"/></Select></LogicLine>
          </LogicLines>
        </LogicUnit>
      </TaskLogic>
      <Expressions>
        <Expression><ExpSyntax val="{0,1}"/></Expression>
      </Expressions>
    </Task>
  </Task>
</Programs></ProgramsRepository></Application>"#;

        let (name, rels) = relationship_scan::scan_program_bytes(xml.as_bytes(), "Prg_99.xml");
        assert_eq!(name, "Batch & Reprice");
        let set: HashSet<String> = rels.into_iter().collect();
        let expected: HashSet<String> = [
            "1\u{0001}7\u{0001}3:5\u{0001}3".to_string(),
            "1\u{0001}7\u{0001}1\u{0001}4".to_string(),
            "11\u{0001}2\u{0001}2:12\u{0001}5".to_string(),
        ]
        .into_iter()
        .collect();
        assert_eq!(set, expected);

        let (bad_name, bad_rels) =
            relationship_scan::scan_program_bytes(b"<not valid xml", "Prg_12.xml");
        assert_eq!(bad_name, "Prg_12.xml");
        assert!(bad_rels.is_empty());
    }

    #[test]
    fn datasources_parser_handles_nested_property_list_and_indexes() {
        let xml = br#"<?xml version="1.0" encoding="UTF-8"?>
<Application><DataSourceRepository><DataObjects>
  <DataObject id="7" name="dJobs" PhysicalName="dJobs" data_source="MyFlo">
    <ObjectType val="V"/>
    <Columns>
      <Column id="1" name="jobID">
        <PropertyList model="FIELD">
          <Model attr_obj="FIELD_NUMERIC" obj="12" comp="-1"/>
          <_Whole val="10"/>
          <DbColumnName val="jobID"/>
          <NullAllowed val="Y"/>
          <PropertyList model="CTRL_GUI0">
            <Model attr_obj="FIELD_ALPHA"/>
            <Picture valUnicode="999"/>
          </PropertyList>
        </PropertyList>
      </Column>
      <Column id="9" name="jobStatus">
        <PropertyList model="FIELD">
          <Model attr_obj="FIELD_ALPHA"/>
          <Picture valUnicode="20"/>
          <DbColumnName val="jobStatus"/>
          <_FieldPhysical allowed_null="N"/>
        </PropertyList>
      </Column>
    </Columns>
    <Indexes>
      <Index id="1" name="jobsPk">
        <Mode val="S"/>
        <Primary val="Y"/>
        <Segments>
          <Segment><Column val="1"/><Order val="D"/></Segment>
        </Segments>
      </Index>
      <Index id="2" name="byIsnFallback">
        <Segments>
          <Segment><Column val="9"/><Order val="A"/></Segment>
        </Segments>
      </Index>
    </Indexes>
  </DataObject>
</DataObjects></DataSourceRepository></Application>"#;

        let tables = datasources_scan::parse_data_sources_bytes(xml).unwrap();
        assert_eq!(tables.len(), 1);
        let t = &tables[0];
        assert!(t.is_view);
        assert_eq!(t.columns.len(), 2);
        assert_eq!(t.columns[0].attr_obj, "FIELD_NUMERIC");
        assert_eq!(t.columns[0].whole, 10);
        assert!(t.columns[0].allows_null);
        assert_eq!(t.columns[0].model_obj, "12");
        assert_eq!(t.columns[1].picture, "20");
        assert!(!t.columns[1].allows_null);
        assert!(t.indexes[0].unique);
        assert_eq!(t.indexes[0].segments[0].column_isn, "1");
        assert!(t.indexes[0].segments[0].descending);
        assert!(!t.indexes[1].unique);
        assert_eq!(t.indexes[1].segments[0].column_isn, "9");
    }

    #[test]
    fn fingerprint_handles_parent_program_headers() {
        let root = temp_dir("fp_root");
        let source = root.join("source");
        fs::create_dir_all(&source).unwrap();
        fs::write(source.join("Prg_1.xml"), "<Task/>").unwrap();
        fs::write(root.join("ProgramHeaders.xml"), "<ProgramHeaders/>").unwrap();

        let fp_v1 = fingerprint::compute_fingerprint(&source, 1, true);
        let fp_v2 = fingerprint::compute_fingerprint(&source, 2, false);
        assert!(fp_v1.starts_with("v1:1:"));
        assert!(fp_v2.starts_with("v2:1:"));
        assert_ne!(
            fp_v1.split(':').nth(2).unwrap(),
            fp_v2.split(':').nth(2).unwrap()
        );

        let _ = fs::remove_dir_all(&root);
    }
}
