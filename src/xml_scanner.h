#ifndef XML_SCANNER_H_
#define XML_SCANNER_H_

#include <stdint.h>

// Gene - Dec, 4, 2026: C ABI exposed by native/xml_scanner_rs for ffigen bindings.

int32_t xml_scanner_version(void);
void xml_scanner_free_string(char *ptr);
char *xml_scanner_fingerprint(
    const char *dir_path,
    int32_t format_version,
    int32_t include_parent_program_headers);
char *xml_scanner_scan_directory(
    const char *dir_path,
    uint64_t *progress_done,
    uint64_t *progress_total);
char *xml_scanner_scan_relationships(
    const char *dir_path,
    uint64_t *progress_done,
    uint64_t *progress_total);
char *xml_scanner_scan_program_xml(
    const char *xml_utf8,
    const char *fallback_name);
char *xml_scanner_parse_data_sources_file(const char *file_path);

#endif // XML_SCANNER_H_
