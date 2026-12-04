// Gene - Dec, 4, 2026: Native Rust XML scanner wrapper backed by ffigen @Native bindings.
import 'dart:async';
import 'dart:convert';
import 'dart:ffi' as ffi;
import 'dart:isolate';

import 'package:ffi/ffi.dart';

import '../src/native/xml_scanner.g.dart' as bindings;

class NativeScannedFile {
  final String filename;
  final bool hasTables;
  final bool cloudEvicted;

  const NativeScannedFile({
    required this.filename,
    required this.hasTables,
    this.cloudEvicted = false,
  });
}

class NativeDirectoryScanResult {
  final String fingerprint;
  final List<NativeScannedFile> files;
  final List<String> programOrder;
  final int skippedCloudFiles;

  const NativeDirectoryScanResult({
    required this.fingerprint,
    required this.files,
    required this.programOrder,
    this.skippedCloudFiles = 0,
  });
}

class NativeRelationshipScanResult {
  final String fingerprint;
  final int filesScanned;
  final int filesFailed;
  final Map<String, Set<String>> raw;
  final Map<String, String> programFiles;

  const NativeRelationshipScanResult({
    required this.fingerprint,
    required this.filesScanned,
    required this.filesFailed,
    required this.raw,
    required this.programFiles,
  });
}

class NativeRawColumn {
  final String id;
  final String name;
  final String dbName;
  final String attrObj;
  final String picture;
  final int whole;
  final int dec;
  final int size;
  final String modelObj;
  final String modelComp;
  final bool allowsNull;

  const NativeRawColumn({
    required this.id,
    required this.name,
    required this.dbName,
    required this.attrObj,
    required this.picture,
    required this.whole,
    required this.dec,
    required this.size,
    required this.modelObj,
    required this.modelComp,
    required this.allowsNull,
  });
}

class NativeRawIndexSegment {
  final String columnIsn;
  final bool descending;

  const NativeRawIndexSegment({
    required this.columnIsn,
    required this.descending,
  });
}

class NativeRawIndex {
  final String id;
  final String name;
  final bool unique;
  final List<NativeRawIndexSegment> segments;

  const NativeRawIndex({
    required this.id,
    required this.name,
    required this.unique,
    required this.segments,
  });
}

class NativeRawDataSourceTable {
  final String id;
  final String name;
  final String physicalName;
  final String dataSource;
  final bool isView;
  final List<NativeRawColumn> columns;
  final List<NativeRawIndex> indexes;

  const NativeRawDataSourceTable({
    required this.id,
    required this.name,
    required this.physicalName,
    required this.dataSource,
    required this.isView,
    required this.columns,
    required this.indexes,
  });
}

class NativeXmlScanner {
  static bool? _isAvailableCache;

  /// Returns true when the native Rust library is loaded and responds to FFI calls.
  static bool get isAvailable {
    final cached = _isAvailableCache;
    if (cached != null) return cached;
    try {
      _isAvailableCache = bindings.xml_scanner_version() >= 1;
    } catch (_) {
      _isAvailableCache = false;
    }
    return _isAvailableCache!;
  }

  static Future<String?> computeFingerprint(
    String directory, {
    required int formatVersion,
    required bool includeParentProgramHeaders,
  }) async {
    if (!isAvailable) return null;
    final includeFlag = includeParentProgramHeaders ? 1 : 0;
    return Isolate.run(() {
      final dirPtr = directory.toNativeUtf8();
      ffi.Pointer<ffi.Char> resPtr = ffi.nullptr;
      try {
        resPtr = bindings.xml_scanner_fingerprint(
          dirPtr.cast<ffi.Char>(),
          formatVersion,
          includeFlag,
        );
        if (resPtr == ffi.nullptr) return null;
        return resPtr.cast<Utf8>().toDartString();
      } finally {
        calloc.free(dirPtr);
        if (resPtr != ffi.nullptr) {
          bindings.xml_scanner_free_string(resPtr);
        }
      }
    });
  }

  static Future<T?> _runWithProgress<T>(
    void Function(int done, int total)? onProgress,
    Future<T?> Function(int doneAddr, int totalAddr) body,
  ) async {
    ffi.Pointer<ffi.Uint64>? donePtr;
    ffi.Pointer<ffi.Uint64>? totalPtr;
    Timer? timer;
    var lastDone = 0;
    var lastTotal = 0;

    if (onProgress != null) {
      donePtr = calloc<ffi.Uint64>()..value = 0;
      totalPtr = calloc<ffi.Uint64>()..value = 0;
      timer = Timer.periodic(const Duration(milliseconds: 50), (_) {
        final done = donePtr!.value;
        final total = totalPtr!.value;
        if (total > 0 && (done != lastDone || total != lastTotal)) {
          lastDone = done;
          lastTotal = total;
          onProgress(done, total);
        }
      });
    }

    try {
      return await body(donePtr?.address ?? 0, totalPtr?.address ?? 0);
    } finally {
      timer?.cancel();
      if (onProgress != null && totalPtr != null) {
        final finalTotal = totalPtr.value;
        if (finalTotal > 0 && lastDone < finalTotal) {
          onProgress(finalTotal, finalTotal);
        }
      }
      if (donePtr != null) calloc.free(donePtr);
      if (totalPtr != null) calloc.free(totalPtr);
    }
  }

  static Future<NativeDirectoryScanResult?> scanSourceDirectory(
    String directory, {
    void Function(int done, int total)? onProgress,
  }) async {
    if (!isAvailable) return null;
    return _runWithProgress(onProgress, (doneAddr, totalAddr) {
      return Isolate.run(() {
        final dirPtr = directory.toNativeUtf8();
        final doneArg = doneAddr == 0
            ? ffi.nullptr.cast<ffi.Uint64>()
            : ffi.Pointer<ffi.Uint64>.fromAddress(doneAddr);
        final totalArg = totalAddr == 0
            ? ffi.nullptr.cast<ffi.Uint64>()
            : ffi.Pointer<ffi.Uint64>.fromAddress(totalAddr);
        ffi.Pointer<ffi.Char> resPtr = ffi.nullptr;
        try {
          resPtr = bindings.xml_scanner_scan_directory(
            dirPtr.cast<ffi.Char>(),
            doneArg,
            totalArg,
          );
          if (resPtr == ffi.nullptr) return null;
          final rawJson = resPtr.cast<Utf8>().toDartString();
          final decoded = json.decode(rawJson) as Map<String, dynamic>;
          final filesList = (decoded['files'] as List<dynamic>? ?? const [])
              .map((item) {
                final m = item as Map<String, dynamic>;
                return NativeScannedFile(
                  filename: m['filename']?.toString() ?? '',
                  hasTables: m['hasTables'] == true,
                  cloudEvicted: m['cloudEvicted'] == true,
                );
              })
              .toList();
          final orderList =
              (decoded['programOrder'] as List<dynamic>? ?? const [])
                  .map((e) => e.toString())
                  .toList();
          return NativeDirectoryScanResult(
            fingerprint: decoded['fingerprint']?.toString() ?? '',
            files: filesList,
            programOrder: orderList,
            skippedCloudFiles:
                (decoded['skippedCloudFiles'] as num?)?.toInt() ?? 0,
          );
        } finally {
          calloc.free(dirPtr);
          if (resPtr != ffi.nullptr) {
            bindings.xml_scanner_free_string(resPtr);
          }
        }
      });
    });
  }

  static Future<NativeRelationshipScanResult?> scanRelationships(
    String directory, {
    void Function(int done, int total)? onProgress,
  }) async {
    if (!isAvailable) return null;
    return _runWithProgress(onProgress, (doneAddr, totalAddr) {
      return Isolate.run(() {
        final dirPtr = directory.toNativeUtf8();
        final doneArg = doneAddr == 0
            ? ffi.nullptr.cast<ffi.Uint64>()
            : ffi.Pointer<ffi.Uint64>.fromAddress(doneAddr);
        final totalArg = totalAddr == 0
            ? ffi.nullptr.cast<ffi.Uint64>()
            : ffi.Pointer<ffi.Uint64>.fromAddress(totalAddr);
        ffi.Pointer<ffi.Char> resPtr = ffi.nullptr;
        try {
          resPtr = bindings.xml_scanner_scan_relationships(
            dirPtr.cast<ffi.Char>(),
            doneArg,
            totalArg,
          );
          if (resPtr == ffi.nullptr) return null;
          final rawJson = resPtr.cast<Utf8>().toDartString();
          final decoded = json.decode(rawJson) as Map<String, dynamic>;
          final rawMap = <String, Set<String>>{};
          final rawObj = decoded['raw'] as Map<String, dynamic>? ?? const {};
          rawObj.forEach((key, value) {
            rawMap[key] = (value as List<dynamic>)
                .map((e) => e.toString())
                .toSet();
          });
          final progFiles = <String, String>{};
          final pfObj =
              decoded['programFiles'] as Map<String, dynamic>? ?? const {};
          pfObj.forEach((key, value) {
            progFiles[key] = value.toString();
          });
          return NativeRelationshipScanResult(
            fingerprint: decoded['fingerprint']?.toString() ?? '',
            filesScanned: (decoded['filesScanned'] as num?)?.toInt() ?? 0,
            filesFailed: (decoded['filesFailed'] as num?)?.toInt() ?? 0,
            raw: rawMap,
            programFiles: progFiles,
          );
        } finally {
          calloc.free(dirPtr);
          if (resPtr != ffi.nullptr) {
            bindings.xml_scanner_free_string(resPtr);
          }
        }
      });
    });
  }

  static Future<List<NativeRawDataSourceTable>?> parseDataSourcesFile(
    String filePath,
  ) async {
    if (!isAvailable) return null;
    return Isolate.run(() {
      final pathPtr = filePath.toNativeUtf8();
      ffi.Pointer<ffi.Char> resPtr = ffi.nullptr;
      try {
        resPtr = bindings.xml_scanner_parse_data_sources_file(
          pathPtr.cast<ffi.Char>(),
        );
        if (resPtr == ffi.nullptr) return null;
        final rawJson = resPtr.cast<Utf8>().toDartString();
        final list = json.decode(rawJson) as List<dynamic>;
        return list.map((item) {
          final t = item as Map<String, dynamic>;
          final cols = (t['columns'] as List<dynamic>? ?? const []).map((c) {
            final cm = c as Map<String, dynamic>;
            return NativeRawColumn(
              id: cm['id']?.toString() ?? '',
              name: cm['name']?.toString() ?? '',
              dbName: cm['dbName']?.toString() ?? '',
              attrObj: cm['attrObj']?.toString() ?? '',
              picture: cm['picture']?.toString() ?? '',
              whole: (cm['whole'] as num?)?.toInt() ?? 0,
              dec: (cm['dec'] as num?)?.toInt() ?? 0,
              size: (cm['size'] as num?)?.toInt() ?? 0,
              modelObj: cm['modelObj']?.toString() ?? '',
              modelComp: cm['modelComp']?.toString() ?? '-1',
              allowsNull: cm['allowsNull'] == true,
            );
          }).toList();
          final idxs = (t['indexes'] as List<dynamic>? ?? const []).map((ix) {
            final im = ix as Map<String, dynamic>;
            final segs = (im['segments'] as List<dynamic>? ?? const []).map((s) {
              final sm = s as Map<String, dynamic>;
              return NativeRawIndexSegment(
                columnIsn: sm['columnIsn']?.toString() ?? '',
                descending: sm['descending'] == true,
              );
            }).toList();
            return NativeRawIndex(
              id: im['id']?.toString() ?? '',
              name: im['name']?.toString() ?? '',
              unique: im['unique'] == true,
              segments: segs,
            );
          }).toList();
          return NativeRawDataSourceTable(
            id: t['id']?.toString() ?? '',
            name: t['name']?.toString() ?? '',
            physicalName: t['physicalName']?.toString() ?? '',
            dataSource: t['dataSource']?.toString() ?? '',
            isView: t['isView'] == true,
            columns: cols,
            indexes: idxs,
          );
        }).toList();
      } finally {
        calloc.free(pathPtr);
        if (resPtr != ffi.nullptr) {
          bindings.xml_scanner_free_string(resPtr);
        }
      }
    });
  }

  static ({String programName, List<String> relationships})?
  scanProgramRelationshipsSync(String xml, String fallbackName) {
    if (!isAvailable) return null;
    final xmlPtr = xml.toNativeUtf8();
    final fallbackPtr = fallbackName.toNativeUtf8();
    ffi.Pointer<ffi.Char> resPtr = ffi.nullptr;
    try {
      resPtr = bindings.xml_scanner_scan_program_xml(
        xmlPtr.cast<ffi.Char>(),
        fallbackPtr.cast<ffi.Char>(),
      );
      if (resPtr == ffi.nullptr) return null;
      final rawJson = resPtr.cast<Utf8>().toDartString();
      final decoded = json.decode(rawJson) as Map<String, dynamic>;
      final programName = decoded['programName']?.toString() ?? fallbackName;
      final rels = (decoded['relationships'] as List<dynamic>? ?? const [])
          .map((e) => e.toString())
          .toList();
      return (programName: programName, relationships: rels);
    } finally {
      calloc.free(xmlPtr);
      calloc.free(fallbackPtr);
      if (resPtr != ffi.nullptr) {
        bindings.xml_scanner_free_string(resPtr);
      }
    }
  }
}
