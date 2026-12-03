class GlobalVarInfo {
  final String fieldId;
  final String name;
  final String sqlType;

  GlobalVarInfo({
    required this.fieldId,
    required this.name,
    required this.sqlType,
  });
}

class ProgramParameter {
  final String fieldId;
  final String colId;
  final String name;
  final String type;
  final bool isParameter;

  /// Where the value comes from when it is not the caller's to supply — for a
  /// field read off an enclosing task's record, the task and column it came
  /// from. Empty for ordinary parameters.
  final String sourceNote;

  String currentValue;

  ProgramParameter({
    required this.fieldId,
    required this.colId,
    required this.name,
    required this.type,
    required this.isParameter,
    this.sourceNote = '',
    this.currentValue = '',
  });

  /// True when an enclosing task feeds this value in, rather than the caller.
  bool get isFromEnclosingTask => sourceNote.isNotEmpty;

  factory ProgramParameter.fromJson(Map<String, dynamic> json) {
    return ProgramParameter(
      fieldId: json['fieldId']?.toString() ?? '',
      colId: json['colId']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      type: json['type']?.toString() ?? 'ALPHA',
      isParameter: json['isParameter'] == true,
      sourceNote: json['sourceNote']?.toString() ?? '',
      currentValue: json['currentValue']?.toString() ?? '',
    );
  }

  Map<String, dynamic> toJson() => {
    'fieldId': fieldId,
    'colId': colId,
    'name': name,
    'type': type,
    'isParameter': isParameter,
    'sourceNote': sourceNote,
    'currentValue': currentValue,
  };

  ProgramParameter copyWith({String? currentValue}) {
    return ProgramParameter(
      fieldId: fieldId,
      colId: colId,
      name: name,
      type: type,
      isParameter: isParameter,
      sourceNote: sourceNote,
      currentValue: currentValue ?? this.currentValue,
    );
  }
}

class ProgramMetadata {
  final String id;
  final String filename;
  final String name;
  final List<ProgramParameter> parameters;
  final bool hasTables;

  ProgramMetadata({
    required this.id,
    required this.filename,
    required this.name,
    required this.parameters,
    this.hasTables = true,
  });

  factory ProgramMetadata.fromJson(Map<String, dynamic> json) {
    var paramsList = (json['parameters'] as List<dynamic>?) ?? [];
    return ProgramMetadata(
      id: json['id']?.toString() ?? '',
      filename: json['filename']?.toString() ?? '',
      name: json['name']?.toString() ?? '',
      parameters: paramsList.map((x) => ProgramParameter.fromJson(x)).toList(),
      hasTables: json['hasTables'] == null ? true : (json['hasTables'] == true),
    );
  }

  Map<String, dynamic> toJson() => {
    'id': id,
    'filename': filename,
    'name': name,
    'parameters': parameters.map((p) => p.toJson()).toList(),
    'hasTables': hasTables,
  };

  ProgramMetadata copyWith({
    String? id,
    String? filename,
    String? name,
    List<ProgramParameter>? parameters,
    bool? hasTables,
  }) {
    return ProgramMetadata(
      id: id ?? this.id,
      filename: filename ?? this.filename,
      name: name ?? this.name,
      parameters: parameters ?? this.parameters,
      hasTables: hasTables ?? this.hasTables,
    );
  }
}

/// Translates a uniPaaS field definition into a SQL Server type. Shared by the
/// program parser and the DataSources reader so both agree.
class UnipaasTypeMapper {
  static String sqlType({
    required String attrObj,
    String picture = '',
    int whole = 0,
    int dec = 0,
    int size = 0,
  }) {
    switch (attrObj.toUpperCase()) {
      case 'FIELD_NUMERIC':
        if (dec > 0) {
          // uniPaaS counts whole and decimal digits separately; SQL Server
          // wants total precision, which must be at least the scale.
          final precision = (whole > 0 ? whole : 18) + dec;
          return 'DECIMAL(${precision > 38 ? 38 : precision}, $dec)';
        }
        if (whole > 9) return 'BIGINT';
        return 'INT';
      case 'FIELD_ALPHA':
        // Gene - Dec 4, 2026: Prefer explicit byte/char Size when present, else sum multi-segment picture lengths.
        var len = size > 0 ? size : _pictureCharLength(picture);
        if (len <= 0) len = 255;
        return len > 4000 ? 'NVARCHAR(MAX)' : 'NVARCHAR($len)';
      case 'FIELD_UNICODE':
        // Gene - Dec 4, 2026: UniPaaS stores UTF-16 byte count in <Size> for FIELD_UNICODE (e.g. 64 -> 32 chars).
        final picLen = _pictureCharLength(picture);
        var len = size > 0 ? (size >= 2 ? size ~/ 2 : size) : picLen;
        if (len <= 0) len = 255;
        return len > 4000 ? 'NVARCHAR(MAX)' : 'NVARCHAR($len)';
      case 'FIELD_DATE':
        return 'DATETIME';
      case 'FIELD_TIME':
        return 'TIME';
      case 'FIELD_LOGICAL':
        return 'BIT';
      case 'FIELD_BLOB':
        return 'NVARCHAR(MAX)';
      default:
        final len = _pictureCharLength(picture);
        if (len > 0) {
          return len > 4000 ? 'NVARCHAR(MAX)' : 'NVARCHAR($len)';
        }
        return 'NVARCHAR(255)';
    }
  }

  // Gene - Dec 4, 2026: Sum directive counts across multi-segment UniPaaS pictures (e.g. U8-U4-U4-U4-U12 -> 32, UX14 -> 15).
  static int _pictureCharLength(String picture) {
    final trimmed = picture.trim();
    if (trimmed.isEmpty) return 0;
    final pure = int.tryParse(trimmed);
    if (pure != null) return pure;

    var total = 0;
    for (final m in RegExp(r'[A-Za-z#](\d+)?').allMatches(trimmed)) {
      final count = m.group(1);
      total += count != null ? int.parse(count) : 1;
    }
    return total;
  }
}

/// One column of a data object, as described by DataSources.xml.
class SchemaColumn {
  final String id; // column ISN (the `id` attribute)
  final String name; // logical/model name
  final String dbColumnName; // physical name used in SQL
  final String sqlType;
  // Gene - Dec 4, 2026: Track column nullability from NullAllowed / _FieldPhysical/@allowed_null.
  final bool allowsNull;

  SchemaColumn({
    required this.id,
    required this.name,
    required this.dbColumnName,
    this.sqlType = 'NVARCHAR(255)',
    this.allowsNull = false,
  });
}

/// A segment of a database index. [columnIsn] has already been translated from
/// the positional reference DataSources.xml uses into a column ISN.
class IndexSegment {
  final String columnIsn;
  final bool descending;

  IndexSegment({required this.columnIsn, this.descending = false});
}

class SchemaIndex {
  final String id;
  final String name;
  final List<IndexSegment> segments;

  /// Primary or single-mode index. A Link Query over a unique index returns at
  /// most one row, so it can be expressed as a plain LEFT JOIN.
  final bool unique;

  SchemaIndex({
    required this.id,
    required this.name,
    required this.segments,
    this.unique = false,
  });
}

class SchemaTable {
  final String id; // data object id (the `obj` referenced by tasks)
  final String name; // logical name
  final String physicalName; // real table name in the database
  final String dataSource; // connection name, e.g. MyFlo / Memory
  final bool isView;
  final Map<String, SchemaColumn> columnsByIsn;
  final List<SchemaColumn> columnsInOrder;
  final Map<String, SchemaIndex> indexesById;
  // Gene - Dec 4, 2026: Preserve positional index order so 1-based fallback lookups work when index IDs are non-sequential.
  final List<SchemaIndex> indexesInOrder;

  SchemaTable({
    required this.id,
    required this.name,
    required this.physicalName,
    required this.dataSource,
    this.isView = false,
    required this.columnsByIsn,
    required this.columnsInOrder,
    required this.indexesById,
    this.indexesInOrder = const [],
  });

  /// DataSources.xml refers to columns by 1-based position inside index
  /// segments, but tasks refer to them by ISN. This bridges the two.
  String? columnIsnAtPosition(int position) {
    if (position < 1 || position > columnsInOrder.length) return null;
    return columnsInOrder[position - 1].id;
  }
}

class SelectedColumn {
  final String fieldId;
  final String tableObj;

  /// Alias the column is qualified with. A task may link the same table more
  /// than once, so this is not necessarily the table name.
  final String tableName;

  /// Real table name behind [tableName].
  final String tableRealName;
  final String colId;
  final String colName;
  final String alias;
  final String initExpression;

  SelectedColumn({
    required this.fieldId,
    required this.tableObj,
    required this.tableName,
    String? tableRealName,
    required this.colId,
    required this.colName,
    required this.alias,
    this.initExpression = '',
  }) : tableRealName = tableRealName ?? tableName;
}

class JoinCondition {
  // Gene - Dec 4, 2026: Shared pattern to detect conditional CndRange expressions that do not guarantee a bound equality segment.
  static final RegExp _cndRangePattern = RegExp(r'\bCndRange\s*\(', caseSensitive: false);

  final String targetColName;
  final String sourceExpression;

  /// '=', '>=', '<=' or 'BETWEEN'. Ranges inside a link are real filters and
  /// must not be flattened into equality.
  final String operator;

  /// Upper bound, only meaningful when [operator] is 'BETWEEN'.
  final String upperExpression;

  JoinCondition({
    required this.targetColName,
    required this.sourceExpression,
    this.operator = '=',
    this.upperExpression = '',
  });

  // Gene - Dec 4, 2026: True when either bound uses CndRange(), meaning the key segment may be skipped at runtime.
  bool get isConditionalRange =>
      _cndRangePattern.hasMatch(sourceExpression) || _cndRangePattern.hasMatch(upperExpression);
}

class TableJoin {
  final String joinType;
  final String targetTableObj;
  final String targetTableName;

  /// Alias this link instance is addressed by, which differs from
  /// [targetTableName] when the same table is linked more than once.
  final String alias;

  /// Raw uniPaaS link mode: R=Link Query, O=Left Outer, J=Inner, W=Write,
  /// A=Create.
  final String mode;
  final List<JoinCondition> conditions;

  /// Index the link reads through, and whether that index is unique.
  final String indexId;
  final bool indexIsUnique;

  /// Columns of that index, in order. Used to make "first matching record"
  /// deterministic when the link is expressed as a TOP 1.
  final List<OrderByTerm> indexOrder;

  /// Descending link direction, which flips which record a Link Query keeps.
  final bool descending;

  final bool isSqlSource;

  // Gene - Dec 4, 2026: Optional runtime condition expression (<Condition Exp="..."/>) on the LNK line.
  final String conditionExpression;

  // Gene - Dec 4, 2026: Optional Success Indication virtual FieldID (LNK/@FieldID) recording whether the link matched a row.
  final String returnFieldId;

  TableJoin({
    required this.joinType,
    required this.targetTableObj,
    required this.targetTableName,
    String? alias,
    this.mode = 'R',
    required this.conditions,
    this.indexId = '',
    this.indexIsUnique = false,
    this.indexOrder = const [],
    this.descending = false,
    this.isSqlSource = true,
    this.conditionExpression = '',
    this.returnFieldId = '',
  }) : alias = alias ?? targetTableName;

  /// True when the alias differs from the table name and must be spelled out.
  bool get needsAlias => alias != targetTableName;

  /// The link matches at most one row only if it reads a unique index and
  /// binds every segment of it.
  bool get matchesAtMostOneRow {
    // Gene - Dec 4, 2026: Require strict non-conditional equality on every unique index segment so partial or CndRange links use TOP 1.
    if (!indexIsUnique || indexOrder.isEmpty) return false;
    final boundEqCols = conditions
        .where((c) => c.operator == '=' && !c.isConditionalRange)
        .map((c) => c.targetColName.toLowerCase())
        .toSet();
    return indexOrder.every((term) => boundEqCols.contains(term.colName.toLowerCase()));
  }

  bool get isWrite => mode == 'W' || mode == 'A';

  /// A Link Query keeps only the first matching record. When the link is
  /// guaranteed to match at most one row that is exactly a LEFT JOIN;
  /// otherwise a plain join would multiply rows and it needs
  /// OUTER APPLY (SELECT TOP 1 ...).
  // Gene - Dec 4, 2026: Include Link Validate (Mode="V") alongside Link Query (Mode="R") for single-row TOP 1 semantics.
  bool get needsTopOneApply => (mode == 'R' || mode == 'V') && !matchesAtMostOneRow;
}

class WhereCondition {
  final String tableName;
  final String colName;
  final String operator;
  final String valueExpression;

  /// Upper bound, only meaningful when [operator] is 'BETWEEN'.
  final String upperExpression;

  /// Set for conditions that came from a main-source Locate rather than a
  /// Range, so the generated SQL can say where they came from.
  final String origin;

  // Gene - Dec 4, 2026: True when valueExpression is already a standalone boolean T-SQL predicate.
  final bool isRawExpression;

  // Gene - Dec 4, 2026: Optional computed SQL LHS expression (used for virtual column ranges with CndRange/BETWEEN/LIKE).
  final String lhsExpression;

  WhereCondition({
    required this.tableName,
    required this.colName,
    required this.operator,
    required this.valueExpression,
    this.upperExpression = '',
    this.origin = 'Range',
    this.isRawExpression = false,
    this.lhsExpression = '',
  });
}

/// A value written to a column by an Update operation in the task's logic.
class ColumnAssignment {
  final String fieldId;
  final String tableObj;
  final String tableAlias;
  final String tableName;
  final String colName;
  final String expression;

  /// `Incremental` updates add to the current value instead of replacing it.
  final bool incremental;

  // Gene - Dec 4, 2026: Optional Update condition expression (<Condition Exp="..."/>) for conditional SET assignments.
  final String conditionExpression;

  ColumnAssignment({
    required this.fieldId,
    required this.tableObj,
    required this.tableAlias,
    required this.tableName,
    required this.colName,
    required this.expression,
    this.incremental = false,
    this.conditionExpression = '',
  });
}

class OrderByTerm {
  final String tableName;
  final String colName;
  final bool descending;

  OrderByTerm({
    required this.tableName,
    required this.colName,
    this.descending = false,
  });
}

/// An input argument passed into a Direct SQL task (:1, :2, etc.).
class DirectSqlArgument {
  final int index;
  final String id;
  final String expVal;
  final String expressionSyntax;
  final String value;

  DirectSqlArgument({
    required this.index,
    required this.id,
    required this.expVal,
    this.expressionSyntax = '',
    this.value = '',
  });
}

/// An output argument mapping a column selected by a Direct SQL task.
class DirectSqlOutArgument {
  final int index;
  final String variable;
  final String varName;
  final String sqlType;

  DirectSqlOutArgument({
    required this.index,
    required this.variable,
    this.varName = '',
    this.sqlType = '',
  });
}

/// Direct SQL configuration and query for a task.
class DirectSqlInfo {
  final String database;
  final String resultDatabase;
  final String sqlStatement;
  final List<DirectSqlArgument> inputArguments;
  final List<DirectSqlOutArgument> outputArguments;

  DirectSqlInfo({
    required this.database,
    required this.resultDatabase,
    required this.sqlStatement,
    this.inputArguments = const [],
    this.outputArguments = const [],
  });
}

class ParsedTask {
  final String taskId;
  final String taskIsn;
  final String? parentTaskId;
  final int level;

  /// Position in the task tree, the way uniPaaS Studio numbers it: a root task
  /// has an empty path and shows as the program's own number, its children are
  /// "1", "2", and their children "1.1", "1.2". Combined with the program
  /// number this reads as `#12.1`, matching the Studio title bar.
  final String hierarchyPath;
  final String description;
  final String mainTableObj;
  final String mainTableName;

  /// Alias the main source is qualified with; equal to [mainTableName] unless
  /// the same table is also linked.
  final String mainTableAlias;
  final List<SelectedColumn> columns;
  final List<TableJoin> joins;
  final List<WhereCondition> whereConditions;
  final List<ProgramParameter> parameters;
  final List<ParsedTask> subTasks;

  /// Verbatim WHERE fragment built from the task's SQL_WHERE_U token stream.
  final String sqlWhereClause;

  /// Values the task writes to columns, from its Update operations.
  final List<ColumnAssignment> assignments;

  /// Initial task mode: M=Modify, C=Create, D=Delete, Q=Query.
  final String initialMode;

  /// Tables owned by another uniPaaS component. Comps.xml gives their names
  /// but not their columns, so those stay unresolved.
  final List<String> externalTables;

  /// Derived from the main source index (or an explicit Sort block).
  final List<OrderByTerm> orderBy;

  /// Connection the main source lives on, e.g. MyFlo. Memory and XML sources
  /// are not real SQL tables.
  final String dataSource;
  final bool mainSourceIsSql;

  /// Direct SQL metadata if this task executes raw SQL.
  final DirectSqlInfo? directSql;

  // Gene - Dec 4, 2026: Task-level Range expression from <Information><Range Exp="..."/>.
  final String taskRangeExpression;

  // Gene - Dec 4, 2026: Main-source Locate conditions (cursor positioning in uniPaaS, emitted as comments rather than WHERE).
  final List<WhereCondition> locateConditions;

  // Gene - Dec 4, 2026: Task-level <MAGIC_SQL val="N"/> expression filter.
  final String magicSqlWhere;

  ParsedTask({
    required this.taskId,
    this.taskIsn = '1',
    this.parentTaskId,
    this.level = 0,
    this.hierarchyPath = '',
    required this.description,
    required this.mainTableObj,
    required this.mainTableName,
    String? mainTableAlias,
    required this.columns,
    required this.joins,
    required this.whereConditions,
    this.parameters = const [],
    this.subTasks = const [],
    this.sqlWhereClause = '',
    this.assignments = const [],
    this.initialMode = '',
    this.externalTables = const [],
    this.orderBy = const [],
    this.dataSource = '',
    this.mainSourceIsSql = true,
    this.directSql,
    this.taskRangeExpression = '',
    this.locateConditions = const [],
    this.magicSqlWhere = '',
  }) : mainTableAlias = mainTableAlias ?? mainTableName;

  bool get isChild => level > 0 || (parentTaskId != null && parentTaskId!.isNotEmpty);

  bool get hasSubTasks => subTasks.isNotEmpty;

  bool get isDirectSql => directSql != null;

  /// The full label, given the program's position in the list: `#12` for a root
  /// task, `#12.1.2` for a grandchild.
  String numberWithin(String programNumber) =>
      hierarchyPath.isEmpty ? '#$programNumber' : '#$programNumber.$hierarchyPath';

  bool get hasDataSource =>
      isDirectSql ||
      (mainTableObj.isNotEmpty && mainTableObj != '0') ||
      joins.isNotEmpty;

  List<ParsedTask> get allDescendantsFlattened {
    final list = <ParsedTask>[this];
    for (final child in subTasks) {
      list.addAll(child.allDescendantsFlattened);
    }
    return list;
  }
}

class ParsedProgram {
  final String id;
  final String filename;
  final String name;
  final List<ParsedTask> tasks;
  final List<ProgramParameter> extractedParameters;
  final Map<String, GlobalVarInfo> mainProgramGlobals;

  ParsedProgram({
    required this.id,
    required this.filename,
    required this.name,
    required this.tasks,
    this.extractedParameters = const [],
    this.mainProgramGlobals = const {},
  });

  List<ParsedTask> get allTasksFlattened {
    final list = <ParsedTask>[];
    for (final task in tasks) {
      list.addAll(task.allDescendantsFlattened);
    }
    return list;
  }

  bool get hasTables => allTasksFlattened.any((t) => t.hasDataSource);
}
