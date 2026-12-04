// Gene - Dec, 4, 2026: Generate Dart @Native bindings from src/xml_scanner.h.
import 'dart:io';

import 'package:ffigen/ffigen.dart';

void main() {
  final packageRoot = Platform.script.resolve('../');
  final entryHeader = packageRoot.resolve('src/xml_scanner.h');
  final dartFile = packageRoot.resolve('lib/src/native/xml_scanner.g.dart');

  FfiGenerator(
    headers: Headers(entryPoints: [entryHeader]),
    functions: Functions.includeSet({
      'xml_scanner_version',
      'xml_scanner_free_string',
      'xml_scanner_fingerprint',
      'xml_scanner_scan_directory',
      'xml_scanner_scan_relationships',
      'xml_scanner_scan_program_xml',
      'xml_scanner_parse_data_sources_file',
    }),
    output: Output(
      dartFile: dartFile,
      format: true,
      style: const NativeExternalBindings(
        assetId: 'package:flutter_sql_converter/src/native/xml_scanner.g.dart',
      ),
      preamble: '''
// AUTO-GENERATED FILE - DO NOT EDIT.
// Generated via ffigen from src/xml_scanner.h.
// To regenerate: dart run tool/ffigen.dart

// ignore_for_file: type=lint, unused_import, unused_element
''',
    ),
  ).generate();
}
