// Gene - Dec, 4, 2026: Differential and unit tests verifying the Rust XML scanner matches Dart outputs.
import 'dart:io';

import 'package:flutter_sql_converter/services/native_xml_scanner.dart';
import 'package:flutter_sql_converter/services/program_cache_service.dart';
import 'package:flutter_sql_converter/services/relationship_scanner_service.dart';
import 'package:flutter_sql_converter/services/schema_service.dart';
import 'package:flutter_test/flutter_test.dart';

Future<String> _dartReferenceFingerprint(
  Directory dir, {
  required int version,
  required bool includeParentHeaders,
}) async {
  final files = await dir
      .list()
      .where((e) => e is File && e.path.toLowerCase().endsWith('.xml'))
      .cast<File>()
      .toList();
  if (files.isEmpty && includeParentHeaders) return '';
  var totalSize = 0;
  var newest = 0;
  for (final file in files) {
    final stat = await file.stat();
    totalSize += stat.size;
    final modified = stat.modified.millisecondsSinceEpoch;
    if (modified > newest) newest = modified;
  }
  if (includeParentHeaders) {
    final parentHeaders = File('${dir.parent.path}/ProgramHeaders.xml');
    if (await parentHeaders.exists()) {
      final stat = await parentHeaders.stat();
      totalSize += stat.size;
      final modified = stat.modified.millisecondsSinceEpoch;
      if (modified > newest) newest = modified;
    }
  }
  return 'v$version:${files.length}:$totalSize:$newest';
}

void main() {
  test('native Rust XML scanner library is compiled and loaded', () {
    expect(NativeXmlScanner.isAvailable, isTrue);
  });

  group('directory scan differential parity', () {
    late Directory rootDir;
    late Directory sourceDir;

    setUp(() async {
      rootDir = await Directory.systemTemp.createTemp('native_dir_scan_');
      sourceDir = Directory('${rootDir.path}/source');
      await sourceDir.create();
    });

    tearDown(() async {
      if (await rootDir.exists()) {
        await rootDir.delete(recursive: true);
      }
    });

    test('matches Dart hasTables rules, ProgramHeaders order, and v1 fingerprint', () async {
      final fixtures = <String, (String content, bool expectedTables)>{
        'Prg_1.xml': ('<Application><DB obj="0"/></Application>', false),
        'Prg_2.xml': ('<Application><DB comp="-1" obj="5"/></Application>', true),
        'Prg_3.xml': ('<Application><DataObject comp="3" obj="9"/></Application>', true),
        'Prg_4.xml': ('<Application><LNK Mode="O"/></Application>', true),
        'Prg_5.xml': ('<Application><SQL_FORM/></Application>', true),
        'Prg_6.xml': ('<Application><SQL val="Y"/></Application>', true),
        'Prg_7.xml': ("<Application><SQL val='Y'/></Application>", true),
        'Prg_8.xml': ('<Application><Task><Header Description="Empty"/></Task></Application>', false),
        'Prg_9.xml': ('${' ' * 65533}<DB comp="-1" obj="42"/>', true),
      };

      for (final entry in fixtures.entries) {
        await File('${sourceDir.path}/${entry.key}').writeAsString(entry.value.$1);
      }
      await File('${rootDir.path}/ProgramHeaders.xml').writeAsString('''
<Application>
  <Program><Header id="9" name="P9"/></Program>
  <Program>
    <Header Description="P2" id="2"/>
  </Program>
  <Program><Header id="9" name="Dup"/></Program>
  <Program><Header id="1" name="P1"/></Program>
</Application>
''');

      final scan = await NativeXmlScanner.scanSourceDirectory(sourceDir.path);
      expect(scan, isNotNull);
      expect(scan!.skippedCloudFiles, 0);
      expect(scan.programOrder, ['9', '2', '1']);

      final byName = {for (final f in scan.files) f.filename: f.hasTables};
      for (final entry in fixtures.entries) {
        expect(byName[entry.key], entry.value.$2, reason: entry.key);
      }

      final expectedV1 = await _dartReferenceFingerprint(
        sourceDir,
        version: 1,
        includeParentHeaders: true,
      );
      expect(scan.fingerprint, expectedV1);
      expect(
        await ProgramCacheService().computeFingerprint(sourceDir.path),
        expectedV1,
      );
    });
  });

  group('relationship scan differential parity', () {
    test('scanProgramRelationshipsSync matches RelationshipScanner.scanProgram across edge cases', () {
      final samples = <String, String>{
        'Prg_10.xml': '''
<Application><ProgramsRepository><Programs>
  <Task MainProgram="N">
    <Header Description="  Job &amp; Entry  " id="10"/>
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
      <Header Description="Nested Subtask" id="2"/>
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
</Programs></ProgramsRepository></Application>''',
        'Prg_11.xml': '<Application><Task><Header id="11"/></Task></Application>',
        'Prg_12.xml': '<not valid xml',
      };

      for (final entry in samples.entries) {
        final dartScan = RelationshipScanner.scanProgram(
          entry.value,
          fallbackName: entry.key,
        );
        final rustScan = NativeXmlScanner.scanProgramRelationshipsSync(
          entry.value,
          entry.key,
        );
        expect(rustScan, isNotNull);
        expect(rustScan!.programName, dartScan.programName, reason: entry.key);
        expect(
          rustScan.relationships.toSet(),
          dartScan.relationships.map((r) => r.encode()).toSet(),
          reason: entry.key,
        );
      }
    });

    test('scanRelationships reports progress and matches v2 fingerprint', () async {
      final dir = await Directory.systemTemp.createTemp('native_rel_scan_');
      addTearDown(() => dir.delete(recursive: true));

      await File('${dir.path}/Prg_1.xml').writeAsString('''
<Application><Task>
  <Header Description="Prog One" id="1"/>
  <Information><DB comp="-1" obj="1"/></Information>
  <TaskLogic><LogicUnit><LogicLines>
    <LogicLine><DATAVIEW_SRC/></LogicLine>
    <LogicLine><Select FieldID="1"><Column val="7"/><Type val="R"/><IsParameter val="N"/></Select></LogicLine>
    <LogicLine><LNK Mode="O"><DB comp="-1" obj="5"/></LNK></LogicLine>
    <LogicLine><Select FieldID="2"><Column val="3"/><Type val="R"/><IsParameter val="N"/><Locate MAX="1"/></Select></LogicLine>
  </LogicLines></LogicUnit></TaskLogic>
  <Expressions><Expression><ExpSyntax val="{0,1}"/></Expression></Expressions>
</Task></Application>''');
      await File('${dir.path}/Prg_2.xml').writeAsString('<broken');

      final progress = <(int, int)>[];
      final res = await NativeXmlScanner.scanRelationships(
        dir.path,
        onProgress: (done, total) => progress.add((done, total)),
      );
      expect(res, isNotNull);
      expect(res!.filesScanned, 2);
      expect(res.filesFailed, 0);
      expect(progress, isNotEmpty);
      expect(progress.last, (2, 2));

      final expectedV2 = await _dartReferenceFingerprint(
        dir,
        version: 2,
        includeParentHeaders: false,
      );
      expect(res.fingerprint, expectedV2);
    });
  });

  group('DataSources.xml differential parity', () {
    test('loadDataSourcesXml via Rust matches Dart parseDataSourcesString including Models.xml', () async {
      final dir = await Directory.systemTemp.createTemp('native_ds_scan_');
      addTearDown(() => dir.delete(recursive: true));

      const modelsXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ModelsRepository><Models>
  <Object id="10">
    <PropertyList model="FIELD">
      <Model attr_obj="FIELD_NUMERIC"/>
      <_Whole val="12"/>
      <_Dec val="3"/>
    </PropertyList>
  </Object>
</Models></ModelsRepository></Application>''';

      const dsXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><DataSourceRepository><DataObjects>
  <DataObject id="7" name="dJobs" PhysicalName="dJobs" data_source="MyFlo">
    <ObjectType val="V"/>
    <Columns>
      <Column id="1" name="jobAmount">
        <PropertyList model="FIELD">
          <Model obj="10" comp="-1"/>
          <DbColumnName val="jobAmount"/>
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
</DataObjects></DataSourceRepository></Application>''';

      await File('${dir.path}/Models.xml').writeAsString(modelsXml);
      final dsFile = File('${dir.path}/DataSources.xml');
      await dsFile.writeAsString(dsXml);

      final nativeSchema = SchemaService();
      await nativeSchema.loadDataSourcesXml(dsFile.path);

      final dartSchema = SchemaService()..parseModelsString(modelsXml);
      dartSchema.parseDataSourcesString(dsXml);

      expect(nativeSchema.tables.keys.toSet(), dartSchema.tables.keys.toSet());
      for (final id in dartSchema.tables.keys) {
        final nt = nativeSchema.tables[id]!;
        final dt = dartSchema.tables[id]!;
        expect(nt.name, dt.name);
        expect(nt.physicalName, dt.physicalName);
        expect(nt.dataSource, dt.dataSource);
        expect(nt.isView, dt.isView);
        expect(nt.columnsInOrder.length, dt.columnsInOrder.length);
        for (var i = 0; i < dt.columnsInOrder.length; i++) {
          final nc = nt.columnsInOrder[i];
          final dc = dt.columnsInOrder[i];
          expect(nc.id, dc.id);
          expect(nc.name, dc.name);
          expect(nc.dbColumnName, dc.dbColumnName);
          expect(nc.sqlType, dc.sqlType);
          expect(nc.allowsNull, dc.allowsNull);
        }
        expect(nt.indexesInOrder.length, dt.indexesInOrder.length);
        for (var i = 0; i < dt.indexesInOrder.length; i++) {
          final ni = nt.indexesInOrder[i];
          final di = dt.indexesInOrder[i];
          expect(ni.id, di.id);
          expect(ni.name, di.name);
          expect(ni.unique, di.unique);
          expect(ni.segments.length, di.segments.length);
          for (var j = 0; j < di.segments.length; j++) {
            expect(ni.segments[j].columnIsn, di.segments[j].columnIsn);
            expect(ni.segments[j].descending, di.segments[j].descending);
          }
        }
      }
    });
  });
}
