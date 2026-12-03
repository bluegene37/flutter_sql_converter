// Gene - Dec 4, 2026: Regression tests covering UniPaaS XML parser & T-SQL generator accuracy fixes.
import 'dart:io';
import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_sql_converter/models/unipaas_models.dart';
import 'package:flutter_sql_converter/services/schema_service.dart';
import 'package:flutter_sql_converter/services/sql_generator_service.dart';
import 'package:flutter_sql_converter/services/xml_parser_service.dart';

const _baseDataSources = '''<?xml version="1.0" encoding="UTF-8"?>
<Application>
  <DataObjects>
    <DataObject PhysicalName="dJobs" data_source="MyFlo" id="7" name="dJobs">
      <ObjectType val="T"/>
      <Columns>
        <Column id="1" name="jobID">
          <PropertyList model="FIELD">
            <Model attr_obj="FIELD_NUMERIC" id="1"/>
            <_Whole id="182" val="10"/>
            <DbColumnName id="178" val="jobID"/>
          </PropertyList>
        </Column>
        <Column id="4" name="jobCompany">
          <PropertyList model="FIELD">
            <Model attr_obj="FIELD_NUMERIC" id="1"/>
            <_Whole id="182" val="6"/>
            <DbColumnName id="178" val="jobCompany"/>
          </PropertyList>
        </Column>
        <Column id="9" name="jobStatus">
          <PropertyList model="FIELD">
            <Model attr_obj="FIELD_ALPHA" id="1"/>
            <Picture id="157" valUnicode="20"/>
            <DbColumnName id="178" val="jobStatus"/>
          </PropertyList>
        </Column>
        <Column id="12" name="jobDate">
          <PropertyList model="FIELD">
            <Model attr_obj="FIELD_DATE" id="1"/>
            <DbColumnName id="178" val="jobDate"/>
          </PropertyList>
        </Column>
      </Columns>
      <Indexes>
        <Index id="1" name="jobsPk">
          <Mode val="S"/>
          <Primary val="Y"/>
          <Segments>
            <Segment><Size val="4"/><Column val="1"/><Order val="A"/></Segment>
          </Segments>
        </Index>
        <Index id="2" name="jobsByCompany">
          <Mode val="N"/>
          <Segments>
            <Segment><Size val="4"/><Column val="2"/><Order val="A"/></Segment>
          </Segments>
        </Index>
      </Indexes>
    </DataObject>
    <DataObject PhysicalName="dCustomers" data_source="MyFlo" id="9" name="dCustomers">
      <ObjectType val="T"/>
      <Columns>
        <Column id="1" name="custID">
          <PropertyList model="FIELD">
            <Model attr_obj="FIELD_NUMERIC" id="1"/>
            <_Whole id="182" val="10"/>
            <DbColumnName id="178" val="custID"/>
          </PropertyList>
        </Column>
        <Column id="2" name="custSubID">
          <PropertyList model="FIELD">
            <Model attr_obj="FIELD_NUMERIC" id="1"/>
            <_Whole id="182" val="6"/>
            <DbColumnName id="178" val="custSubID"/>
          </PropertyList>
        </Column>
        <Column id="3" name="custName">
          <PropertyList model="FIELD">
            <Model attr_obj="FIELD_ALPHA" id="1"/>
            <Picture id="157" valUnicode="50"/>
            <DbColumnName id="178" val="custName"/>
          </PropertyList>
        </Column>
      </Columns>
      <Indexes>
        <Index id="1" name="custCompositePk">
          <Mode val="S"/>
          <Primary val="Y"/>
          <Segments>
            <Segment><Size val="4"/><Column val="1"/><Order val="A"/></Segment>
            <Segment><Size val="4"/><Column val="2"/><Order val="A"/></Segment>
          </Segments>
        </Index>
        <Index id="2" name="custByName">
          <Mode val="N"/>
          <Segments>
            <Segment><Size val="50"/><Column val="3"/><Order val="A"/></Segment>
          </Segments>
        </Index>
      </Indexes>
    </DataObject>
    <DataObject PhysicalName="dbo.dAudit" data_source="MyFlo" id="15" name="dAudit">
      <ObjectType val="T"/>
      <Columns>
        <Column id="1" name="auditID">
          <PropertyList model="FIELD">
            <Model attr_obj="FIELD_NUMERIC" id="1"/>
            <_Whole id="182" val="10"/>
            <DbColumnName id="178" val="auditID"/>
          </PropertyList>
        </Column>
        <Column id="2" name="auditNote">
          <PropertyList model="FIELD">
            <Model attr_obj="FIELD_ALPHA" id="1"/>
            <Picture id="157" valUnicode="50"/>
            <DbColumnName id="178" val="auditNote"/>
          </PropertyList>
        </Column>
      </Columns>
    </DataObject>
    <DataObject PhysicalName="memTemp" data_source="Memory Tables" id="20" name="memTemp">
      <ObjectType val="T"/>
      <Columns>
        <Column id="1" name="tmpKey">
          <PropertyList model="FIELD">
            <Model attr_obj="FIELD_NUMERIC" id="1"/>
            <_Whole id="182" val="6"/>
            <DbColumnName id="178" val="tmpKey"/>
          </PropertyList>
        </Column>
      </Columns>
    </DataObject>
  </DataObjects>
</Application>''';

SchemaService _schema() => SchemaService()..parseDataSourcesString(_baseDataSources);

void main() {
  test('task-scoped XML lookup prevents subtask SQL_FORM, DATAVIEW_SRC IDX, and SQL_WHERE_U from leaking to parent', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="Parent Normal Task" id="10" ISN_2="1"/>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="R"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Task>
      <Header Description="Child Direct SQL" id="11" ISN_2="2"><SQL val="Y"/></Header>
      <Information><DB comp="-1" obj="9"/></Information>
      <SQL_FORM DB="MyFlo" RESTAB="MyFlo">
        <SQL_STMT_U val="SELECT custID FROM dCustomers"/>
      </SQL_FORM>
      <SQL_WHERE_U>
        <TOKEN><CODE val="3"/><STR_U val="custID &gt; 0"/></TOKEN>
      </SQL_WHERE_U>
      <TaskLogic><LogicUnit><LogicLines>
        <LogicLine><DATAVIEW_SRC IDX="2" Type="Q"/></LogicLine>
      </LogicLines></LogicUnit></TaskLogic>
    </Task>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_10.xml')!;
    final parent = program.tasks.single;
    final child = parent.subTasks.single;

    expect(parent.isDirectSql, isFalse);
    expect(parent.orderBy, isEmpty);
    expect(parent.sqlWhereClause, isEmpty);
    expect(child.isDirectSql, isTrue);
    expect(child.sqlWhereClause, equals('custID > 0'));
    expect(child.orderBy.single.colName, equals('custName'));
  });

  test('Main source Locate stays out of WHERE while linked Range filters outer DataView', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="T" id="1" ISN_2="1"/>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="R"/><Locate MAX="1" MIN="1"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="4"/><Type val="R"/></Select></LogicLine>
      <LogicLine><LNK Mode="O" Key="1"><DB comp="-1" obj="9"/></LNK></LogicLine>
      <LogicLine><Select FieldID="3"><Column val="1"/><Type val="R"/><Locate MAX="2" MIN="2"/></Select></LogicLine>
      <LogicLine><Select FieldID="4"><Column val="3"/><Type val="R"/><Range MAX="3" MIN="3"/></Select></LogicLine>
      <LogicLine><END_LINK/></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="100"/><ExpAttribute val="N"/></Expression>
      <Expression id="2"><ExpSyntax val="{0,2}"/><ExpAttribute val="N"/></Expression>
      <Expression id="3"><ExpSyntax val="'ACME'"/><ExpAttribute val="A"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final task = program.tasks.single;
    expect(task.locateConditions.length, 1);
    expect(task.whereConditions.length, 1);
    expect(task.whereConditions.single.tableName, equals('dCustomers'));
    expect(task.whereConditions.single.colName, equals('custName'));

    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains("WHERE [dCustomers].[custName] = 'ACME'"));
    expect(sql, contains('-- Initial cursor Locate'));
    expect(sql, contains('--   [dJobs].[jobID] = 100'));
    expect(sql, isNot(contains('WHERE [dJobs].[jobID] = 100')));
  });

  test('skips disabled/Condition=N links, disabled selects, disabled/handler updates, and emits active LNK conditions', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="T" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="p_IncludeCust"><PropertyList model="FIELD"><Model attr_obj="FIELD_LOGICAL"/></PropertyList></Column>
    </Columns></Resource>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic>
      <LogicUnit><Level val="R"/><Type val="M"/><LogicLines>
        <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
        <LogicLine><Select FieldID="1"><Column val="1"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
        <LogicLine><Select FieldID="2"><Column val="1"/><Type val="R"/></Select></LogicLine>
        <LogicLine><Select FieldID="3" Disabled="1"><Column val="9"/><Type val="R"/></Select></LogicLine>
        <LogicLine><LNK Mode="O" Disabled="1"><DB comp="-1" obj="9"/></LNK></LogicLine>
        <LogicLine><Select FieldID="4"><Column val="1"/><Type val="R"/><Locate MAX="1" MIN="1"/></Select></LogicLine>
        <LogicLine><END_LINK/></LogicLine>
        <LogicLine><LNK Mode="J"><Condition val="78"/><DB comp="-1" obj="9"/></LNK></LogicLine>
        <LogicLine><Select FieldID="5"><Column val="1"/><Type val="R"/><Locate MAX="1" MIN="1"/></Select></LogicLine>
        <LogicLine><END_LINK/></LogicLine>
        <LogicLine><LNK Mode="O" Key="1"><Condition Exp="2"/><DB comp="-1" obj="9"/></LNK></LogicLine>
        <LogicLine><Select FieldID="6"><Column val="1"/><Type val="R"/><Locate MAX="1" MIN="1"/></Select></LogicLine>
        <LogicLine><Select FieldID="7"><Column val="3"/><Type val="R"/></Select></LogicLine>
        <LogicLine><END_LINK/></LogicLine>
      </LogicLines></LogicUnit>
      <LogicUnit><Level val="H"/><Type val="U"/><LogicLines>
        <LogicLine><Update><FieldID val="2"/><WithValue val="3"/></Update></LogicLine>
      </LogicLines></LogicUnit>
      <LogicUnit><Level val="R"/><Type val="S"/><LogicLines>
        <LogicLine><BLOCK><Condition val="N"/></BLOCK></LogicLine>
        <LogicLine><Update><FieldID val="2"/><WithValue val="3"/></Update></LogicLine>
        <LogicLine><END_BLK/></LogicLine>
        <LogicLine><Update Disabled="1"><FieldID val="2"/><WithValue val="3"/></Update></LogicLine>
      </LogicLines></LogicUnit>
    </TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="{0,2}"/><ExpAttribute val="N"/></Expression>
      <Expression id="2"><ExpSyntax val="{0,1} = 'TRUE'LOG"/><ExpAttribute val="B"/></Expression>
      <Expression id="3"><ExpSyntax val="999"/><ExpAttribute val="N"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final task = program.tasks.single;
    expect(task.joins.length, 1);
    expect(task.joins.single.alias, equals('dCustomers'));
    expect(task.joins.single.conditionExpression, equals('@p_IncludeCust = 1'));
    expect(task.columns.map((c) => c.colName), ['jobID', 'custID', 'custName']);
    expect(task.assignments, isEmpty);

    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('LEFT OUTER JOIN [dCustomers] WITH (NOLOCK)'));
    expect(sql, contains('AND (@p_IncludeCust = 1)'));
  });

  test('Link Return Code FieldID translates Range=FALSE/TRUE and Task Range Exp into IS NULL / IS NOT NULL', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="AntiJoin" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="v_Found"><PropertyList model="FIELD"><Model attr_obj="FIELD_LOGICAL"/></PropertyList></Column>
    </Columns></Resource>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="4"/><Type val="R"/></Select></LogicLine>
      <LogicLine><LNK Mode="O" FieldID="10" Key="1"><DB comp="-1" obj="9"/></LNK></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="1"/><Type val="R"/><Locate MAX="1" MIN="1"/></Select></LogicLine>
      <LogicLine><END_LINK/></LogicLine>
      <LogicLine><Select FieldID="10"><Column val="1"/><Type val="V"/><Range MAX="2" MIN="2"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="{0,1}"/><ExpAttribute val="N"/></Expression>
      <Expression id="2"><ExpSyntax val="'FALSE'LOG"/><ExpAttribute val="B"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('WHERE [dCustomers].[custID] IS NULL'));
  });

  test('Computed virtual ASS + Range and Task-level Information/Range Exp and Direction=D work', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="TaskRange" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="v_IsBig"><PropertyList model="FIELD"><Model attr_obj="FIELD_LOGICAL"/></PropertyList></Column>
      <Column id="2" name="v_FoundCust"><PropertyList model="FIELD"><Model attr_obj="FIELD_LOGICAL"/></PropertyList></Column>
    </Columns></Resource>
    <Information>
      <DB comp="-1" obj="7"/>
      <Range Direction="D" Exp="4"/>
    </Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC IDX="1" Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="R"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="4"/><Type val="R"/></Select></LogicLine>
      <LogicLine><Select FieldID="3"><Column val="1"/><Type val="V"/><ASS val="1"/><Range MAX="2" MIN="2"/></Select></LogicLine>
      <LogicLine><LNK Mode="O" FieldID="10" Key="1"><DB comp="-1" obj="9"/></LNK></LogicLine>
      <LogicLine><Select FieldID="4"><Column val="1"/><Type val="R"/><Locate MAX="3" MIN="3"/></Select></LogicLine>
      <LogicLine><END_LINK/></LogicLine>
      <LogicLine><Select FieldID="10"><Column val="2"/><Type val="V"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="{0,1} &gt; 100"/><ExpAttribute val="B"/></Expression>
      <Expression id="2"><ExpSyntax val="'TRUE'LOG"/><ExpAttribute val="B"/></Expression>
      <Expression id="3"><ExpSyntax val="{0,2}"/><ExpAttribute val="N"/></Expression>
      <Expression id="4"><ExpSyntax val="NOT({0,10})"/><ExpAttribute val="B"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('WHERE ([dJobs].[jobID] > 100)'));
    expect(sql, contains('AND (([dCustomers].[custID] IS NULL))'));
    expect(sql, contains('ORDER BY [dJobs].[jobID] DESC'));
  });

  test('CndRange expands =, BETWEEN, and NULL bounds into valid T-SQL', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="CndRangeTask" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="p_Status"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="20"/></PropertyList></Column>
      <Column id="2" name="p_UseMaxDate"><PropertyList model="FIELD"><Model attr_obj="FIELD_LOGICAL"/></PropertyList></Column>
      <Column id="3" name="p_MaxDate"><PropertyList model="FIELD"><Model attr_obj="FIELD_DATE"/></PropertyList></Column>
    </Columns></Resource>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="2"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
      <LogicLine><Select FieldID="3"><Column val="3"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
      <LogicLine><Select FieldID="4"><Column val="9"/><Type val="R"/><Range MAX="1" MIN="1"/></Select></LogicLine>
      <LogicLine><Select FieldID="5"><Column val="12"/><Type val="R"/><Range MAX="3" MIN="2"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="CndRange({0,1} &lt;&gt; '', {0,1})"/><ExpAttribute val="A"/></Expression>
      <Expression id="2"><ExpSyntax val="'01/01/1901'DATE"/><ExpAttribute val="D"/></Expression>
      <Expression id="3"><ExpSyntax val="CndRange({0,2} = 'TRUE'LOG, {0,3})"/><ExpAttribute val="D"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains("(NOT (@p_Status <> '') OR [dJobs].[jobStatus] = @p_Status)"));
    expect(
      sql,
      contains("AND [dJobs].[jobDate] >= CONVERT(DATETIME, '1901-01-01', 120) AND (NOT (@p_UseMaxDate = 1) OR [dJobs].[jobDate] <= @p_MaxDate)"),
    );
  });

  test('CndRange with NULL() or empty date bound uses IS NULL', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="CndRangeNull" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="p_UseMaxDate"><PropertyList model="FIELD"><Model attr_obj="FIELD_LOGICAL"/></PropertyList></Column>
      <Column id="2" name="p_MaxDate"><PropertyList model="FIELD"><Model attr_obj="FIELD_DATE"/></PropertyList></Column>
    </Columns></Resource>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="2"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
      <LogicLine><Select FieldID="3"><Column val="12"/><Type val="R"/><Range MAX="2" MIN="1"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="''DATE"/><ExpAttribute val="D"/></Expression>
      <Expression id="2"><ExpSyntax val="CndRange({0,1} = 'TRUE'LOG, {0,2})"/><ExpAttribute val="D"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('([dJobs].[jobDate] IS NULL OR (NOT (@p_UseMaxDate = 1) OR [dJobs].[jobDate] <= @p_MaxDate))'));
  });

  test('UniPaaS expression translator handles functions, NULL comparisons, wildcards, and bracket/param protection', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="Exprs" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="not"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="10"/></PropertyList></Column>
    </Columns></Resource>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="1"/><Type val="R"/><ASS val="1"/></Select></LogicLine>
      <LogicLine><Select FieldID="3"><Column val="9"/><Type val="R"/><Range MAX="14" MIN="14"/></Select></LogicLine>
      <LogicLine><Select FieldID="4"><Column val="4"/><Type val="R"/><Range MAX="15" MIN="15"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="IF({0,2} = NULL(), 0, CASE({0,4}, 1, 10, 2, 20, 30))"/><ExpAttribute val="N"/></Expression>
      <Expression id="2"><ExpSyntax val="ISNULL({0,2})"/><ExpAttribute val="B"/></Expression>
      <Expression id="3"><ExpSyntax val="ISNULL({0,2}, 0)"/><ExpAttribute val="N"/></Expression>
      <Expression id="4"><ExpSyntax val="InStr({0,3}, 'ABC') &gt; 0 AND Mid({0,3}, 1, 2) = 'AB'"/><ExpAttribute val="B"/></Expression>
      <Expression id="5"><ExpSyntax val="IN({0,3}, 'A', 'B') AND Range({0,2}, 1, 5)"/><ExpAttribute val="B"/></Expression>
      <Expression id="6"><ExpSyntax val="AddDate(Date(), 1, 2, 0)"/><ExpAttribute val="D"/></Expression>
      <Expression id="7"><ExpSyntax val="BOM(Date()) &amp; EOM(Date())"/><ExpAttribute val="A"/></Expression>
      <Expression id="8"><ExpSyntax val="10 MOD 3"/><ExpAttribute val="N"/></Expression>
      <Expression id="9"><ExpSyntax val="RepStr({0,3}, 'a', 'b')"/><ExpAttribute val="A"/></Expression>
      <Expression id="10"><ExpSyntax val="[repstr] &amp; [P&amp;L] &amp; {0,1} &amp; 'x MOD y'"/><ExpAttribute val="A"/></Expression>
      <Expression id="11"><ExpSyntax val="{0,3} &lt;&gt; NULL()"/><ExpAttribute val="B"/></Expression>
      <Expression id="12"><ExpSyntax val="Time()"/><ExpAttribute val="T"/></Expression>
      <Expression id="13"><ExpSyntax val="'2026-12-04'DATE"/><ExpAttribute val="D"/></Expression>
      <Expression id="14"><ExpSyntax val="TRIM({0,1}) &amp; '*'"/><ExpAttribute val="A"/></Expression>
      <Expression id="15"><ExpSyntax val="NULL()"/><ExpAttribute val="N"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final parser = XmlParserService(_schema());
    final program = parser.parseProgramString(xml, 'Prg_1.xml')!;
    final task = program.tasks.single;
    expect(task.columns.first.initExpression,
        equals('CASE WHEN [dJobs].[jobID] IS NULL THEN 0 ELSE CASE [dJobs].[jobCompany] WHEN 1 THEN 10 WHEN 2 THEN 20 ELSE 30 END END'));

    // Verify all expression syntax translations directly via Range Exp / sql output and parser helpers
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains("[dJobs].[jobStatus] LIKE TRIM(@not) + '%'"));
    expect(sql, contains('[dJobs].[jobCompany] IS NULL'));

    // Also test a task using the remaining expressions in Task Range Exp so we verify end-to-end
    const rangeExprXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="T2" id="2" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="not"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="10"/></PropertyList></Column>
    </Columns></Resource>
    <Information><DB comp="-1" obj="7"/><Range Exp="1"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="1"/><Type val="R"/></Select></LogicLine>
      <LogicLine><Select FieldID="3"><Column val="9"/><Type val="R"/></Select></LogicLine>
      <LogicLine><Select FieldID="4"><Column val="12"/><Type val="R"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="ISNULL({0,2}) AND ISNULL({0,2}, 0) = 0 AND InStr({0,3}, 'X') &gt; 0 AND Mid({0,3}, 1, 2) = 'AB' AND IN({0,3}, 'A', 'B') AND Range({0,2}, 1, 5) AND {0,4} &gt;= AddDate(BOM(Date()), 0, 1, 0) AND {0,4} &lt;= EOM('2026-12-04'DATE) AND (10 MOD 3) = 1 AND RepStr([repstr], 'a', 'b') &lt;&gt; NULL() AND [P&amp;L] = {0,1} &amp; 'x MOD y'"/><ExpAttribute val="B"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final p2 = parser.parseProgramString(rangeExprXml, 'Prg_2.xml')!;
    final r = p2.tasks.single.taskRangeExpression;
    expect(r, contains('([dJobs].[jobID] IS NULL)'));
    expect(r, contains('ISNULL([dJobs].[jobID], 0) = 0'));
    expect(r, contains("CHARINDEX('X', [dJobs].[jobStatus]) > 0"));
    expect(r, contains("SUBSTRING([dJobs].[jobStatus], 1, 2) = 'AB'"));
    expect(r, contains("([dJobs].[jobStatus] IN ('A', 'B'))"));
    expect(r, contains('([dJobs].[jobID] BETWEEN 1 AND 5)'));
    expect(r, contains('DATEADD(MONTH, 1, DATEFROMPARTS(YEAR(CAST(GETDATE() AS DATE)), MONTH(CAST(GETDATE() AS DATE)), 1))'));
    expect(r, contains("EOMONTH(CONVERT(DATETIME, '2026-12-04', 120))"));
    expect(r, contains('(10 % 3) = 1'));
    expect(r, contains("REPLACE([repstr], 'a', 'b') IS NOT NULL"));
    expect(r, contains("[P&L] = @not + 'x MOD y'"));
  });

  test('matchesAtMostOneRow enforces strict composite unique index + Link Validate Mode=V + self-join OUTER APPLY [_lnk]', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="Joins" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="p_Sub"><PropertyList model="FIELD"><Model attr_obj="FIELD_NUMERIC"/></PropertyList></Column>
    </Columns></Resource>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="4"/><Type val="R"/></Select></LogicLine>
      <LogicLine><LNK Mode="R" Key="1"><DB comp="-1" obj="9"/></LNK></LogicLine>
      <LogicLine><Select FieldID="3"><Column val="1"/><Type val="R"/><Locate MAX="1" MIN="1"/></Select></LogicLine>
      <LogicLine><END_LINK/></LogicLine>
      <LogicLine><LNK Mode="V" Key="2"><DB comp="-1" obj="9"/></LNK></LogicLine>
      <LogicLine><Select FieldID="4"><Column val="3"/><Type val="R"/><Locate MAX="2" MIN="2"/></Select></LogicLine>
      <LogicLine><END_LINK/></LogicLine>
      <LogicLine><LNK Mode="R" Key="2"><DB comp="-1" obj="7"/></LNK></LogicLine>
      <LogicLine><Select FieldID="5"><Column val="4"/><Type val="R"/><Locate MAX="1" MIN="1"/></Select></LogicLine>
      <LogicLine><END_LINK/></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="{0,2}"/><ExpAttribute val="N"/></Expression>
      <Expression id="2"><ExpSyntax val="'X'"/><ExpAttribute val="A"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final joins = program.tasks.single.joins;
    // Composite unique PK (custID, custSubID) with only custID bound -> NOT guaranteed 1 row -> TOP 1
    expect(joins[0].matchesAtMostOneRow, isFalse);
    expect(joins[0].needsTopOneApply, isTrue);
    // Link Validate Mode="V" -> TOP 1
    expect(joins[1].needsTopOneApply, isTrue);
    // Self-join OUTER APPLY on dJobs uses inner [_lnk] alias
    expect(joins[2].alias, equals('dJobs_2'));
    expect(joins[2].needsTopOneApply, isTrue);

    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('FROM [dJobs] AS [_lnk] WITH (NOLOCK)'));
    expect(sql, contains('WHERE [_lnk].[jobCompany] = [dJobs].[jobCompany]'));
    expect(sql, contains('ORDER BY [_lnk].[jobCompany]'));
    expect(sql, contains(') AS [dJobs_2]'));
  });

  test('SQL_WHERE_U resolves <Parent> ancestor and global references and declares them', () {
    const mainXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task MainProgram="Y">
    <Header Description="Main Program" id="1"/>
    <Resource><Columns>
      <Column id="1" name="g_TenantId"><PropertyList model="FIELD"><Model attr_obj="FIELD_NUMERIC"/><_Whole val="6"/></PropertyList></Column>
    </Columns></Resource>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="V"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
  </Task>
</Programs></ProgramsRepository></Application>''';

    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="Parent" id="2" ISN_2="1"/>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="4"/><Type val="R"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Task>
      <Header Description="Child" id="2" ISN_2="2"/>
      <Information><DB comp="-1" obj="9"/></Information>
      <SQL_WHERE_U>
        <TOKEN><CODE val="2"/><VAR_ISN val="1"/></TOKEN>
        <TOKEN><CODE val="3"/><STR_U val=" = "/></TOKEN>
        <TOKEN><CODE val="1"/><VAR_ISN val="1"/><Parent val="1"/></TOKEN>
        <TOKEN><CODE val="3"/><STR_U val=" AND [dCustomers].[custSubID] = "/></TOKEN>
        <TOKEN><CODE val="1"/><VAR_ISN val="1"/><Parent val="32768"/></TOKEN>
      </SQL_WHERE_U>
      <TaskLogic><LogicUnit><LogicLines>
        <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
        <LogicLine><Select FieldID="1"><Column val="1"/><Type val="R"/></Select></LogicLine>
      </LogicLines></LogicUnit></TaskLogic>
    </Task>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final parser = XmlParserService(_schema())..parseMainProgramGlobals(mainXml);
    final program = parser.parseProgramString(xml, 'Prg_2.xml')!;
    final child = program.tasks.single.subTasks.single;
    expect(child.sqlWhereClause,
        equals('[dCustomers].[custID] = @parent_jobCompany AND [dCustomers].[custSubID] = @g_TenantId'));

    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
      selectedTask: child,
    );
    expect(sql, contains('DECLARE @parent_jobCompany INT = NULL;'));
    expect(sql, contains('DECLARE @g_TenantId INT = NULL;'));
  });

  test('Direct SQL handles <INARG><Variable>, <OUTARG> by FieldID, and injectValues without double-quoting', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="Direct" id="50" ISN_2="1"><SQL val="Y"/></Header>
    <Resource><Columns>
      <Column id="1" name="p_Dept"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="20"/></PropertyList></Column>
      <Column id="2" name="v_OutCount"><PropertyList model="FIELD"><Model attr_obj="FIELD_NUMERIC"/><_Whole val="8"/></PropertyList></Column>
    </Columns></Resource>
    <Information><DB comp="-1"/></Information>
    <SQL_FORM DB="MyFlo" RESTAB="MyFlo">
      <SQL_STMT_U val="SELECT COUNT(*) FROM dJobs WHERE Dept = ':1' AND Active = :2"/>
      <INARG><Arguments>
        <Argument><id val="1"/><Variable val="3"/></Argument>
        <Argument><id val="2"/><Exp val="1"/></Argument>
      </Arguments></INARG>
      <OUTARG><Arguments>
        <Argument Variable="9"><id val="1"/></Argument>
      </Arguments></OUTARG>
    </SQL_FORM>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="Q"/></LogicLine>
      <LogicLine><Select FieldID="3"><Column val="1"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
      <LogicLine><Select FieldID="9"><Column val="2"/><Type val="V"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="1"/><ExpAttribute val="N"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_50.xml')!;
    final task = program.tasks.single;
    expect(task.directSql!.inputArguments[0].expressionSyntax, equals('@p_Dept'));
    expect(task.directSql!.outputArguments.single.varName, equals('v_OutCount'));
    expect(task.directSql!.outputArguments.single.sqlType, equals('INT'));

    final params = program.extractedParameters
        .map((p) => p.name == 'p_Dept' ? p.copyWith(currentValue: 'Sales') : p)
        .toList();
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: params,
      injectValues: true,
    );
    expect(sql, contains("WHERE Dept = 'Sales' AND Active = 1;"));
    expect(sql, isNot(contains("''Sales''")));
  });

  test('Link Write generates Upsert, Init-only Link Write, alias isolation, SET dedup, Incremental, and conditional Update', () {
    const upsertXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="WriteUpsert" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="p_Cond"><PropertyList model="FIELD"><Model attr_obj="FIELD_LOGICAL"/></PropertyList></Column>
    </Columns></Resource>
    <Information><DB comp="-1"/></Information>
    <TaskLogic>
      <LogicUnit><Level val="R"/><Type val="M"/><LogicLines>
        <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
        <LogicLine><Select FieldID="1"><Column val="1"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
        <LogicLine><LNK Mode="W" Key="1"><DB comp="-1" obj="7"/></LNK></LogicLine>
        <LogicLine><Select FieldID="2"><Column val="1"/><Type val="R"/><Locate MAX="1" MIN="1"/></Select></LogicLine>
        <LogicLine><Select FieldID="3"><Column val="4"/><Type val="R"/><ASS val="2"/></Select></LogicLine>
        <LogicLine><Select FieldID="4"><Column val="9"/><Type val="R"/></Select></LogicLine>
        <LogicLine><END_LINK/></LogicLine>
      </LogicLines></LogicUnit>
      <LogicUnit><Level val="R"/><Type val="S"/><LogicLines>
        <LogicLine><Update><FieldID val="3"/><WithValue val="3"/><Incremental val="Y"/></Update></LogicLine>
        <LogicLine><Update><FieldID val="4"/><WithValue val="4"/></Update></LogicLine>
        <LogicLine><Update><Condition Exp="5"/><FieldID val="4"/><WithValue val="6"/></Update></LogicLine>
      </LogicLines></LogicUnit>
    </TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="100"/><ExpAttribute val="N"/></Expression>
      <Expression id="2"><ExpSyntax val="10"/><ExpAttribute val="N"/></Expression>
      <Expression id="3"><ExpSyntax val="5"/><ExpAttribute val="N"/></Expression>
      <Expression id="4"><ExpSyntax val="'OPEN'"/><ExpAttribute val="A"/></Expression>
      <Expression id="5"><ExpSyntax val="{0,1} = 'TRUE'LOG"/><ExpAttribute val="B"/></Expression>
      <Expression id="6"><ExpSyntax val="'CLOSED'"/><ExpAttribute val="A"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(upsertXml, 'Prg_1.xml')!;
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('DECLARE @p_Cond BIT = NULL;'));
    expect(sql, contains('IF EXISTS ('));
    expect(sql, contains('UPDATE [dJobs]'));
    expect(sql, contains('[jobCompany] = [dJobs].[jobCompany] + 5'));
    expect(sql, contains("CASE WHEN @p_Cond = 1 THEN 'CLOSED' ELSE 'OPEN' END"));
    expect(sql, contains('ELSE\nBEGIN\n    INSERT INTO [dJobs]'));
    expect(RegExp(r'\[jobStatus\] =').allMatches(sql).length, equals(1));

    // Init-only Link Write (no Update operations)
    const initOnlyXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="InitOnly" id="2" ISN_2="1"/>
    <Information><DB comp="-1"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><LNK Mode="W" Key="1"><DB comp="-1" obj="7"/></LNK></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="R"/><Locate MAX="1" MIN="1"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="9"/><Type val="R"/><ASS val="2"/></Select></LogicLine>
      <LogicLine><END_LINK/></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="55"/><ExpAttribute val="N"/></Expression>
      <Expression id="2"><ExpSyntax val="'NEW'"/><ExpAttribute val="A"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final initProg = XmlParserService(_schema()).parseProgramString(initOnlyXml, 'Prg_2.xml')!;
    final initSql = SqlGeneratorService().generateSql(
      program: initProg,
      parameters: initProg.extractedParameters,
    );
    expect(initSql, contains('IF NOT EXISTS ('));
    expect(initSql, contains('INSERT INTO [dJobs]'));
  });

  test('DECLARE uses identifier boundaries (@id vs @id_2) and deduplicates shared params across tasks', () {
    final program = ParsedProgram(
      id: '9',
      filename: 'Prg_9.xml',
      name: 'WordBoundary',
      tasks: [
        ParsedTask(
          taskId: '9',
          taskIsn: '1',
          description: 'Root',
          mainTableObj: '7',
          mainTableName: 'dJobs',
          columns: [],
          joins: [],
          whereConditions: [
            WhereCondition(tableName: 'dJobs', colName: 'jobID', operator: '=', valueExpression: '@id_2'),
          ],
          parameters: [
            ProgramParameter(fieldId: '1', colId: '1', name: 'p_Shared', type: 'INT', isParameter: true),
          ],
          subTasks: [
            ParsedTask(
              taskId: '9',
              taskIsn: '2',
              parentTaskId: '9',
              level: 1,
              hierarchyPath: '1',
              description: 'Child',
              mainTableObj: '9',
              mainTableName: 'dCustomers',
              columns: [],
              joins: [],
              whereConditions: [
                WhereCondition(tableName: 'dCustomers', colName: 'custID', operator: '=', valueExpression: '@p_Shared'),
              ],
              parameters: [
                ProgramParameter(fieldId: '1', colId: '1', name: 'p_Shared', type: 'INT', isParameter: true),
              ],
            ),
          ],
        ),
      ],
      extractedParameters: [
        ProgramParameter(fieldId: '2', colId: '2', name: 'id', type: 'INT', isParameter: true),
        ProgramParameter(fieldId: '3', colId: '3', name: 'id_2', type: 'INT', isParameter: true),
      ],
    );

    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('DECLARE @id_2 INT = NULL;'));
    expect(sql, isNot(contains('DECLARE @id INT')));
    expect(RegExp(r'DECLARE @p_Shared\b').allMatches(sql).length, equals(1));
  });

  test('Models.xml transitive field model inheritance resolves column and variable SQL types', () {
    const modelsXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ModelsRepository><Models>
  <Object id="1" name="BaseAmount">
    <PropertyList model="FIELD">
      <Model attr_obj="FIELD_NUMERIC" id="1"/>
      <_Dec id="183" val="2"/>
    </PropertyList>
  </Object>
  <Object id="2" name="InvoiceAmount">
    <PropertyList model="FIELD">
      <Model comp="-1" id="1" obj="1"/>
      <_Whole id="182" val="10"/>
    </PropertyList>
  </Object>
</Models></ModelsRepository></Application>''';

    const dsXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><DataObjects>
  <DataObject PhysicalName="dInvoices" data_source="MyFlo" id="50" name="dInvoices">
    <Columns>
      <Column id="1" name="invTotal">
        <PropertyList model="FIELD">
          <Model comp="-1" id="1" obj="2"/>
          <DbColumnName id="178" val="invTotal"/>
        </PropertyList>
      </Column>
    </Columns>
  </DataObject>
</DataObjects></Application>''';

    final schema = SchemaService()
      ..parseModelsString(modelsXml)
      ..parseDataSourcesString(dsXml);

    expect(schema.getColumnSqlType('50', '1'), equals('DECIMAL(12, 2)'));
  });

  test('Multipart table dbo.dAudit quotes schema/table and Memory Tables data source is treated as non-SQL', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="Multipart" id="1" ISN_2="1"/>
    <Information><DB comp="-1" obj="15"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="R"/></Select></LogicLine>
      <LogicLine><LNK Mode="O"><DB comp="-1" obj="20"/></LNK></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="1"/><Type val="R"/><Range MAX="1" MIN="1"/></Select></LogicLine>
      <LogicLine><END_LINK/></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="5"/><ExpAttribute val="N"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('SELECT\n    [dAudit].[auditID] AS [auditID]'));
    expect(sql, contains('FROM [dbo].[dAudit] AS [dAudit] WITH (NOLOCK)'));
    expect(sql, contains('-- Link to [memTemp] omitted: it lives on a non-SQL connection.'));
    expect(sql, contains('-- Filter on [memTemp] omitted (non-SQL or out-of-scope source): [memTemp].[tmpKey] = 5'));
    expect(sql, isNot(contains('WHERE [memTemp]')));
  });

  test('Main Program globals ignore Event Handler (Level=H) selects', () {
    const mainProgXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task MainProgram="Y">
    <Header Description="Main Program" id="1"/>
    <Resource><Columns>
      <Column id="1" name="g_RealGlobal"><PropertyList model="FIELD"><Model attr_obj="FIELD_NUMERIC"/><_Whole val="6"/></PropertyList></Column>
      <Column id="2" name="h_HandlerLocal"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="10"/></PropertyList></Column>
    </Columns></Resource>
    <TaskLogic>
      <LogicUnit><Level val="R"/><Type val="M"/><LogicLines>
        <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
        <LogicLine><Select FieldID="1"><Column val="1"/><Type val="V"/></Select></LogicLine>
      </LogicLines></LogicUnit>
      <LogicUnit><Level val="H"/><Type val="U"/><LogicLines>
        <LogicLine><Select FieldID="1"><Column val="2"/><Type val="V"/></Select></LogicLine>
      </LogicLines></LogicUnit>
    </TaskLogic>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final parser = XmlParserService(_schema())..parseMainProgramGlobals(mainProgXml);
    expect(parser.mainProgramGlobals['1']?.name, equals('g_RealGlobal'));
  });

  // Gene - Dec 4, 2026: Round 2 regression tests derived from full-corpus audit.
  test('SchemaService handles multi-segment Alpha/Unicode sizes, nested GuiDisplay PropertyList, and allowsNull', () {
    const modelsXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><Models>
  <Object id="1" name="GUID 32 Chars">
    <PropertyList model="FIELD">
      <Model attr_obj="FIELD_UNICODE"/>
      <Picture valUnicode="U8-U4-U4-U4-U12"/>
      <_FieldPhysical allowed_null="N" size="64"/>
    </PropertyList>
  </Object>
  <Object id="2" name="Rate Type">
    <PropertyList model="FIELD">
      <Model attr_obj="FIELD_ALPHA"/>
      <Picture valUnicode="UX14"/>
      <_FieldPhysical allowed_null="Y" size="15"/>
    </PropertyList>
  </Object>
</Models></Application>''';

    const dsXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><DataObjects>
  <DataObject PhysicalName="dMixed" data_source="MyFlo" id="50" name="dMixed">
    <Columns>
      <Column id="1" name="guidCol">
        <PropertyList model="FIELD">
          <Model comp="-1" id="1" obj="1"/>
          <NullAllowed val="Y"/>
          <DbColumnName id="178" val="guidCol"/>
          <GuiDisplay>
            <PropertyList model="CTRL_GUI0_EDIT">
              <Picture valUnicode="2"/>
            </PropertyList>
          </GuiDisplay>
        </PropertyList>
      </Column>
      <Column id="2" name="rateCol">
        <PropertyList model="FIELD">
          <Model comp="-1" id="1" obj="2"/>
          <_FieldPhysical allowed_null="N"/>
          <DbColumnName id="178" val="rateCol"/>
        </PropertyList>
      </Column>
    </Columns>
  </DataObject>
</DataObjects></Application>''';

    final schema = SchemaService()
      ..parseModelsString(modelsXml)
      ..parseDataSourcesString(dsXml);

    final table = schema.getTable('50')!;
    expect(table.columnsByIsn['1']?.sqlType, equals('NVARCHAR(32)'));
    expect(table.columnsByIsn['1']?.allowsNull, isTrue);
    expect(table.columnsByIsn['2']?.sqlType, equals('NVARCHAR(15)'));
    expect(table.columnsByIsn['2']?.allowsNull, isFalse);
    expect(
      UnipaasTypeMapper.sqlType(attrObj: 'FIELD_UNICODE', picture: 'U8-U4-U4-U4-U12'),
      equals('NVARCHAR(32)'),
    );
    expect(
      UnipaasTypeMapper.sqlType(attrObj: 'FIELD_ALPHA', picture: 'UX14'),
      equals('NVARCHAR(15)'),
    );
  });

  test('Magic sentinel dates 01/01/1901 and 00/00/0000 translate to CONVERT(DATETIME, 1901-01-01, 120) while empty date translates to NULL', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="DateSentinels" id="1" ISN_2="1"/>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="12"/><Type val="R"/><Range MAX="2" MIN="1"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="1"/><Type val="R"/><ASS val="3"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="'01/01/1901'DATE"/><ExpAttribute val="D"/></Expression>
      <Expression id="2"><ExpSyntax val="'00/00/0000'DATE"/><ExpAttribute val="D"/></Expression>
      <Expression id="3"><ExpSyntax val="IF({0,1} = ''DATE, 0, 1)"/><ExpAttribute val="N"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains("CONVERT(DATETIME, '1901-01-01', 120)"));
    expect(
      program.allTasksFlattened.first.columns.firstWhere((c) => c.fieldId == '2').initExpression,
      equals('CASE WHEN [dJobs].[jobDate] IS NULL THEN 0 ELSE 1 END'),
    );
  });

  test('Direct SQL INARG Parent/Variable and positional OUTARG Variable bindings resolve accurately', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="ParentTask" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="v_ParentFilter"><PropertyList model="FIELD"><Model attr_obj="FIELD_NUMERIC"/><_Whole val="6"/></PropertyList></Column>
    </Columns></Resource>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="176"><Column val="1"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Task>
      <Header Description="ChildDirectSql" id="2" ISN_2="2">
        <SQL val="Y"/>
      </Header>
      <Resource><Columns>
        <Column id="1" name="v_Unused"><PropertyList model="FIELD"><Model attr_obj="FIELD_NUMERIC"/><_Whole val="4"/></PropertyList></Column>
        <Column id="2" name="v_Second"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="10"/></PropertyList></Column>
        <Column id="3" name="o_OutResult"><PropertyList model="FIELD"><Model attr_obj="FIELD_NUMERIC"/><_Whole val="10"/></PropertyList></Column>
      </Columns></Resource>
      <SQL_FORM DB="MyFlo" RESTAB="Memory">
        <SQL_STMT_U val="SELECT jobID FROM dJobs WHERE jobCompany = :1 AND jobStatus = :2"/>
        <INARG><Arguments>
          <Argument Parent="1" Variable="176"/>
          <Argument Variable="2"/>
        </Arguments></INARG>
        <OUTARG><Arguments>
          <Argument Variable="3"/>
        </Arguments></OUTARG>
      </SQL_FORM>
      <TaskLogic><LogicUnit><LogicLines>
        <LogicLine><DATAVIEW_SRC Type="D"/></LogicLine>
        <LogicLine><Select FieldID="10"><Column val="1"/><Type val="V"/></Select></LogicLine>
        <LogicLine><Select FieldID="25"><Column val="2"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
        <LogicLine><Select FieldID="30"><Column val="3"/><Type val="V"/></Select></LogicLine>
      </LogicLines></LogicUnit></TaskLogic>
    </Task>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final child = program.allTasksFlattened.last;
    expect(child.directSql?.inputArguments.map((a) => a.expressionSyntax).toList(),
        equals(['@v_ParentFilter', '@v_Second']));
    expect(child.directSql?.outputArguments.first.varName, equals('o_OutResult'));
  });

  test('Main Program globals ignore Level=F user function selects and unresolved ancestor refs use @Caller_gen_field', () {
    const mainProgXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task MainProgram="Y">
    <Header Description="Main Program" id="1"/>
    <Resource><Columns>
      <Column id="1" name="g_RealGlobal"><PropertyList model="FIELD"><Model attr_obj="FIELD_NUMERIC"/><_Whole val="6"/></PropertyList></Column>
      <Column id="30" name="f_UserFuncParam"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="20"/></PropertyList></Column>
    </Columns></Resource>
    <TaskLogic>
      <LogicUnit><Level val="R"/><Type val="M"/><LogicLines>
        <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
        <LogicLine><Select FieldID="1"><Column val="1"/><Type val="V"/></Select></LogicLine>
      </LogicLines></LogicUnit>
      <LogicUnit><Level val="F"/><Type val="U"/><LogicLines>
        <LogicLine><Select FieldID="2"><Column val="30"/><Type val="V"/></Select></LogicLine>
      </LogicLines></LogicUnit>
    </TaskLogic>
  </Task>
</Programs></ProgramsRepository></Application>''';

    const rootTaskXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="RootTask" id="1" ISN_2="1"/>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="R"/><Range MAX="1" MIN="1"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="4"/><Type val="R"/><Range MAX="2" MIN="2"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="{1,1}"/><ExpAttribute val="N"/></Expression>
      <Expression id="2"><ExpSyntax val="{32768,1}"/><ExpAttribute val="N"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final parser = XmlParserService(_schema())..parseMainProgramGlobals(mainProgXml);
    expect(parser.mainProgramGlobals.keys, equals(['1']));

    final program = parser.parseProgramString(rootTaskXml, 'Prg_99.xml')!;
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('[dJobs].[jobID] = @Caller_1_1'));
    expect(sql, contains('[dJobs].[jobCompany] = @g_RealGlobal'));
  });

  test('Virtual Range simplifies Link Return Code negation and LNK Parent attribute guards FieldID binding', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="LinkRetRange" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="v_HasCustomer"><PropertyList model="FIELD"><Model attr_obj="FIELD_LOGICAL"/></PropertyList></Column>
      <Column id="2" name="v_ParentFlag"><PropertyList model="FIELD"><Model attr_obj="FIELD_LOGICAL"/></PropertyList></Column>
    </Columns></Resource>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="4"/><Type val="R"/></Select></LogicLine>
      <LogicLine><Select FieldID="29"><Column val="2"/><Type val="V"/></Select></LogicLine>
      <LogicLine><LNK FieldID="51" Mode="O"><DB comp="-1" obj="9"/></LNK></LogicLine>
      <LogicLine><Select FieldID="52"><Column val="1"/><Type val="R"/><Locate MAX="1" MIN="1"/></Select></LogicLine>
      <LogicLine><END_LINK/></LogicLine>
      <LogicLine><LNK FieldID="29" Mode="O" Parent="32768"><DB comp="-1" obj="15"/></LNK></LogicLine>
      <LogicLine><Select FieldID="53"><Column val="1"/><Type val="R"/></Select></LogicLine>
      <LogicLine><END_LINK/></LogicLine>
      <LogicLine><Select FieldID="60"><Column val="1"/><Type val="V"/><ASS val="2"/><Range MAX="3" MIN="3"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="{0,1}"/><ExpAttribute val="N"/></Expression>
      <Expression id="2"><ExpSyntax val="NOT({0,51}) AND {0,29}"/><ExpAttribute val="B"/></Expression>
      <Expression id="3"><ExpSyntax val="'TRUE'LOG"/><ExpAttribute val="B"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('([dCustomers].[custID] IS NULL) AND @v_ParentFlag'));
  });

  test('Task-level MAGIC_SQL expression appends to WHERE and triggers parameter declaration', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="MagicSqlFilter" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="p_StatusFilter"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="20"/></PropertyList></Column>
    </Columns></Resource>
    <Information>
      <DB comp="-1" obj="7"/>
      <MAGIC_SQL val="1"/>
    </Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="V"/><IsParameter val="Y"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="9"/><Type val="R"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="{0,2} = {0,1}"/><ExpAttribute val="B"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final task = program.allTasksFlattened.first;
    expect(task.magicSqlWhere, contains('[dJobs].[jobStatus] = @p_StatusFilter'));
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('DECLARE @p_StatusFilter'));
    expect(sql, contains('WHERE ([dJobs].[jobStatus] = @p_StatusFilter)'));
  });

  test('ExpCalc resolves by Expression id attribute with non-contiguous IDs and cycle protection', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="ExpCalcTest" id="1" ISN_2="1"/>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="R"/><Range MAX="1" MIN="1"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="4"/><Type val="R"/><Range MAX="3" MIN="3"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="10"><ExpSyntax val="ExpCalc('25'EXP)"/><ExpAttribute val="N"/></Expression>
      <Expression id="25"><ExpSyntax val="42 + 8"/><ExpAttribute val="N"/></Expression>
      <Expression id="99"><ExpSyntax val="ExpCalc('99'EXP)"/><ExpAttribute val="N"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('[dJobs].[jobID] = (42 + 8)'));
  });

  test('SQL_WHERE_U tokens with missing VAR_ISN emit diagnostic comments instead of crashing or misbinding', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="SqlWhereMissingVar" id="1" ISN_2="1"/>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="R"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <SQL_WHERE_U>
      <TOKEN><CODE val="1"/><Parent val="0"/></TOKEN>
      <TOKEN><CODE val="3"/><STR_U val=" = 1"/></TOKEN>
    </SQL_WHERE_U>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    expect(program.allTasksFlattened.first.sqlWhereClause, contains('/* missing variable */ = 1'));
  });

  test('LNK DBNAME overrides table alias for self-joins', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="DbNameAlias" id="1" ISN_2="1"/>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="4"/><Type val="R"/></Select></LogicLine>
      <LogicLine><LNK Mode="O"><DB comp="-1" obj="7"/><DBNAME val="dJobs Parent"/></LNK></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="1"/><Type val="R"/><Locate MAX="1" MIN="1"/></Select></LogicLine>
      <LogicLine><END_LINK/></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="{0,1}"/><ExpAttribute val="N"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final sql = SqlGeneratorService().generateSql(
      program: program,
      parameters: program.extractedParameters,
    );
    expect(sql, contains('LEFT OUTER JOIN [dJobs] AS [dJobs_Parent] WITH (NOLOCK)'));
    expect(sql, contains('ON [dJobs_Parent].[jobID] = [dJobs].[jobCompany]'));
  });

  test('UniPaaS DStr, GetParam, DOW, ASCIIChr, ASCIIVal, AddTime, and TStr translate cleanly', () {
    const xml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="ExtraFunctions" id="1" ISN_2="1"/>
    <Resource><Columns>
      <Column id="1" name="v_Time"><PropertyList model="FIELD"><Model attr_obj="FIELD_TIME"/></PropertyList></Column>
      <Column id="2" name="v_OutA"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="20"/></PropertyList></Column>
      <Column id="3" name="v_OutB"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="20"/></PropertyList></Column>
      <Column id="4" name="v_OutN"><PropertyList model="FIELD"><Model attr_obj="FIELD_NUMERIC"/><_Whole val="6"/></PropertyList></Column>
      <Column id="5" name="v_OutC"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="20"/></PropertyList></Column>
      <Column id="6" name="v_OutD"><PropertyList model="FIELD"><Model attr_obj="FIELD_NUMERIC"/><_Whole val="6"/></PropertyList></Column>
      <Column id="7" name="v_OutT"><PropertyList model="FIELD"><Model attr_obj="FIELD_TIME"/></PropertyList></Column>
      <Column id="8" name="v_OutTs"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="20"/></PropertyList></Column>
    </Columns></Resource>
    <Information><DB comp="-1" obj="7"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="12"/><Type val="R"/></Select></LogicLine>
      <LogicLine><Select FieldID="2"><Column val="1"/><Type val="V"/></Select></LogicLine>
      <LogicLine><Select FieldID="3"><Column val="9"/><Type val="R"/><ASS val="1"/></Select></LogicLine>
      <LogicLine><Select FieldID="4"><Column val="9"/><Type val="R"/><ASS val="2"/></Select></LogicLine>
      <LogicLine><Select FieldID="5"><Column val="1"/><Type val="R"/><ASS val="3"/></Select></LogicLine>
      <LogicLine><Select FieldID="6"><Column val="9"/><Type val="R"/><ASS val="4"/></Select></LogicLine>
      <LogicLine><Select FieldID="7"><Column val="1"/><Type val="R"/><ASS val="5"/></Select></LogicLine>
      <LogicLine><Select FieldID="8"><Column val="1"/><Type val="R"/><ASS val="6"/></Select></LogicLine>
      <LogicLine><Select FieldID="9"><Column val="9"/><Type val="R"/><ASS val="7"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
    <Expressions>
      <Expression id="1"><ExpSyntax val="DStr({0,1}, 'YYYY-MM-DD')"/><ExpAttribute val="A"/></Expression>
      <Expression id="2"><ExpSyntax val="GetParam('USER_ID')"/><ExpAttribute val="A"/></Expression>
      <Expression id="3"><ExpSyntax val="DOW({0,1})"/><ExpAttribute val="N"/></Expression>
      <Expression id="4"><ExpSyntax val="ASCIIChr(65)"/><ExpAttribute val="A"/></Expression>
      <Expression id="5"><ExpSyntax val="ASCIIVal('A')"/><ExpAttribute val="N"/></Expression>
      <Expression id="6"><ExpSyntax val="AddTime({0,2}, 1, 30, 0)"/><ExpAttribute val="T"/></Expression>
      <Expression id="7"><ExpSyntax val="TStr({0,2}, 'HH:MM:SS')"/><ExpAttribute val="A"/></Expression>
    </Expressions>
  </Task>
</Programs></ProgramsRepository></Application>''';

    final program = XmlParserService(_schema()).parseProgramString(xml, 'Prg_1.xml')!;
    final cols = program.allTasksFlattened.first.columns;
    expect(cols.firstWhere((c) => c.fieldId == '3').initExpression,
        contains('CONVERT(VARCHAR(10), [dJobs].[jobDate], 23)'));
    expect(cols.firstWhere((c) => c.fieldId == '4').initExpression,
        equals('@gp_USER_ID'));
    expect(cols.firstWhere((c) => c.fieldId == '5').initExpression,
        equals('DATEPART(WEEKDAY, [dJobs].[jobDate])'));
    expect(cols.firstWhere((c) => c.fieldId == '6').initExpression,
        equals('CHAR(65)'));
    expect(cols.firstWhere((c) => c.fieldId == '7').initExpression,
        equals("ASCII('A')"));
    expect(cols.firstWhere((c) => c.fieldId == '8').initExpression,
        contains('DATEADD('));
    expect(cols.firstWhere((c) => c.fieldId == '9').initExpression,
        contains('CONVERT(NVARCHAR(50), @v_Time, 108)'));
  });

  test('loadComponentsXmlFile resolves external component schemas via MciFile sibling source/DataSources.xml', () async {
    final tmpDir = Directory.systemTemp.createTempSync('unipaas_comps_test_');
    try {
      final mainSrc = Directory('${tmpDir.path}/MyFlo/source')..createSync(recursive: true);
      final compSrc = Directory('${tmpDir.path}/Google/source')..createSync(recursive: true);

      File('${mainSrc.path}/DataSources.xml').writeAsStringSync(_baseDataSources);
      File('${compSrc.path}/DataSources.xml').writeAsStringSync('''<?xml version="1.0" encoding="UTF-8"?>
<Application><DataObjects>
  <DataObject PhysicalName="dGoogleAPIKeys" data_source="Google" id="1" name="dGoogleAPIKeys">
    <ObjectType val="T"/>
    <Columns>
      <Column id="1" name="apiKey">
        <PropertyList model="FIELD">
          <Model attr_obj="FIELD_ALPHA"/>
          <Picture valUnicode="50"/>
          <DbColumnName val="apiKey"/>
        </PropertyList>
      </Column>
    </Columns>
  </DataObject>
</DataObjects></Application>''');

      final mciPath = '${tmpDir.path}/Google/Google.eci';
      final compsFile = File('${mainSrc.path}/Comps.xml')..writeAsStringSync('''<?xml version="1.0" encoding="UTF-8"?>
<Application><ComponentsRepository><Components>
  <Component id="1" name="Google">
    <MciFile val="$mciPath"/>
    <ComponentDataObjects>
      <Object>
        <id val="1"/>
        <ItemIsn val="12"/>
        <PublicName val="dGoogleAPIKeys"/>
      </Object>
    </ComponentDataObjects>
  </Component>
</Components></ComponentsRepository></Application>''');

      final schema = SchemaService();
      await schema.loadDataSourcesXml('${mainSrc.path}/DataSources.xml');
      await schema.loadComponentsXmlFile(compsFile.path);

      expect(schema.hasTableSchema('1:12'), isTrue);
      expect(schema.getColumnName('1:12', '1'), equals('apiKey'));

      const taskXml = '''<?xml version="1.0" encoding="UTF-8"?>
<Application><ProgramsRepository><Programs>
  <Task>
    <Header Description="UseGoogleComp" id="1" ISN_2="1"/>
    <Information><DB comp="1" obj="12"/></Information>
    <TaskLogic><LogicUnit><LogicLines>
      <LogicLine><DATAVIEW_SRC Type="M"/></LogicLine>
      <LogicLine><Select FieldID="1"><Column val="1"/><Type val="R"/></Select></LogicLine>
    </LogicLines></LogicUnit></TaskLogic>
  </Task>
</Programs></ProgramsRepository></Application>''';

      final program = XmlParserService(schema).parseProgramString(taskXml, 'Prg_1.xml')!;
      final task = program.allTasksFlattened.first;
      expect(task.externalTables, isEmpty);
      expect(task.columns.single.colName, equals('apiKey'));
    } finally {
      tmpDir.deleteSync(recursive: true);
    }
  });
}
