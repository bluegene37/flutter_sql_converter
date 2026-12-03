import 'dart:io';
import 'package:xml/xml.dart';
import '../models/unipaas_models.dart';
import 'schema_service.dart';

/// Generation marker uniPaaS uses in `{generation,field}` references to mean
/// "a variable of the Main Program" rather than an ancestor task.
const String kGlobalGeneration = '32768';

/// Matches a reference to a Main Program variable, e.g. `{32768,2}`.
final RegExp _globalRefPattern = RegExp('\\{$kGlobalGeneration\\s*,\\s*(\\d+)\\}');

/// A `Locate` or `Range` attached to a dataview field. MIN and MAX hold
/// *expression ids*, not values.
class _FilterSpec {
  final String kind; // 'Locate' or 'Range'
  final String minExpId;
  final String maxExpId;

  _FilterSpec(this.kind, this.minExpId, this.maxExpId);
}

/// One `Select` line of the dataview, captured with the table context that was
/// active where it appeared.
class _SelectRecord {
  final String fieldId; // Select/@FieldID — what {generation,N} references
  final String typeVal; // 'R' real column, 'V' virtual/parameter
  final String colVal; // column ISN when real, ordinal position when virtual
  final bool isParameterFlag;
  final String tableObj; // empty for virtuals
  final String tableAlias; // alias of the table instance in scope
  final int joinIndex; // -1 when the field belongs to the main source
  final String assExpId; // <ASS val> — the field's init/assignment expression
  final String realVarName; // <REAL_VNAME_TXT val> — user-renamed alias
  final bool partOfDataview;
  final List<_FilterSpec> filters;

  _SelectRecord({
    required this.fieldId,
    required this.typeVal,
    required this.colVal,
    required this.isParameterFlag,
    required this.tableObj,
    required this.tableAlias,
    required this.joinIndex,
    required this.assExpId,
    required this.realVarName,
    required this.partOfDataview,
    required this.filters,
  });

  bool get isRealColumn => typeVal == 'R';
}

class _LinkContext {
  final String tableObj;
  final String tableAlias;
  final int joinIndex;
  _LinkContext(this.tableObj, this.tableAlias, this.joinIndex);
}

/// A field of an ancestor task as seen from a descendant. A child task runs
/// once per parent record, so the parent's columns arrive as values rather than
/// as tables the child query can join to.
class _AncestorField {
  final String ref;
  final String sqlType;

  /// Where the value comes from, for the comment on its declaration. Empty for
  /// variables, which are shared rather than passed down.
  final String note;

  _AncestorField(this.ref, this.sqlType, {this.note = ''});
}

class XmlParserService {
  final SchemaService schemaService;
  final Map<String, GlobalVarInfo> _mainProgramGlobals = {};
  // Gene - Dec 4, 2026: Track which source directory loaded _mainProgramGlobals so switching projects reloads cleanly.
  String? _loadedMainProgramDir;

  /// Names handed out for enclosing-task columns during the current program,
  /// mapped to the column they stand for, so two different columns never end
  /// up sharing one name. Reset per program.
  final Map<String, String> _parentRefSources = {};

  XmlParserService(this.schemaService);

  Map<String, GlobalVarInfo> get mainProgramGlobals => _mainProgramGlobals;
  void parseMainProgramGlobals(String xmlString) => _parseMainProgramGlobals(xmlString);

  Future<ParsedProgram?> parseProgramFile(String filePath) async {
    final file = File(filePath);
    if (!await file.exists()) return null;

    final sourceDir = file.parent.path;
    await ensureMainProgramLoaded(sourceDir);

    final xmlString = await file.readAsString();
    return parseProgramString(xmlString, filePath);
  }

  Future<void> ensureMainProgramLoaded(String sourceDir) async {
    if (_mainProgramGlobals.isNotEmpty &&
        (sourceDir.isEmpty || _loadedMainProgramDir == sourceDir)) {
      return;
    }

    final dir = Directory(sourceDir);
    if (await dir.exists()) {
      try {
        final entities = await dir.list().toList();
        for (final entity in entities) {
          if (entity is File) {
            final filename = entity.path.split(Platform.pathSeparator).last.toLowerCase();
            if (filename == 'prg_1.xml' || filename == 'prg_0001.xml' || filename == 'mainprogram.xml') {
              final xmlString = await entity.readAsString();
              _parseMainProgramGlobals(xmlString);
              _loadedMainProgramDir = sourceDir;
              if (_mainProgramGlobals.isNotEmpty) return;
            }
          }
        }
      } catch (_) {}
    }

    final candidates = [
      '$sourceDir/Prg_1.xml',
      '$sourceDir/source/Prg_1.xml',
      '${dir.parent.path}/Prg_1.xml',
      '${dir.parent.path}/source/Prg_1.xml',
    ];

    for (final path in candidates) {
      final file = File(path);
      if (await file.exists()) {
        try {
          final xmlString = await file.readAsString();
          _parseMainProgramGlobals(xmlString);
          _loadedMainProgramDir = sourceDir;
          if (_mainProgramGlobals.isNotEmpty) break;
        } catch (_) {}
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Column typing
  // ---------------------------------------------------------------------------

  String _extractColumnSqlType(XmlElement colNode) {
    final propList = colNode.findElements('PropertyList').firstOrNull;
    if (propList == null) return 'NVARCHAR(255)';

    // Gene - Dec 4, 2026: Resolve field types through Models.xml inheritance when available.
    final modelEl = propList.findElements('Model').firstOrNull;
    return schemaService.resolveFieldSqlType(
      attrObj: modelEl?.getAttribute('attr_obj') ?? '',
      picture: propList.findElements('Picture').firstOrNull?.getAttribute('valUnicode') ??
          propList.findElements('Picture').firstOrNull?.getAttribute('val') ??
          '',
      whole: int.tryParse(propList.findElements('_Whole').firstOrNull?.getAttribute('val') ?? '') ?? 0,
      dec: int.tryParse(propList.findElements('_Dec').firstOrNull?.getAttribute('val') ?? '') ?? 0,
      size: int.tryParse(propList.findElements('Size').firstOrNull?.getAttribute('val') ?? '') ?? 0,
      modelObj: modelEl?.getAttribute('obj') ?? '',
      modelComp: modelEl?.getAttribute('comp') ?? '-1',
    );
  }

  // ---------------------------------------------------------------------------
  // Main Program globals
  // ---------------------------------------------------------------------------

  void _parseMainProgramGlobals(String xmlString) {
    try {
      final doc = XmlDocument.parse(xmlString);
      final mainTask = doc.findAllElements('Task').where((e) {
        return e.getAttribute('MainProgram') == 'Y' ||
            e.findElements('Header').firstOrNull?.getAttribute('Description') == 'Main Program';
      }).firstOrNull ?? doc.findAllElements('Task').firstOrNull;

      if (mainTask == null) return;
      _mainProgramGlobals.clear();

      // Variables of the Main Program, in declaration order.
      final byIsn = <String, GlobalVarInfo>{};
      final byPosition = <String, GlobalVarInfo>{};
      final colNodes = mainTask.findElements('Resource').firstOrNull?.findAllElements('Column');
      if (colNodes != null) {
        int position = 1;
        for (final col in colNodes) {
          final colIsn = col.getAttribute('id') ?? '';
          final rawName = col.getAttribute('name') ?? '';
          if (rawName.isNotEmpty) {
            final info = GlobalVarInfo(
              fieldId: colIsn,
              name: _sanitiseName(rawName),
              sqlType: _extractColumnSqlType(col),
            );
            byPosition[position.toString()] = info;
            if (colIsn.isNotEmpty) byIsn[colIsn] = info;
          }
          position++;
        }
      }

      // {32768,N} addresses a Main Program field by its Select FieldID, so map
      // each FieldID to the variable that Select reads.
      // Gene - Dec 4, 2026: Only walk DataView logic units so Event Handlers (Level=H) and User Functions (Level=F) cannot overwrite globals.
      final allUnits = mainTask.findElements('TaskLogic').firstOrNull?.findElements('LogicUnit') ?? <XmlElement>[];
      var logicUnits = allUnits
          .where((u) => !_isDisabled(u) && !_readCondition(u).alwaysFalse && u.findAllElements('DATAVIEW_SRC').isNotEmpty)
          .toList();
      if (logicUnits.isEmpty) {
        logicUnits = allUnits
            .where((u) =>
                !_isDisabled(u) &&
                !_readCondition(u).alwaysFalse &&
                u.findElements('Level').firstOrNull?.getAttribute('val') == 'R' &&
                u.findElements('Type').firstOrNull?.getAttribute('val') == 'M')
            .toList();
      }
      if (logicUnits.isEmpty) {
        logicUnits = allUnits
            .where((u) => !_isDisabled(u) && !_readCondition(u).alwaysFalse && u.findElements('Level').isEmpty)
            .toList();
      }
      // Gene - Dec 4, 2026: Track only DataView-selected positions so User Function locals (positions 30..115) never pollute globals.
      final selectedPositions = <String>{};
      for (final lu in logicUnits) {
        final logicLines = lu.findElements('LogicLines').firstOrNull?.findElements('LogicLine');
        if (logicLines == null) continue;
        for (final line in logicLines) {
          final selectNode = line.findElements('Select').firstOrNull;
          if (selectNode == null || _isDisabled(selectNode)) continue;
          final typeVal = selectNode.findElements('Type').firstOrNull?.getAttribute('val') ?? 'V';
          if (typeVal == 'R') continue;
          final fieldId = selectNode.getAttribute('FieldID') ?? '';
          final colVal = selectNode.findElements('Column').firstOrNull?.getAttribute('val') ?? '';
          // Virtual selects address the variable list positionally; fall back
          // to the ISN when the position is out of range.
          final info = byPosition[colVal] ?? byIsn[colVal];
          if (fieldId.isNotEmpty && info != null) {
            _mainProgramGlobals[fieldId] = info;
          }
          if (colVal.isNotEmpty) {
            selectedPositions.add(colVal);
          }
        }
      }

      if (selectedPositions.isNotEmpty) {
        for (final position in selectedPositions) {
          final info = byPosition[position];
          if (info != null) {
            _mainProgramGlobals.putIfAbsent(position, () => info);
          }
        }
      } else {
        byPosition.forEach((position, info) {
          _mainProgramGlobals.putIfAbsent(position, () => info);
        });
      }
    } catch (e) {
      // ignore: avoid_print
      print('Error parsing MainProgram globals: $e');
    }
  }

  /// uniPaaS field names allow spaces and punctuation — "p_Job Id",
  /// "g_AppName()", "p_AllowNoUserLoggedIn?" — none of which are legal in a
  /// T-SQL variable name. Reduce them to a valid identifier.
  static String _sanitiseName(String raw) {
    var name = raw.trim().replaceAll(RegExp(r'[^A-Za-z0-9_]+'), '_');
    name = name.replaceAll(RegExp(r'_{2,}'), '_').replaceAll(RegExp(r'_+$'), '');
    if (name.isEmpty) return 'Field';
    if (RegExp(r'^[0-9]').hasMatch(name)) return 'v$name';
    return name;
  }

  // ---------------------------------------------------------------------------
  // Program
  // ---------------------------------------------------------------------------

  ParsedProgram? parseProgramString(String xmlString, String filename) {
    try {
      if (filename.contains('Prg_1.xml') || xmlString.contains('MainProgram="Y"')) {
        _parseMainProgramGlobals(xmlString);
      }
      final doc = XmlDocument.parse(xmlString);
      final topTasks = <ParsedTask>[];
      final extractedParameters = <ProgramParameter>[];
      _parentRefSources.clear();

      String progId = '';
      String progName = filename;

      final idMatch = RegExp(r'Prg_(\d+)\.xml').firstMatch(filename);
      if (idMatch != null) {
        progId = idMatch.group(1)!;
      }

      final programsNode = doc.findAllElements('Programs').firstOrNull;
      final rootTaskNodes = ((programsNode != null)
              ? programsNode.children.whereType<XmlElement>().where((e) => e.name.local == 'Task')
              : doc.children.whereType<XmlElement>().where((e) => e.name.local == 'Task'))
          .toList();

      for (var rootIndex = 0; rootIndex < rootTaskNodes.length; rootIndex++) {
        final rootTaskNode = rootTaskNodes[rootIndex];
        final parsedTask = _parseSingleTask(
          rootTaskNode,
          parentTaskId: null,
          level: 0,
          // A single root task *is* the program, so it carries no path of its
          // own. Only a file with several roots needs them numbered.
          hierarchyPath: rootTaskNodes.length > 1 ? '${rootIndex + 1}' : '',
          extractedParameters: extractedParameters,
          generationChain: const [],
          ancestorTypes: const {},
          ancestorNotes: const {},
        );
        if (parsedTask != null) {
          if (progId.isEmpty && parsedTask.taskId.isNotEmpty) progId = parsedTask.taskId;
          if (progName == filename && parsedTask.description.isNotEmpty) progName = parsedTask.description;
          topTasks.add(parsedTask);
        }
      }

      return ParsedProgram(
        id: progId,
        filename: filename,
        name: progName,
        tasks: topTasks,
        extractedParameters: extractedParameters,
        mainProgramGlobals: Map.from(_mainProgramGlobals),
      );
    } catch (e) {
      // ignore: avoid_print
      print('Error parsing XML string: $e');
      return null;
    }
  }

  // ---------------------------------------------------------------------------
  // Task
  // ---------------------------------------------------------------------------

  /// [generationChain] holds the resolved field references of the ancestor
  /// tasks: index 0 is the parent (`{1,N}`), index 1 the grandparent (`{2,N}`)
  /// and so on.
  ParsedTask? _parseSingleTask(
    XmlElement taskNode, {
    String? parentTaskId,
    int level = 0,
    String hierarchyPath = '',
    required List<ProgramParameter> extractedParameters,
    required List<Map<String, _AncestorField>> generationChain,
    required Map<String, String> ancestorTypes,
    required Map<String, String> ancestorNotes,
  }) {
    final headerNode = taskNode.findElements('Header').firstOrNull;
    String taskId = '';
    String taskIsn = '1';
    String taskDesc = level == 0 ? 'Main Task' : 'Sub-Task';

    if (headerNode != null) {
      taskId = headerNode.getAttribute('id') ?? '';
      taskIsn = headerNode.getAttribute('ISN_2') ?? '1';
      final rawDesc = headerNode.getAttribute('Description');
      if (rawDesc != null && rawDesc.isNotEmpty) {
        taskDesc = rawDesc;
      } else if (taskId.isNotEmpty) {
        taskDesc = 'Task $taskId';
      }
    }

    final informationNode = taskNode.findElements('Information').firstOrNull;

    // Main source. `<DB comp="-1" obj="83"/>` carries the object on the DB
    // element itself; `<DB comp="-1"/>` means the task has no main source.
    final mainTableObj = SchemaService.tableKeyOfDbNode(informationNode?.findElements('DB').firstOrNull);
    final mainTableName = schemaService.getTableName(mainTableObj);

    // Locate/Range/ASS address expressions by their 1-based position in the
    // Expressions block, NOT by the `id` attribute. The ids are shuffled in
    // most programs; verified against column types across the corpus, position
    // agrees 99.6% of the time and the id reading only 59%.
    final expMap = <String, String>{};
    // Gene - Dec 4, 2026: Index expressions by ISN id as well as 1-based position so ExpCalc('N'EXP) resolves accurately.
    final expById = <String, String>{};
    final expAttrMap = <String, String>{};
    final expNodes = taskNode.findElements('Expressions').firstOrNull?.findElements('Expression');
    if (expNodes != null) {
      int position = 1;
      for (final exp in expNodes) {
        final syntax = exp.findElements('ExpSyntax').firstOrNull?.getAttribute('val');
        if (syntax != null) {
          expMap[position.toString()] = syntax;
          final expIdAttr = exp.getAttribute('id') ?? '';
          if (expIdAttr.isNotEmpty) {
            expById[expIdAttr] = syntax;
          }
          expAttrMap[position.toString()] =
              exp.findElements('ExpAttribute').firstOrNull?.getAttribute('val') ?? '';

          // Surface every Main Program global the task mentions, including
          // ones used only by conditions the generator does not emit, so the
          // parameter list stays complete for the caller.
          for (final m in _globalRefPattern.allMatches(syntax)) {
            final global = _mainProgramGlobals[m.group(1)!];
            if (global == null) continue;
            if (extractedParameters.any((p) => p.name == global.name)) continue;
            extractedParameters.add(ProgramParameter(
              fieldId: m.group(1)!,
              colId: '',
              name: global.name,
              type: global.sqlType,
              isParameter: true,
            ));
          }
        }
        position++;
      }
    }

    // Task-local variables (virtuals and parameters), in declaration order.
    final varByPosition = <String, String>{};
    final varByIsn = <String, String>{};
    final varTypeByPosition = <String, String>{};
    final varTypeByIsn = <String, String>{};
    final colNodes = taskNode.findElements('Resource').firstOrNull?.findAllElements('Column');
    if (colNodes != null) {
      int position = 1;
      for (final col in colNodes) {
        final colIsn = col.getAttribute('id') ?? '';
        final name = _sanitiseName(col.getAttribute('name') ?? 'Var_$position');
        final sqlType = _extractColumnSqlType(col);

        varByPosition[position.toString()] = name;
        varTypeByPosition[position.toString()] = sqlType;
        if (colIsn.isNotEmpty) {
          varByIsn[colIsn] = name;
          varTypeByIsn[colIsn] = sqlType;
        }
        position++;
      }
    }

    final joins = <TableJoin>[];
    // Gene - Dec 4, 2026: Defer resolving LNK <Condition Exp="..."/> until all fieldRefs are collected.
    final linkConditionExps = <int, String>{};
    final aliasCounts = <String, int>{};
    final mainTableAlias = mainTableObj.isEmpty
        ? ''
        : _allocateAlias(mainTableName, aliasCounts);
    final records = _collectDataviewSelects(
      taskNode,
      mainTableObj,
      mainTableAlias,
      joins,
      aliasCounts,
      linkConditionExps,
    );

    // --- Resolve every field before evaluating any expression, because an
    // expression may reference a field declared further down the dataview.
    final fieldRefs = <String, String>{}; // FieldID -> SQL reference
    // The same fields as a descendant task sees them.
    final descendantRefs = <String, _AncestorField>{};
    final taskParameters = <ProgramParameter>[];
    final columnByField = <String, SelectedColumn>{};

    for (final record in records) {
      if (record.isRealColumn) {
        if (record.tableObj.isEmpty || record.colVal.isEmpty) continue;
        final colName = schemaService.getColumnName(record.tableObj, record.colVal);
        fieldRefs[record.fieldId] = '[${record.tableAlias}].[$colName]';

        // A descendant task runs once per record of this one, so this column
        // reaches it as a value. Name it after the field name the developer
        // gave it, which is also what this task selects it AS, so the two
        // queries visibly line up.
        final alias = _columnAlias(record);
        descendantRefs[record.fieldId] = _AncestorField(
          '@${_parentRefName(alias, record.tableAlias, colName)}',
          schemaService.getColumnSqlType(record.tableObj, record.colVal),
          note: '$taskDesc · [${record.tableAlias}].[$colName]',
        );
      } else {
        // Virtual selects address the variable list positionally.
        final name = varByPosition[record.colVal] ??
            varByIsn[record.colVal] ??
            'Var_${record.colVal}';
        final sqlType = varTypeByPosition[record.colVal] ??
            varTypeByIsn[record.colVal] ??
            'NVARCHAR(255)';
        fieldRefs[record.fieldId] = '@$name';
        descendantRefs[record.fieldId] = _AncestorField('@$name', sqlType);

        final looksLikeParameter = record.isParameterFlag || name.startsWith('p_');
        final parameter = ProgramParameter(
          fieldId: record.fieldId,
          colId: record.colVal,
          name: name,
          type: sqlType,
          isParameter: looksLikeParameter,
        );
        if (!extractedParameters.any((p) => p.name == name)) {
          extractedParameters.add(parameter);
        }
        if (looksLikeParameter && !taskParameters.any((p) => p.name == name)) {
          taskParameters.add(parameter);
        }
      }
    }

    String resolve(String expId) {
      final syntax = expMap[expId];
      if (syntax == null) return '';
      return _resolveExpression(
        syntax,
        fieldRefs,
        generationChain,
        expById: expById,
        expMap: expMap,
      );
    }

    // Gene - Dec 4, 2026: Resolve deferred LNK runtime conditions and register any parameters they reference.
    for (final entry in linkConditionExps.entries) {
      final resolvedCond = resolve(entry.value);
      if (resolvedCond.isNotEmpty) {
        _registerImplicitParameters(
            resolvedCond, extractedParameters, ancestorTypes, ancestorNotes);
        final existing = joins[entry.key];
        joins[entry.key] = TableJoin(
          joinType: existing.joinType,
          targetTableObj: existing.targetTableObj,
          targetTableName: existing.targetTableName,
          alias: existing.alias,
          mode: existing.mode,
          conditions: existing.conditions,
          indexId: existing.indexId,
          indexIsUnique: existing.indexIsUnique,
          indexOrder: existing.indexOrder,
          descending: existing.descending,
          isSqlSource: existing.isSqlSource,
          conditionExpression: resolvedCond,
          returnFieldId: existing.returnFieldId,
        );
      }
    }

    // --- Emit selected columns and filters.
    final selectedColumns = <SelectedColumn>[];
    final whereConditions = <WhereCondition>[];
    // Gene - Dec 4, 2026: Keep Main Source Locate predicates separate from Range WHERE filters.
    final locateConditions = <WhereCondition>[];

    for (final record in records) {
      if (!record.isRealColumn) continue;
      if (record.tableObj.isEmpty || record.colVal.isEmpty) continue;

      final tableName = schemaService.getTableName(record.tableObj);
      final colName = schemaService.getColumnName(record.tableObj, record.colVal);
      final alias = _columnAlias(record);

      final selected = SelectedColumn(
        fieldId: record.fieldId,
        tableObj: record.tableObj,
        tableName: record.tableAlias,
        tableRealName: tableName,
        colId: record.colVal,
        colName: colName,
        alias: alias,
        // ASS is the field's assignment expression. It is not a filter and
        // must never be confused with Locate/Range.
        initExpression: record.assExpId.isNotEmpty ? resolve(record.assExpId) : '',
      );
      columnByField[record.fieldId] = selected;
      // Gene - Dec 4, 2026: Register implicit parent/global params referenced in Link Write/Create ASS init expressions.
      if (record.joinIndex >= 0 &&
          joins[record.joinIndex].isWrite &&
          selected.initExpression.isNotEmpty) {
        _registerImplicitParameters(selected.initExpression,
            extractedParameters, ancestorTypes, ancestorNotes);
      }
      if (record.partOfDataview) {
        selectedColumns.add(selected);
      }

      for (final filter in record.filters) {
        final condition = _buildCondition(
          filter: filter,
          resolve: resolve,
          expMap: expMap,
        );
        if (condition == null) continue;

        _registerImplicitParameters(
            condition.$1, extractedParameters, ancestorTypes, ancestorNotes);
        if (condition.$2.isNotEmpty) {
          _registerImplicitParameters(
              condition.$2, extractedParameters, ancestorTypes, ancestorNotes);
        }

        if (record.joinIndex >= 0) {
          // Gene - Dec 4, 2026: Inside a Link, Locate belongs in JOIN ON while Range filters the outer DataView.
          if (filter.kind == 'Range') {
            whereConditions.add(WhereCondition(
              tableName: record.tableAlias,
              colName: colName,
              operator: condition.$3,
              valueExpression: condition.$1,
              upperExpression: condition.$2,
              origin: filter.kind,
            ));
          } else {
            joins[record.joinIndex].conditions.add(JoinCondition(
                  targetColName: colName,
                  sourceExpression: condition.$1,
                  operator: condition.$3,
                  upperExpression: condition.$2,
                ));
          }
        } else {
          final cond = WhereCondition(
            tableName: record.tableAlias,
            colName: colName,
            operator: condition.$3,
            valueExpression: condition.$1,
            upperExpression: condition.$2,
            origin: filter.kind,
          );
          if (filter.kind == 'Locate') {
            locateConditions.add(cond);
          } else {
            whereConditions.add(cond);
          }
        }
      }
    }

    // Gene - Dec 4, 2026: Index joins by their Success Indication FieldID and build rangeFieldRefs before evaluating virtual Ranges.
    final joinByReturnField = <String, TableJoin>{
      for (final join in joins)
        if (join.returnFieldId.isNotEmpty && join.returnFieldId != '0')
          join.returnFieldId: join,
    };

    String probeColFor(TableJoin join) {
      if (join.conditions.isNotEmpty) return join.conditions.first.targetColName;
      for (final col in columnByField.values) {
        if (col.tableName == join.alias) return col.colName;
      }
      if (join.indexOrder.isNotEmpty) return join.indexOrder.first.colName;
      return '';
    }

    final rangeFieldRefs = Map<String, String>.from(fieldRefs);
    for (final entry in joinByReturnField.entries) {
      final join = entry.value;
      if (!join.isSqlSource || join.isWrite) continue;
      if (taskParameters.any((p) => p.fieldId == entry.key)) continue;
      final probeCol = probeColFor(join);
      if (probeCol.isNotEmpty) {
        rangeFieldRefs[entry.key] = '([${join.alias}].[$probeCol] IS NOT NULL)';
      }
    }

    for (final record in records) {
      if (record.isRealColumn) continue;
      final rangeFilters = record.filters.where((f) => f.kind == 'Range').toList();
      if (rangeFilters.isEmpty) continue;

      final linkedJoin = joinByReturnField[record.fieldId];
      if (linkedJoin != null && linkedJoin.isSqlSource && !linkedJoin.isWrite) {
        final probeCol = probeColFor(linkedJoin);
        if (probeCol.isNotEmpty) {
          for (final filter in rangeFilters) {
            final condition = _buildCondition(
              filter: filter,
              resolve: resolve,
              expMap: expMap,
            );
            if (condition == null) continue;
            _registerImplicitParameters(
                condition.$1, extractedParameters, ancestorTypes, ancestorNotes);
            if (condition.$2.isNotEmpty) {
              _registerImplicitParameters(
                  condition.$2, extractedParameters, ancestorTypes, ancestorNotes);
            }
            if (condition.$3 == '=' && condition.$1 == '1') {
              whereConditions.add(WhereCondition(
                tableName: linkedJoin.alias,
                colName: probeCol,
                operator: 'IS NOT NULL',
                valueExpression: '[${linkedJoin.alias}].[$probeCol] IS NOT NULL',
                isRawExpression: true,
                origin: 'LinkReturn',
              ));
            } else if (condition.$3 == '=' && condition.$1 == '0') {
              whereConditions.add(WhereCondition(
                tableName: linkedJoin.alias,
                colName: probeCol,
                operator: 'IS NULL',
                valueExpression: '[${linkedJoin.alias}].[$probeCol] IS NULL',
                isRawExpression: true,
                origin: 'LinkReturn',
              ));
            } else {
              whereConditions.add(WhereCondition(
                tableName: linkedJoin.alias,
                colName: probeCol,
                operator: condition.$3,
                valueExpression: condition.$1,
                upperExpression: condition.$2,
                lhsExpression: 'CASE WHEN [${linkedJoin.alias}].[$probeCol] IS NOT NULL THEN 1 ELSE 0 END',
                origin: 'LinkReturn',
              ));
            }
          }
          continue;
        }
      }

      if (record.assExpId.isNotEmpty && expMap.containsKey(record.assExpId)) {
        // Gene - Dec 4, 2026: Resolve computed virtual ASS using rangeFieldRefs so Link Return fields expand to IS [NOT] NULL.
        final initExpr = _simplifyLinkReturnPredicates(_resolveExpression(
          expMap[record.assExpId]!,
          rangeFieldRefs,
          generationChain,
          expById: expById,
          expMap: expMap,
        )).trim();
        if (initExpr.isEmpty) continue;
        _registerImplicitParameters(
            initExpr, extractedParameters, ancestorTypes, ancestorNotes);
        for (final filter in rangeFilters) {
          final condition = _buildCondition(
            filter: filter,
            resolve: resolve,
            expMap: expMap,
          );
          if (condition == null) continue;
          _registerImplicitParameters(
              condition.$1, extractedParameters, ancestorTypes, ancestorNotes);
          if (condition.$2.isNotEmpty) {
            _registerImplicitParameters(
                condition.$2, extractedParameters, ancestorTypes, ancestorNotes);
          }
          if (condition.$3 == '=' && condition.$1 == '1' && _looksBooleanExpression(initExpr)) {
            final clean = _stripOuterDoubleParens(initExpr);
            whereConditions.add(WhereCondition(
              tableName: '',
              colName: '',
              operator: 'EXPR',
              valueExpression: clean.startsWith('(') && _endOfBalancedParens(clean, 0) == clean.length
                  ? clean
                  : '($clean)',
              isRawExpression: true,
              origin: 'VirtualRange',
            ));
          } else if (condition.$3 == '=' && condition.$1 == '0' && _looksBooleanExpression(initExpr)) {
            final negated = _negateSimpleIsNotNull(initExpr);
            whereConditions.add(WhereCondition(
              tableName: '',
              colName: '',
              operator: 'EXPR',
              valueExpression: negated ?? 'NOT ($initExpr)',
              isRawExpression: true,
              origin: 'VirtualRange',
            ));
          } else {
            whereConditions.add(WhereCondition(
              tableName: '',
              colName: '',
              operator: condition.$3,
              valueExpression: condition.$1,
              upperExpression: condition.$2,
              lhsExpression: '($initExpr)',
              origin: 'VirtualRange',
            ));
          }
        }
      }
    }

    // --- Values written by the task's Update operations.
    final assignments = <ColumnAssignment>[];
    for (final update in _updateOperations(taskNode)) {
      // An Update carrying <Parent> targets an ancestor task's field, which is
      // not part of this task's own statement.
      if (update.findElements('Parent').isNotEmpty) continue;

      final fieldId = update.findElements('FieldID').firstOrNull?.getAttribute('val') ?? '';
      final withValue = update.findElements('WithValue').firstOrNull?.getAttribute('val') ?? '';
      final column = columnByField[fieldId];
      if (column == null || withValue.isEmpty || !expMap.containsKey(withValue)) continue;

      final expression = resolve(withValue);
      if (expression.isEmpty) continue;
      _registerImplicitParameters(
          expression, extractedParameters, ancestorTypes, ancestorNotes);

      // Gene - Dec 4, 2026: Capture Update condition expressions and support both Y and I Incremental values.
      final incVal = update.findElements('Incremental').firstOrNull?.getAttribute('val') ?? '';
      final condExpId = _readCondition(update).expId;
      var condExpr = '';
      if (condExpId.isNotEmpty && expMap.containsKey(condExpId)) {
        condExpr = resolve(condExpId);
        if (condExpr.isNotEmpty) {
          _registerImplicitParameters(
              condExpr, extractedParameters, ancestorTypes, ancestorNotes);
        }
      }

      assignments.add(ColumnAssignment(
        fieldId: fieldId,
        tableObj: column.tableObj,
        tableAlias: column.tableName,
        tableName: column.tableRealName,
        colName: column.colName,
        expression: expression,
        incremental: incVal == 'Y' || incVal == 'I',
        conditionExpression: condExpr,
      ));
    }

    // Gene - Dec 4, 2026: Resolve task-level Range Expression (<Information><Range Exp="..."/>) substituting Link return fields.
    var taskRangeExpression = '';
    final taskRangeExpId = informationNode?.findElements('Range').firstOrNull?.getAttribute('Exp') ?? '';
    if (taskRangeExpId.isNotEmpty && taskRangeExpId != '0' && expMap.containsKey(taskRangeExpId)) {
      final rawRange = _simplifyLinkReturnPredicates(_resolveExpression(
        expMap[taskRangeExpId]!,
        rangeFieldRefs,
        generationChain,
        expById: expById,
        expMap: expMap,
      )).trim();
      if (rawRange.isNotEmpty) {
        _registerImplicitParameters(
            rawRange, extractedParameters, ancestorTypes, ancestorNotes);
        if (rawRange == '1') {
          taskRangeExpression = '';
        } else if (rawRange == '0') {
          taskRangeExpression = '1 = 0';
        } else if (_looksBooleanExpression(rawRange)) {
          taskRangeExpression = rawRange;
        } else {
          taskRangeExpression = '($rawRange) = 1';
        }
      }
    }

    // Gene - Dec 4, 2026: Parse task-level <MAGIC_SQL val="N"/> expression filter.
    var magicSqlWhere = '';
    final magicSqlExpId = _findFirstInTaskScope(taskNode, 'MAGIC_SQL')?.getAttribute('val') ?? '';
    if (magicSqlExpId.isNotEmpty && magicSqlExpId != '0' && expMap.containsKey(magicSqlExpId)) {
      final rawMagicSql = _simplifyLinkReturnPredicates(_resolveExpression(
        expMap[magicSqlExpId]!,
        rangeFieldRefs,
        generationChain,
        expById: expById,
        expMap: expMap,
      )).trim();
      if (rawMagicSql.isNotEmpty) {
        _registerImplicitParameters(
            rawMagicSql, extractedParameters, ancestorTypes, ancestorNotes);
        magicSqlWhere = _looksBooleanExpression(rawMagicSql) ? rawMagicSql : '($rawMagicSql) = 1';
      }
    }

    // --- Task-level SQL WHERE, written by hand in the uniPaaS task.
    final sqlWhereClause = _parseSqlWhere(
      taskNode,
      fieldRefs,
      columnByField,
      generationChain,
      extractedParameters,
      ancestorTypes,
      ancestorNotes,
    );

    // --- Direct SQL: raw query executed against DB instead of normal table read.
    DirectSqlInfo? directSql;
    // Gene - Dec 4, 2026: Scope SQL_FORM search to the current task so subtask Direct SQL blocks do not leak upward.
    final sqlForm = _findFirstInTaskScope(taskNode, 'SQL_FORM');
    final isSqlTask = headerNode?.findElements('SQL').firstOrNull?.getAttribute('val') == 'Y' ||
        sqlForm != null;

    if (isSqlTask && sqlForm != null) {
      final db = sqlForm.getAttribute('DB') ?? '';
      final restab = sqlForm.getAttribute('RESTAB') ?? '';
      final rawSql = sqlForm.findElements('SQL_STMT_U').firstOrNull?.getAttribute('val') ?? '';
      final normalizedSql = rawSql
          .replaceAll('\r\n', '\n')
          .replaceAll('\r', '\n');

      final inArgs = <DirectSqlArgument>[];
      final inArgNodes = sqlForm
          .findElements('INARG')
          .firstOrNull
          ?.findElements('Arguments')
          .firstOrNull
          ?.findElements('Argument');
      if (inArgNodes != null) {
        var argIdx = 1;
        for (final arg in inArgNodes) {
          final argId = arg.findElements('id').firstOrNull?.getAttribute('val') ?? '$argIdx';
          final expVal = arg.findElements('Exp').firstOrNull?.getAttribute('val') ?? '';
          var rawSyntax = expMap[expVal] ?? '';
          var resolvedSyntax = resolve(expVal);

          // Gene - Dec 4, 2026: Support Direct SQL <INARG> Parent/Variable attribute and element bindings when <Exp> is absent.
          if (resolvedSyntax.isEmpty && expVal.isEmpty) {
            final varVal = arg.getAttribute('Variable') ??
                arg.findElements('Variable').firstOrNull?.getAttribute('val') ??
                '';
            if (varVal.isNotEmpty) {
              final parentVal = arg.getAttribute('Parent') ??
                  arg.findElements('Parent').firstOrNull?.getAttribute('val') ??
                  '0';
              if (parentVal != '0' && parentVal.isNotEmpty) {
                resolvedSyntax = _resolveFieldRef(parentVal, varVal, fieldRefs, generationChain);
              } else {
                // Local Variable="N" addresses DataView selects by 1-based position.
                final pos = int.tryParse(varVal);
                if (pos != null && pos >= 1 && pos <= records.length) {
                  resolvedSyntax = fieldRefs[records[pos - 1].fieldId] ??
                      _resolveFieldRef('0', varVal, fieldRefs, generationChain);
                } else {
                  final vName = varByPosition[varVal];
                  resolvedSyntax = vName != null
                      ? '@$vName'
                      : _resolveFieldRef('0', varVal, fieldRefs, generationChain);
                }
              }
              rawSyntax = resolvedSyntax;
            }
          }

          if (resolvedSyntax.isNotEmpty) {
            _registerImplicitParameters(
                resolvedSyntax, extractedParameters, ancestorTypes, ancestorNotes);
          }

          inArgs.add(DirectSqlArgument(
            index: argIdx,
            id: argId,
            expVal: expVal,
            expressionSyntax: resolvedSyntax.isNotEmpty ? resolvedSyntax : rawSyntax,
          ));
          argIdx++;
        }
      }

      // Gene - Dec 4, 2026: Resolve Direct SQL <OUTARG Variable="..."/> by 1-based DataView Select position (with FieldID fallback).
      final selectByFieldId = <String, _SelectRecord>{
        for (final r in records)
          if (r.fieldId.isNotEmpty) r.fieldId: r,
      };
      final outArgs = <DirectSqlOutArgument>[];
      final outArgNodes = sqlForm
          .findElements('OUTARG')
          .firstOrNull
          ?.findElements('Arguments')
          .firstOrNull
          ?.findElements('Argument');
      if (outArgNodes != null) {
        var outIdx = 1;
        for (final arg in outArgNodes) {
          final variable = arg.getAttribute('Variable') ?? '$outIdx';
          final pos = int.tryParse(variable);
          final sel = (pos != null && pos >= 1 && pos <= records.length)
              ? records[pos - 1]
              : selectByFieldId[variable];
          final varKey = sel != null && !sel.isRealColumn ? sel.colVal : variable;
          final varName = (sel != null && sel.isRealColumn)
              ? (columnByField[sel.fieldId]?.colName ?? 'Col_$outIdx')
              : (varByPosition[varKey] ??
                  varByIsn[varKey] ??
                  varByPosition[variable] ??
                  varByIsn[variable] ??
                  'Col_$outIdx');
          final sqlType = (sel != null && sel.isRealColumn)
              ? schemaService.getColumnSqlType(sel.tableObj, sel.colVal)
              : (varTypeByPosition[varKey] ??
                  varTypeByIsn[varKey] ??
                  varTypeByPosition[variable] ??
                  varTypeByIsn[variable] ??
                  '');
          outArgs.add(DirectSqlOutArgument(
            index: outIdx,
            variable: variable,
            varName: varName,
            sqlType: sqlType,
          ));
          outIdx++;
        }
      }

      directSql = DirectSqlInfo(
        database: db,
        resultDatabase: restab,
        sqlStatement: normalizedSql,
        inputArguments: inArgs,
        outputArguments: outArgs,
      );
    }

    // --- ORDER BY, from the index the dataview reads through.
    final orderBy = _buildOrderBy(
      taskNode: taskNode,
      informationNode: informationNode,
      mainTableObj: mainTableObj,
      mainTableAlias: mainTableAlias,
      records: records,
      columnByField: columnByField,
    );

    // Ancestor chain seen by this task's children: index 0 is this task, which
    // a child addresses as {1,N}.
    final childChain = <Map<String, _AncestorField>>[descendantRefs, ...generationChain];
    final childTypes = <String, String>{...ancestorTypes};
    final childNotes = <String, String>{...ancestorNotes};
    for (final field in descendantRefs.values) {
      if (!field.ref.startsWith('@')) continue;
      final name = field.ref.substring(1);
      childTypes[name] = field.sqlType;
      if (field.note.isNotEmpty) childNotes[name] = field.note;
    }

    final childTaskNodes = taskNode.children
        .whereType<XmlElement>()
        .where((e) => e.name.local == 'Task')
        .toList();
    final parsedSubTasks = <ParsedTask>[];
    for (var i = 0; i < childTaskNodes.length; i++) {
      final childPath =
          hierarchyPath.isEmpty ? '${i + 1}' : '$hierarchyPath.${i + 1}';
      final childTask = _parseSingleTask(
        childTaskNodes[i],
        parentTaskId: taskId,
        level: level + 1,
        hierarchyPath: childPath,
        extractedParameters: extractedParameters,
        generationChain: childChain,
        ancestorTypes: childTypes,
        ancestorNotes: childNotes,
      );
      if (childTask != null) parsedSubTasks.add(childTask);
    }

    return ParsedTask(
      taskId: taskId,
      taskIsn: taskIsn,
      parentTaskId: parentTaskId,
      level: level,
      hierarchyPath: hierarchyPath,
      description: taskDesc,
      mainTableObj: mainTableObj,
      mainTableName: mainTableName,
      mainTableAlias: mainTableAlias,
      columns: selectedColumns,
      joins: joins,
      whereConditions: whereConditions,
      parameters: taskParameters,
      subTasks: parsedSubTasks,
      sqlWhereClause: sqlWhereClause,
      assignments: assignments,
      externalTables: {
        // Gene - Dec 4, 2026: Only report external tables whose schema could not be loaded via Comps.xml <MciFile>.
        if (SchemaService.isExternalTable(mainTableObj) && !schemaService.hasTableSchema(mainTableObj))
          mainTableName,
        for (final join in joins)
          if (SchemaService.isExternalTable(join.targetTableObj) &&
              !schemaService.hasTableSchema(join.targetTableObj))
            join.targetTableName,
      }.toList(),
      initialMode: informationNode?.findElements('InitialMode').firstOrNull?.getAttribute('val') ?? '',
      orderBy: orderBy,
      dataSource: directSql != null ? directSql.database : schemaService.getDataSource(mainTableObj),
      mainSourceIsSql: directSql != null ? true : (mainTableObj.isEmpty || schemaService.isSqlTable(mainTableObj)),
      directSql: directSql,
      taskRangeExpression: taskRangeExpression,
      locateConditions: locateConditions,
      magicSqlWhere: magicSqlWhere,
    );
  }

  // Gene - Dec 4, 2026: Task-scoped element lookup that does not descend into nested <Task> subtasks.
  static XmlElement? _findFirstInTaskScope(XmlElement taskNode, String localName) {
    for (final el in _findAllInTaskScope(taskNode, localName)) {
      return el;
    }
    return null;
  }

  // Gene - Dec 4, 2026: Yield elements matching localName inside taskNode while stopping at nested <Task> boundaries.
  static Iterable<XmlElement> _findAllInTaskScope(XmlElement taskNode, String localName) sync* {
    for (final child in taskNode.childElements) {
      if (child.name.local == 'Task') continue;
      if (child.name.local == localName) yield child;
      yield* _findAllInTaskScope(child, localName);
    }
  }

  // Gene - Dec 4, 2026: Return true if a UniPaaS logic unit, line, or operation has Disabled="1"/"Y".
  static bool _isDisabled(XmlElement op) {
    final attr = op.getAttribute('Disabled');
    if (attr == '1' || attr == 'Y') return true;
    final childVal = op.findElements('Disabled').firstOrNull?.getAttribute('val');
    return childVal == '1' || childVal == 'Y';
  }

  // Gene - Dec 4, 2026: Read <Condition> metadata, distinguishing static No ('N'/'78') from runtime expressions.
  static ({bool alwaysFalse, String expId}) _readCondition(XmlElement op) {
    final cond = op.findElements('Condition').firstOrNull;
    if (cond == null) return (alwaysFalse: false, expId: '');
    final val = cond.getAttribute('val') ?? '';
    if (val == 'N' || val == '78') {
      return (alwaysFalse: true, expId: '');
    }
    final rawExp = cond.getAttribute('Exp') ??
        cond.findElements('Expression').firstOrNull?.getAttribute('val') ??
        '';
    final exp = rawExp == '0' ? '' : rawExp;
    return (alwaysFalse: false, expId: exp);
  }

  // ---------------------------------------------------------------------------
  // Dataview walk
  // ---------------------------------------------------------------------------

  /// Walks the task's dataview logic unit, recording every Select together with
  /// the table instance that was in scope, and appending a [TableJoin] per
  /// link. Each instance gets its own alias so that a table linked twice does
  /// not collapse into one.
  List<_SelectRecord> _collectDataviewSelects(
    XmlElement taskNode,
    String mainTableObj,
    String mainTableAlias,
    List<TableJoin> joins,
    Map<String, int> aliasCounts,
    Map<int, String> linkConditionExps,
  ) {
    final records = <_SelectRecord>[];
    final allUnits = taskNode.findElements('TaskLogic').firstOrNull?.findElements('LogicUnit') ?? <XmlElement>[];

    // Only the dataview unit describes the query. Links that appear in event
    // handlers are runtime lookups, not part of the record source.
    // Gene - Dec 4, 2026: Filter out disabled/false units and never fall back to Event Handler or Function logic units.
    var units = allUnits
        .where((u) => !_isDisabled(u) && !_readCondition(u).alwaysFalse && u.findAllElements('DATAVIEW_SRC').isNotEmpty)
        .toList();
    if (units.isEmpty) {
      units = allUnits
          .where((u) =>
              !_isDisabled(u) &&
              !_readCondition(u).alwaysFalse &&
              u.findElements('Level').firstOrNull?.getAttribute('val') == 'R' &&
              u.findElements('Type').firstOrNull?.getAttribute('val') == 'M')
          .toList();
    }
    if (units.isEmpty) {
      units = allUnits
          .where((u) => !_isDisabled(u) && !_readCondition(u).alwaysFalse && u.findElements('Level').isEmpty)
          .toList();
    }

    for (final unit in units) {
      final logicLines = unit.findElements('LogicLines').firstOrNull?.findElements('LogicLine');
      if (logicLines == null) continue;

      String currentTableObj = mainTableObj;
      String currentAlias = mainTableAlias;
      int currentJoinIndex = -1;
      final stack = <_LinkContext>[];

      for (final line in logicLines) {
        final op = line.children.whereType<XmlElement>().firstOrNull;
        if (op == null) continue;

        switch (op.name.local) {
          case 'DATAVIEW_SRC':
            currentTableObj = mainTableObj;
            currentAlias = mainTableAlias;
            currentJoinIndex = -1;
            stack.clear();
            break;

          case 'LNK':
            stack.add(_LinkContext(currentTableObj, currentAlias, currentJoinIndex));

            // Gene - Dec 4, 2026: Skip disabled or statically false links while preserving stack balance for END_LINK.
            final lnkCond = _readCondition(op);
            if (_isDisabled(op) || lnkCond.alwaysFalse) {
              currentTableObj = '';
              currentAlias = '';
              currentJoinIndex = -2;
              break;
            }

            final linkedObj = SchemaService.tableKeyOfDbNode(op.findElements('DB').firstOrNull);
            final mode = op.getAttribute('Mode') ?? 'R';
            final indexId = op.getAttribute('Key') ?? '';
            final linkedName = schemaService.getTableName(linkedObj);
            // Gene - Dec 4, 2026: Prefer developer-specified <DBNAME val="..."/> alias when present and guard Parent on LNK/@FieldID.
            final dbName = op.findElements('DBNAME').firstOrNull?.getAttribute('val') ?? '';
            final aliasBase = dbName.trim().isNotEmpty ? _sanitiseName(dbName) : linkedName;
            final linkedAlias = _allocateAlias(aliasBase, aliasCounts);
            final lnkParent = op.getAttribute('Parent') ?? '';
            final returnFieldId =
                (lnkParent.isEmpty || lnkParent == '0') ? (op.getAttribute('FieldID') ?? '') : '';

            joins.add(TableJoin(
              joinType: _joinTypeForMode(mode),
              targetTableObj: linkedObj,
              targetTableName: linkedName,
              alias: linkedAlias,
              mode: mode,
              conditions: [],
              indexId: indexId,
              indexIsUnique: schemaService.isUniqueIndex(linkedObj, indexId),
              indexOrder: [
                for (final term in schemaService.getIndexOrder(linkedObj, indexId))
                  OrderByTerm(
                    tableName: linkedAlias,
                    colName: term.colName,
                    descending: term.descending,
                  ),
              ],
              descending: op.getAttribute('Direction') == 'D',
              isSqlSource: linkedObj.isEmpty || schemaService.isSqlTable(linkedObj),
              returnFieldId: returnFieldId,
            ));
            currentJoinIndex = joins.length - 1;
            if (lnkCond.expId.isNotEmpty) {
              linkConditionExps[currentJoinIndex] = lnkCond.expId;
            }
            currentTableObj = linkedObj;
            currentAlias = linkedAlias;
            break;

          case 'END_LINK':
            if (stack.isNotEmpty) {
              final restored = stack.removeLast();
              currentTableObj = restored.tableObj;
              currentAlias = restored.tableAlias;
              currentJoinIndex = restored.joinIndex;
            } else {
              currentTableObj = mainTableObj;
              currentAlias = mainTableAlias;
              currentJoinIndex = -1;
            }
            break;

          case 'Select':
            // Gene - Dec 4, 2026: Skip disabled selects and selects belonging to skipped links.
            if (_isDisabled(op) || currentJoinIndex == -2) break;
            records.add(_readSelect(op, currentTableObj, currentAlias, currentJoinIndex));
            break;
        }
      }
    }

    return records;
  }

  // Gene - Dec 4, 2026: Extract unbracketed base table name for alias allocation (e.g. dbo.dJobs -> dJobs).
  static String _aliasBaseName(String tableName) {
    if (tableName.isEmpty) return '';
    final stripped = tableName.replaceAll('[', '').replaceAll(']', '');
    if (!stripped.contains('.')) return stripped;
    final parts = stripped.split('.').where((p) => p.isNotEmpty).toList();
    return parts.isNotEmpty ? parts.last : stripped;
  }

  /// Gives each table instance a distinct alias: the first use of a table keeps
  /// its name, later uses become `name_2`, `name_3` and so on.
  static String _allocateAlias(String tableName, Map<String, int> counts) {
    final base = _aliasBaseName(tableName);
    if (base.isEmpty) return '';
    final next = (counts[base] ?? 0) + 1;
    counts[base] = next;
    return next == 1 ? base : '${base}_$next';
  }

  /// The name a real column is known by: the one the developer typed into the
  /// task if there is one, otherwise the schema's own name for it.
  String _columnAlias(_SelectRecord record) {
    if (record.realVarName.isNotEmpty) return _sanitiseName(record.realVarName);
    final colName = schemaService.getColumnName(record.tableObj, record.colVal);
    return schemaService.getColumnAlias(
      record.tableObj,
      record.colVal,
      fallback: colName,
    );
  }

  /// Picks the variable name a descendant task will use for an enclosing
  /// task's column. Two different columns can share a field name, so the table
  /// is folded in when that happens rather than letting them collide.
  String _parentRefName(String alias, String tableAlias, String colName) {
    final source = '$tableAlias.$colName';
    // The alias is fine bracketed as a SELECT alias, but here it becomes a
    // variable name, and 584 schema columns carry spaces in their names.
    final preferred = 'parent_${_sanitiseName(alias)}';

    final claimed = _parentRefSources[preferred];
    if (claimed == null) {
      _parentRefSources[preferred] = source;
      return preferred;
    }
    if (claimed == source) return preferred;

    final qualified = _sanitiseName('parent_${tableAlias}_$colName');
    _parentRefSources[qualified] = source;
    return qualified;
  }

  /// Update operations live in the task's handler logic units, not the
  /// dataview, so every unit of this task has to be searched. Nested tasks are
  /// excluded because `TaskLogic` is read as a direct child only.
  Iterable<XmlElement> _updateOperations(XmlElement taskNode) sync* {
    final units = taskNode.findElements('TaskLogic').firstOrNull?.findElements('LogicUnit');
    if (units == null) return;
    for (final unit in units) {
      // Gene - Dec 4, 2026: Skip disabled/false units and non-Record/Task units (such as Event Handlers or Functions).
      if (_isDisabled(unit) || _readCondition(unit).alwaysFalse) continue;
      final levelAttr = unit.findElements('Level').firstOrNull?.getAttribute('val');
      if (levelAttr != null && levelAttr != 'R' && levelAttr != 'T') continue;

      final lines = unit.findElements('LogicLines').firstOrNull?.findElements('LogicLine');
      if (lines == null) continue;
      var skippedBlockDepth = 0;
      for (final line in lines) {
        final block = line.findElements('BLOCK').firstOrNull;
        if (block != null) {
          if (skippedBlockDepth > 0 || _isDisabled(block) || _readCondition(block).alwaysFalse) {
            skippedBlockDepth++;
          }
          continue;
        }
        if (line.findElements('END_BLK').isNotEmpty) {
          if (skippedBlockDepth > 0) skippedBlockDepth--;
          continue;
        }
        if (skippedBlockDepth > 0) continue;

        final update = line.findElements('Update').firstOrNull;
        if (update == null || _isDisabled(update) || _readCondition(update).alwaysFalse) continue;
        yield update;
      }
    }
  }

  _SelectRecord _readSelect(
    XmlElement op,
    String tableObj,
    String tableAlias,
    int joinIndex,
  ) {
    final typeVal = op.findElements('Type').firstOrNull?.getAttribute('val') ?? 'V';

    final filters = <_FilterSpec>[];
    for (final node in [...op.findElements('Locate'), ...op.findElements('Range')]) {
      final min = node.getAttribute('MIN') ?? '';
      final max = node.getAttribute('MAX') ?? '';
      if (min.isEmpty && max.isEmpty) continue;
      filters.add(_FilterSpec(node.name.local, min, max));
    }

    return _SelectRecord(
      fieldId: op.getAttribute('FieldID') ?? '',
      typeVal: typeVal,
      colVal: op.findElements('Column').firstOrNull?.getAttribute('val') ?? '',
      isParameterFlag: op.findElements('IsParameter').firstOrNull?.getAttribute('val') == 'Y',
      tableObj: typeVal == 'R' ? tableObj : '',
      tableAlias: typeVal == 'R' ? tableAlias : '',
      joinIndex: typeVal == 'R' ? joinIndex : -1,
      assExpId: op.findElements('ASS').firstOrNull?.getAttribute('val') ?? '',
      realVarName: op.findElements('REAL_VNAME_TXT').firstOrNull?.getAttribute('val') ?? '',
      partOfDataview:
          op.findElements('PartOfDataview').firstOrNull?.getAttribute('val') != 'N',
      filters: filters,
    );
  }

  static String _joinTypeForMode(String mode) {
    switch (mode) {
      case 'J':
        return 'INNER JOIN';
      case 'O':
        return 'LEFT OUTER JOIN';
      case 'W':
      case 'A':
        return 'INNER JOIN';
      case 'R':
      default:
        // Link Query: at most the first matching record.
        return 'LEFT OUTER JOIN';
    }
  }

  // ---------------------------------------------------------------------------
  // Conditions
  // ---------------------------------------------------------------------------

  /// Returns (lowerExpression, upperExpression, operator), or null when the
  /// filter references an expression that does not exist.
  (String, String, String)? _buildCondition({
    required _FilterSpec filter,
    required String Function(String) resolve,
    required Map<String, String> expMap,
  }) {
    final hasMin = filter.minExpId.isNotEmpty && expMap.containsKey(filter.minExpId);
    final hasMax = filter.maxExpId.isNotEmpty && expMap.containsKey(filter.maxExpId);

    if (hasMin && hasMax) {
      if (filter.minExpId == filter.maxExpId) {
        final value = resolve(filter.minExpId);
        return value.isEmpty ? null : (value, '', '=');
      }
      final lower = resolve(filter.minExpId);
      final upper = resolve(filter.maxExpId);
      if (lower.isEmpty || upper.isEmpty) return null;
      return (lower, upper, 'BETWEEN');
    }
    if (hasMin) {
      final value = resolve(filter.minExpId);
      return value.isEmpty ? null : (value, '', '>=');
    }
    if (hasMax) {
      final value = resolve(filter.maxExpId);
      return value.isEmpty ? null : (value, '', '<=');
    }
    return null;
  }

  void _registerImplicitParameters(
    String expression,
    List<ProgramParameter> into,
    Map<String, String> typeByName,
    Map<String, String> noteByName,
  ) {
    for (final m in RegExp(r'@([A-Za-z_][A-Za-z0-9_]*)').allMatches(expression)) {
      final name = m.group(1)!;
      if (name.startsWith('Field_')) continue;
      if (into.any((p) => p.name == name)) continue;
      // Main Program globals already have a declared type; prefer it over the
      // fallback so the same global is not declared differently per program.
      final globalType = _mainProgramGlobals.values
          .where((g) => g.name == name)
          .map((g) => g.sqlType)
          .firstOrNull;
      into.add(ProgramParameter(
        fieldId: '',
        colId: '',
        name: name,
        type: typeByName[name] ?? globalType ?? 'NVARCHAR(255)',
        isParameter: true,
        sourceNote: noteByName[name] ?? '',
      ));
    }
  }

  // ---------------------------------------------------------------------------
  // Explicit SQL WHERE
  // ---------------------------------------------------------------------------

  /// Rebuilds the task's hand-written SQL WHERE from its token stream.
  /// CODE 1 substitutes a variable's value, CODE 2 a field's column name and
  /// CODE 3 is literal text.
  String _parseSqlWhere(
    XmlElement taskNode,
    Map<String, String> fieldRefs,
    Map<String, SelectedColumn> columnByField,
    List<Map<String, _AncestorField>> generationChain,
    List<ProgramParameter> extractedParameters,
    Map<String, String> ancestorTypes,
    Map<String, String> ancestorNotes,
  ) {
    // Gene - Dec 4, 2026: Scope SQL_WHERE_U lookup to current task and resolve Parent generations inside TOKENs.
    final whereNode = _findFirstInTaskScope(taskNode, 'SQL_WHERE_U');
    if (whereNode == null) return '';

    final buffer = StringBuffer();
    for (final token in whereNode.findElements('TOKEN')) {
      final code = token.findElements('CODE').firstOrNull?.getAttribute('val') ?? '';
      final varIsn = token.findElements('VAR_ISN').firstOrNull?.getAttribute('val') ?? '';
      final parent = token.findElements('Parent').firstOrNull?.getAttribute('val') ??
          token.findElements('PARENT').firstOrNull?.getAttribute('val') ??
          '0';

      switch (code) {
        case '1':
          // Gene - Dec 4, 2026: Emit a SQL comment when a SQL_WHERE_U token is missing VAR_ISN.
          if (varIsn.isEmpty) {
            buffer.write('/* missing variable */');
          } else {
            buffer.write(_resolveFieldRef(parent, varIsn, fieldRefs, generationChain));
          }
          break;
        case '2':
          if (varIsn.isEmpty) {
            buffer.write('/* missing column */');
          } else if (parent == '0' || parent.isEmpty) {
            final column = columnByField[varIsn];
            if (column != null) {
              buffer.write('[${column.tableName}].[${column.colName}]');
            } else {
              buffer.write(fieldRefs[varIsn] ?? '/* field $varIsn */');
            }
          } else {
            buffer.write(_resolveFieldRef(parent, varIsn, fieldRefs, generationChain));
          }
          break;
        case '3':
          buffer.write(token.findElements('STR_U').firstOrNull?.getAttribute('val') ?? '');
          break;
      }
    }

    final result = buffer.toString().trim();
    if (result.isNotEmpty) {
      _registerImplicitParameters(
          result, extractedParameters, ancestorTypes, ancestorNotes);
    }
    return result;
  }

  // ---------------------------------------------------------------------------
  // ORDER BY
  // ---------------------------------------------------------------------------

  List<OrderByTerm> _buildOrderBy({
    required XmlElement taskNode,
    required XmlElement? informationNode,
    required String mainTableObj,
    required String mainTableAlias,
    required List<_SelectRecord> records,
    required Map<String, SelectedColumn> columnByField,
  }) {
    // An explicit Sort block overrides the index order. Its segments address
    // dataview fields by position, not by ISN.
    final sortNode = informationNode?.findElements('Sort').firstOrNull;
    if (sortNode != null) {
      final terms = <OrderByTerm>[];
      for (final segment in sortNode.findElements('Segment')) {
        final rawField = segment.findElements('Field').firstOrNull?.getAttribute('val') ?? '';
        final position = int.tryParse(rawField);
        SelectedColumn? column;
        if (position != null && position >= 1 && position <= records.length) {
          column = columnByField[records[position - 1].fieldId];
        }
        // Gene - Dec 4, 2026: Fall back to FieldID lookup if Sort Field is not a 1-based record position.
        column ??= columnByField[rawField];
        if (column == null) continue;
        terms.add(OrderByTerm(
          tableName: column.tableName,
          colName: column.colName,
          descending: segment.findElements('Direction').firstOrNull?.getAttribute('val') == 'D',
        ));
      }
      if (terms.isNotEmpty) return terms;
    }

    if (mainTableObj.isEmpty) return const [];

    // Otherwise the dataview is ordered by the index it reads through.
    String indexId = '';
    // Gene - Dec 4, 2026: Scope DATAVIEW_SRC to current task and ignore IDX="0".
    for (final src in _findAllInTaskScope(taskNode, 'DATAVIEW_SRC')) {
      final idx = src.getAttribute('IDX');
      if (idx != null && idx.isNotEmpty && idx != '0') {
        indexId = idx;
        break;
      }
    }
    if (indexId.isEmpty) {
      final keyCol = informationNode
              ?.findElements('Key')
              .firstOrNull
              ?.findElements('Column')
              .firstOrNull
              ?.getAttribute('val') ??
          '';
      if (keyCol != '0') indexId = keyCol;
    }
    if (indexId.isEmpty) return const [];

    // Gene - Dec 4, 2026: Prefer Information/Range/@Direction over Locate/@Direction when determining sort polarity.
    final rangeDir = informationNode?.findElements('Range').firstOrNull?.getAttribute('Direction');
    final locateDir = informationNode?.findElements('Locate').firstOrNull?.getAttribute('Direction');
    final descending = rangeDir != null ? rangeDir == 'D' : locateDir == 'D';
    return [
      for (final term in schemaService.getIndexOrder(mainTableObj, indexId))
        OrderByTerm(
          tableName: mainTableAlias,
          colName: term.colName,
          descending: descending ? !term.descending : term.descending,
        ),
    ];
  }

  // ---------------------------------------------------------------------------
  // Expressions
  // ---------------------------------------------------------------------------

  // Gene - Dec 4, 2026: Shared field resolver for expressions, SQL_WHERE_U tokens, and Direct SQL Variable arguments.
  String _resolveFieldRef(
    String generation,
    String fieldId,
    Map<String, String> fieldRefs,
    List<Map<String, _AncestorField>> generationChain,
  ) {
    if (generation == kGlobalGeneration) {
      final global = _mainProgramGlobals[fieldId];
      return global != null ? '@${global.name}' : '@Global_$fieldId';
    }

    final level = int.tryParse(generation) ?? 0;
    if (level == 0) {
      final ref = fieldRefs[fieldId];
      if (ref != null) return ref;
      return '@Param_$fieldId';
    } else if (level - 1 < generationChain.length) {
      final ancestor = generationChain[level - 1][fieldId];
      if (ancestor != null) return ancestor.ref;
    }

    // Gene - Dec 4, 2026: Unresolvable ancestor generations come from an external caller, never Main Program globals.
    return '@Caller_${level}_$fieldId';
  }

  // Gene - Dec 4, 2026: Inline ExpCalc('N'EXP) expressions by Expression/@id (with 1-based position fallback).
  static final RegExp _expCalcPattern =
      RegExp(r"\bExpCalc\s*\(\s*'(\d+)'EXP\s*\)", caseSensitive: false);

  static String _expandExpCalc(
    String syntax,
    Map<String, String> expById,
    Map<String, String> expMap,
    Set<String> visited,
  ) {
    if (syntax.isEmpty || (expById.isEmpty && expMap.isEmpty) || !syntax.toUpperCase().contains('EXPCALC')) {
      return syntax;
    }
    return syntax.replaceAllMapped(_expCalcPattern, (match) {
      final id = match.group(1)!;
      if (visited.contains(id)) return match.group(0)!;
      final target = expById[id] ?? expMap[id];
      if (target == null) return match.group(0)!;
      final expanded = _expandExpCalc(target, expById, expMap, {...visited, id});
      return '($expanded)';
    });
  }

  // Gene - Dec 4, 2026: Simplify negated/doubled Link Return Code predicates (e.g. NOT(([t].[c] IS NOT NULL)) -> ([t].[c] IS NULL)).
  static String _simplifyLinkReturnPredicates(String expr) {
    return expr.replaceAllMapped(
      RegExp(r'\bNOT\s*\(\s*\(([^()]+?\bIS\s+NOT\s+NULL)\)\s*\)', caseSensitive: false),
      (m) {
        final inner = m.group(1)!.replaceFirst(
          RegExp(r'\bIS\s+NOT\s+NULL\b', caseSensitive: false),
          'IS NULL',
        );
        return '($inner)';
      },
    );
  }

  static String _stripOuterDoubleParens(String expr) {
    var s = expr.trim();
    while (s.startsWith('(') && s.endsWith(')') && _endOfBalancedParens(s, 0) == s.length) {
      final inner = s.substring(1, s.length - 1).trim();
      if (inner.startsWith('(') && inner.endsWith(')') && _endOfBalancedParens(inner, 0) == inner.length) {
        s = inner;
      } else {
        break;
      }
    }
    return s;
  }

  static String? _negateSimpleIsNotNull(String expr) {
    final s = _stripOuterDoubleParens(expr);
    final m = RegExp(r'^\(?\s*([^()]+?)\s+IS\s+NOT\s+NULL\s*\)?$', caseSensitive: false).firstMatch(s);
    if (m != null) {
      return '(${m.group(1)!.trim()} IS NULL)';
    }
    final mNull = RegExp(r'^\(?\s*([^()]+?)\s+IS\s+NULL\s*\)?$', caseSensitive: false).firstMatch(s);
    if (mNull != null) {
      return '(${mNull.group(1)!.trim()} IS NOT NULL)';
    }
    return null;
  }

  /// Rewrites `{generation,field}` references into SQL. Generation 0 is the
  /// current task, 1 the parent, 2 the grandparent, and 32768 the Main Program.
  String _resolveExpression(
    String expSyntax,
    Map<String, String> fieldRefs,
    List<Map<String, _AncestorField>> generationChain, {
    Map<String, String> expById = const {},
    Map<String, String> expMap = const {},
  }) {
    final expanded = _expandExpCalc(expSyntax, expById, expMap, const {});
    final resolved = expanded.replaceAllMapped(RegExp(r'\{(\d+)\s*,\s*(\d+)\}'), (match) {
      return _resolveFieldRef(
        match.group(1)!,
        match.group(2)!,
        fieldRefs,
        generationChain,
      );
    });

    return _translateToTsql(resolved);
  }

  /// Translates the uniPaaS operators and functions that map cleanly onto
  /// T-SQL. Anything unrecognised is passed through unchanged so the output
  /// stays comparable with the original expression.
  static String _translateToTsql(String expression) {
    final buffer = StringBuffer();
    var i = 0;

    while (i < expression.length) {
      final ch = expression[i];

      // String literals, including uniPaaS typed literals such as 'TRUE'LOG
      // and '01/01/1901'DATE.
      if (ch == "'") {
        final end = _endOfStringLiteral(expression, i);
        final literal = expression.substring(i, end);
        var j = end;
        while (j < expression.length && _isIdentifierPart(expression[j])) {
          j++;
        }
        final suffix = expression.substring(end, j).toUpperCase();
        buffer.write(_translateTypedLiteral(literal, suffix));
        i = j;
        continue;
      }

      // Gene - Dec 4, 2026: Preserve bracketed SQL identifiers verbatim without rewriting keywords or '&' inside them.
      if (ch == '[') {
        final end = _endOfBracketIdentifier(expression, i);
        buffer.write(expression.substring(i, end));
        i = end;
        continue;
      }

      // Gene - Dec 4, 2026: Preserve @variable identifiers verbatim so names like @not or @date are never rewritten.
      if (ch == '@') {
        var j = i + 1;
        while (j < expression.length && _isIdentifierPart(expression[j])) {
          j++;
        }
        buffer.write(expression.substring(i, j));
        i = j;
        continue;
      }

      // String concatenation.
      if (ch == '&') {
        buffer.write('+');
        i++;
        continue;
      }

      if (_isIdentifierStart(ch)) {
        var j = i;
        while (j < expression.length && _isIdentifierPart(expression[j])) {
          j++;
        }
        final word = expression.substring(i, j);
        final upper = word.toUpperCase();

        // Gene - Dec 4, 2026: Parse UniPaaS function calls recursively (excluding infix keywords AND/OR/MOD).
        if (upper != 'AND' && upper != 'OR' && upper != 'MOD') {
          var k = j;
          while (k < expression.length && (expression[k] == ' ' || expression[k] == '\t')) {
            k++;
          }
          if (k < expression.length && expression[k] == '(') {
            final closeIdx = _endOfBalancedParens(expression, k);
            final inner = closeIdx > k + 1 && expression[closeIdx - 1] == ')'
                ? expression.substring(k + 1, closeIdx - 1)
                : expression.substring(k + 1, closeIdx);
            final rawArgs = _splitTopLevelArgs(inner);
            final translatedArgs = [for (final arg in rawArgs) _translateToTsql(arg)];
            buffer.write(_translateFunctionCall(word, translatedArgs));
            i = closeIdx;
            continue;
          }
        }

        if (upper == 'MOD') {
          buffer.write('%');
        } else {
          buffer.write(_translateIdentifier(word));
        }
        i = j;
        continue;
      }

      buffer.write(ch);
      i++;
    }

    return _normalizeNullComparisons(buffer.toString());
  }

  // Gene - Dec 4, 2026: Rewrite UniPaaS function calls into equivalent T-SQL expressions.
  static String _translateFunctionCall(String name, List<String> a) {
    final upper = name.toUpperCase();
    switch (upper) {
      case 'IF':
        if (a.length == 3) {
          return 'CASE WHEN ${a[0]} THEN ${a[1]} ELSE ${a[2]} END';
        }
        break;
      case 'CASE':
        if (a.length >= 4 && a.length.isEven) {
          final whens = <String>[];
          for (var idx = 1; idx < a.length - 1; idx += 2) {
            whens.add('WHEN ${a[idx]} THEN ${a[idx + 1]}');
          }
          return 'CASE ${a[0]} ${whens.join(' ')} ELSE ${a.last} END';
        }
        break;
      case 'ISNULL':
        if (a.length == 1) return '(${a[0]} IS NULL)';
        break;
      case 'NULL':
        if (a.isEmpty) return 'NULL';
        break;
      case 'DATE':
        if (a.isEmpty) return 'CAST(GETDATE() AS DATE)';
        break;
      case 'TIME':
        if (a.isEmpty) return 'CAST(GETDATE() AS TIME)';
        break;
      case 'MID':
        if (a.length == 3) return 'SUBSTRING(${a[0]}, ${a[1]}, ${a[2]})';
        break;
      case 'INSTR':
        if (a.length == 2) return 'CHARINDEX(${a[1]}, ${a[0]})';
        break;
      case 'REPSTR':
        if (a.length == 3) return 'REPLACE(${a[0]}, ${a[1]}, ${a[2]})';
        break;
      case 'IN':
        if (a.length >= 2) return '(${a[0]} IN (${a.skip(1).join(', ')}))';
        break;
      case 'RANGE':
        if (a.length == 3) return '(${a[0]} BETWEEN ${a[1]} AND ${a[2]})';
        break;
      case 'STR':
        if (a.length == 2) return 'CAST(${a[0]} AS NVARCHAR(50))';
        break;
      case 'VAL':
        if (a.length == 2) return 'TRY_CAST(${a[0]} AS DECIMAL(18, 4))';
        break;
      case 'DSTR':
        if (a.length == 2) {
          // Gene - Dec 4, 2026: Map UniPaaS DStr picture formats to exact SQL Server CONVERT styles.
          final picArg = a[1].trim();
          final pic = (picArg.startsWith("'") && picArg.endsWith("'") && picArg.length >= 2)
              ? picArg.substring(1, picArg.length - 1).trim().toUpperCase()
              : '';
          switch (pic) {
            case 'YYYY-MM-DD':
              return 'CONVERT(VARCHAR(10), ${a[0]}, 23)';
            case 'YYYYMMDD':
              return 'CONVERT(VARCHAR(8), ${a[0]}, 112)';
            case 'DD/MM/YYYY':
            case '##/##/####':
              return 'CONVERT(VARCHAR(10), ${a[0]}, 103)';
            case 'YYYY/MM/DD':
              return 'CONVERT(VARCHAR(10), ${a[0]}, 111)';
            case 'DD-MM-YYYY':
              return 'CONVERT(VARCHAR(10), ${a[0]}, 105)';
            case 'DD/MM/YY':
              return 'CONVERT(VARCHAR(8), ${a[0]}, 3)';
            case 'DD-MM-YY':
              return 'CONVERT(VARCHAR(8), ${a[0]}, 5)';
            case 'YYMMDD':
              return 'CONVERT(VARCHAR(6), ${a[0]}, 12)';
            case 'MM/DD/YYYY':
              return 'CONVERT(VARCHAR(10), ${a[0]}, 101)';
            case 'YYYY':
              return 'CONVERT(VARCHAR(4), YEAR(${a[0]}))';
            default:
              return 'CONVERT(NVARCHAR(50), ${a[0]}, 103)';
          }
        }
        break;
      case 'DVAL':
        if (a.length == 2) return 'TRY_CONVERT(DATETIME, ${a[0]}, 103)';
        break;
      case 'GETPARAM':
        // Gene - Dec 4, 2026: Convert GetParam('Name') to @gp_Name parameter identifier.
        if (a.length == 1) {
          final arg = a[0].trim();
          if (arg.startsWith("'") && arg.endsWith("'") && arg.length >= 2) {
            final paramBody = arg.substring(1, arg.length - 1).trim();
            if (paramBody.isNotEmpty) {
              return '@gp_${_sanitiseName(paramBody)}';
            }
          }
        }
        break;
      case 'DOW':
        if (a.length == 1) return 'DATEPART(WEEKDAY, ${a[0]})';
        break;
      case 'ASCIICHR':
        if (a.length == 1) return 'CHAR(${a[0]})';
        break;
      case 'ASCIIVAL':
        if (a.length == 1) return 'ASCII(${a[0]})';
        break;
      case 'ADDTIME':
        if (a.length == 4) {
          var res = a[0];
          if (a[1] != '0') res = 'DATEADD(HOUR, ${a[1]}, $res)';
          if (a[2] != '0') res = 'DATEADD(MINUTE, ${a[2]}, $res)';
          if (a[3] != '0') res = 'DATEADD(SECOND, ${a[3]}, $res)';
          return res;
        }
        break;
      case 'TSTR':
        if (a.length == 2) return 'CONVERT(NVARCHAR(50), ${a[0]}, 108)';
        break;
      case 'ADDDATE':
        if (a.length == 4) {
          var res = a[0];
          if (a[1] != '0') res = 'DATEADD(YEAR, ${a[1]}, $res)';
          if (a[2] != '0') res = 'DATEADD(MONTH, ${a[2]}, $res)';
          if (a[3] != '0') res = 'DATEADD(DAY, ${a[3]}, $res)';
          return res;
        }
        break;
      case 'BOM':
        if (a.length == 1) return 'DATEFROMPARTS(YEAR(${a[0]}), MONTH(${a[0]}), 1)';
        break;
      case 'EOM':
        if (a.length == 1) return 'EOMONTH(${a[0]})';
        break;
      case 'BOY':
        if (a.length == 1) return 'DATEFROMPARTS(YEAR(${a[0]}), 1, 1)';
        break;
      case 'EOY':
        if (a.length == 1) return 'DATEFROMPARTS(YEAR(${a[0]}), 12, 31)';
        break;
      case 'CNDRANGE':
        if (a.length == 2) return 'CndRange(${a[0]}, ${a[1]})';
        break;
    }
    return '${_translateIdentifier(name)}(${a.join(', ')})';
  }

  // Gene - Dec 4, 2026: Rewrite = NULL and <> / != NULL into valid T-SQL IS NULL / IS NOT NULL outside quotes and brackets.
  static String _normalizeNullComparisons(String sql) {
    final out = StringBuffer();
    var i = 0;

    int? matchNullAfter(int pos) {
      var k = pos;
      while (k < sql.length && (sql[k] == ' ' || sql[k] == '\t')) {
        k++;
      }
      if (k + 4 <= sql.length && sql.substring(k, k + 4).toUpperCase() == 'NULL') {
        final end = k + 4;
        if (end == sql.length || !_isIdentifierPart(sql[end])) {
          return end;
        }
      }
      return null;
    }

    void writeWithLeadingSpace(String text) {
      final soFar = out.toString();
      if (soFar.isNotEmpty) {
        final last = soFar[soFar.length - 1];
        if (last != ' ' && last != '\t' && last != '\n' && last != '\r' && last != '(') {
          out.write(' ');
        }
      }
      out.write(text);
    }

    while (i < sql.length) {
      final ch = sql[i];
      if (ch == "'") {
        final end = _endOfStringLiteral(sql, i);
        out.write(sql.substring(i, end));
        i = end;
        continue;
      }
      if (ch == '[') {
        final end = _endOfBracketIdentifier(sql, i);
        out.write(sql.substring(i, end));
        i = end;
        continue;
      }
      if (sql.startsWith('<=', i) || sql.startsWith('>=', i)) {
        out.write(sql.substring(i, i + 2));
        i += 2;
        continue;
      }
      if (sql.startsWith('<>', i) || sql.startsWith('!=', i)) {
        final end = matchNullAfter(i + 2);
        if (end != null) {
          writeWithLeadingSpace('IS NOT NULL');
          i = end;
          continue;
        }
        out.write(sql.substring(i, i + 2));
        i += 2;
        continue;
      }
      if (ch == '=') {
        final end = matchNullAfter(i + 1);
        if (end != null) {
          writeWithLeadingSpace('IS NULL');
          i = end;
          continue;
        }
      }
      out.write(ch);
      i++;
    }
    return out.toString();
  }

  // Gene - Dec 4, 2026: Heuristic check for whether a T-SQL expression is already a boolean predicate (vs a scalar/BIT value).
  static bool _looksBooleanExpression(String expr) {
    var trimmed = expr.trim();
    if (trimmed.isEmpty) return false;
    while (trimmed.startsWith('(') &&
        trimmed.endsWith(')') &&
        _endOfBalancedParens(trimmed, 0) == trimmed.length) {
      trimmed = trimmed.substring(1, trimmed.length - 1).trim();
    }

    var depth = 0;
    var caseDepth = 0;
    var i = 0;
    while (i < trimmed.length) {
      final ch = trimmed[i];
      if (ch == "'") {
        i = _endOfStringLiteral(trimmed, i);
        continue;
      }
      if (ch == '[') {
        i = _endOfBracketIdentifier(trimmed, i);
        continue;
      }
      if (ch == '(') {
        depth++;
        i++;
        continue;
      }
      if (ch == ')') {
        if (depth > 0) depth--;
        i++;
        continue;
      }
      if (depth == 0) {
        if ((ch == '=' || ch == '<' || ch == '>') && caseDepth == 0) {
          return true;
        }
        if (ch == '!' && i + 1 < trimmed.length && trimmed[i + 1] == '=' && caseDepth == 0) {
          return true;
        }
        if (_isIdentifierStart(ch)) {
          var j = i;
          while (j < trimmed.length && _isIdentifierPart(trimmed[j])) {
            j++;
          }
          final upper = trimmed.substring(i, j).toUpperCase();
          if (upper == 'CASE') {
            caseDepth++;
          } else if (upper == 'END' && caseDepth > 0) {
            caseDepth--;
          } else if (caseDepth == 0 &&
              (upper == 'AND' ||
                  upper == 'OR' ||
                  upper == 'NOT' ||
                  upper == 'IS' ||
                  upper == 'LIKE' ||
                  upper == 'BETWEEN' ||
                  upper == 'IN')) {
            return true;
          }
          i = j;
          continue;
        }
      }
      i++;
    }
    return false;
  }

  /// uniPaaS writes typed constants as a quoted body plus a type suffix.
  /// Logical constants become bit literals; dates and times keep their text but
  /// are cast so SQL Server reads them unambiguously.
  static String _translateTypedLiteral(String literal, String suffix) {
    if (suffix.isEmpty) return literal;

    final body = literal.length >= 2 ? literal.substring(1, literal.length - 1) : '';
    switch (suffix) {
      case 'LOG':
        return body.toUpperCase() == 'TRUE' ? '1' : '0';
      case 'DATE':
        // Gene - Dec 4, 2026: UniPaaS zero/sentinel dates (01/01/1901, 00/00/0000) represent 1901-01-01 in SQL Server, not NULL.
        if (body.isEmpty) return 'NULL';
        if (body.startsWith('00/00/') ||
            body == '01/01/1901' ||
            body == '1901-01-01' ||
            body == '1901/01/01') {
          return "CONVERT(DATETIME, '1901-01-01', 120)";
        }
        // Gene - Dec 4, 2026: Handle ISO yyyy-mm-dd (120), US mm/dd/yyyy (101), and default dd/mm/yyyy (103) date literals.
        if (RegExp(r'^\d{4}[-/]\d{2}[-/]\d{2}$').hasMatch(body)) {
          return "CONVERT(DATETIME, '$body', 120)";
        }
        final parts = body.split(RegExp(r'[-/]'));
        if (parts.length == 3) {
          final p1 = int.tryParse(parts[0]) ?? 0;
          final p2 = int.tryParse(parts[1]) ?? 0;
          if (p2 > 12 && p1 >= 1 && p1 <= 12) {
            return "CONVERT(DATETIME, '$body', 101)";
          }
        }
        return "CONVERT(DATETIME, '$body', 103)";
      case 'TIME':
        if (body.isEmpty) return 'NULL';
        return "CONVERT(TIME, '$body')";
      default:
        // BLOB, VAR, EXP and friends have no literal SQL form; keep them
        // visible so the difference from uniPaaS is obvious.
        return '$literal$suffix';
    }
  }

  // Gene - Dec 4, 2026: Scan balanced [...] SQL identifiers respecting ]] escapes.
  static int _endOfBracketIdentifier(String s, int start) {
    var i = start + 1;
    while (i < s.length) {
      if (s[i] == ']') {
        if (i + 1 < s.length && s[i + 1] == ']') {
          i += 2;
          continue;
        }
        return i + 1;
      }
      i++;
    }
    return s.length;
  }

  // Gene - Dec 4, 2026: Find the closing ')' matching the '(' at openParenIndex, skipping quotes and brackets.
  static int _endOfBalancedParens(String s, int openParenIndex) {
    var depth = 0;
    var i = openParenIndex;
    while (i < s.length) {
      final ch = s[i];
      if (ch == "'") {
        i = _endOfStringLiteral(s, i);
        continue;
      }
      if (ch == '[') {
        i = _endOfBracketIdentifier(s, i);
        continue;
      }
      if (ch == '(') {
        depth++;
      } else if (ch == ')') {
        depth--;
        if (depth == 0) return i + 1;
      }
      i++;
    }
    return s.length;
  }

  // Gene - Dec 4, 2026: Split comma-separated function arguments at nesting depth 0.
  static List<String> _splitTopLevelArgs(String inner) {
    if (inner.trim().isEmpty) return const [];
    final args = <String>[];
    var depth = 0;
    var start = 0;
    var i = 0;
    while (i < inner.length) {
      final ch = inner[i];
      if (ch == "'") {
        i = _endOfStringLiteral(inner, i);
        continue;
      }
      if (ch == '[') {
        i = _endOfBracketIdentifier(inner, i);
        continue;
      }
      if (ch == '(') {
        depth++;
      } else if (ch == ')') {
        if (depth > 0) depth--;
      } else if (ch == ',' && depth == 0) {
        args.add(inner.substring(start, i).trim());
        start = i + 1;
      }
      i++;
    }
    args.add(inner.substring(start).trim());
    return args;
  }

  static int _endOfStringLiteral(String s, int start) {
    var i = start + 1;
    while (i < s.length) {
      if (s[i] == "'") {
        if (i + 1 < s.length && s[i + 1] == "'") {
          i += 2;
          continue;
        }
        return i + 1;
      }
      i++;
    }
    return s.length;
  }

  static bool _isIdentifierStart(String c) =>
      RegExp(r'[A-Za-z_]').hasMatch(c);

  static bool _isIdentifierPart(String c) =>
      RegExp(r'[A-Za-z0-9_]').hasMatch(c);

  /// uniPaaS function and keyword names that have a same-shaped T-SQL
  /// equivalent. Everything else keeps its uniPaaS spelling so the difference
  /// from the original expression stays visible.
  static const Map<String, String> _identifierTranslations = {
    'TRIM': 'TRIM',
    'UPPER': 'UPPER',
    'LOWER': 'LOWER',
    'AND': 'AND',
    'OR': 'OR',
    'NOT': 'NOT',
    'ABS': 'ABS',
    'ROUND': 'ROUND',
    'REPSTR': 'REPLACE',
    // InStr is deliberately not mapped to CHARINDEX: uniPaaS takes
    // (haystack, needle) and T-SQL takes (needle, haystack), so renaming it
    // would silently invert the arguments.
  };

  static String _translateIdentifier(String word) =>
      _identifierTranslations[word.toUpperCase()] ?? word;
}
