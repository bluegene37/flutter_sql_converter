import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:flutter_sql_converter/main.dart';
import 'package:flutter_sql_converter/models/schema_relationship.dart';
import 'package:flutter_sql_converter/services/schema_service.dart';
import 'package:flutter_sql_converter/theme/app_theme.dart';
import 'package:flutter_sql_converter/views/schema_view.dart';
import 'package:flutter_sql_converter/widgets/neumorphic.dart';

void main() {
  setUpAll(() {
    GoogleFonts.config.allowRuntimeFetching = false;
  });

  group('NeuBox primitives', () {
    testWidgets('renders all kinds and depths in dark and light themes',
        (tester) async {
      for (final brightness in [Brightness.dark, Brightness.light]) {
        await tester.pumpWidget(
          MaterialApp(
            theme: ThemeData(brightness: brightness),
            home: Scaffold(
              body: Column(
                children: [
                  for (final kind in NeuSurfaceKind.values)
                    for (final depth in NeuDepth.values)
                      NeuBox(
                        kind: kind,
                        depth: depth,
                        padding: const EdgeInsets.all(6),
                        child: Text('${kind.name}-${depth.name}'),
                      ),
                  const NeuBox(
                    kind: NeuSurfaceKind.recessed,
                    isCircle: true,
                    overlayInsetShadow: true,
                    width: 40,
                    height: 40,
                    child: Icon(Icons.circle),
                  ),
                ],
              ),
            ),
          ),
        );
        await tester.pump();
        expect(tester.takeException(), isNull);
        expect(find.text('raised-medium'), findsOneWidget);
      }
    });

    testWidgets('NeuInteractive handles tap, active, and disabled states',
        (tester) async {
      var tapped = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: Scaffold(
            body: Row(
              children: [
                NeuInteractive(
                  onTap: () => tapped++,
                  child: const Text('Tap me'),
                ),
                const NeuInteractive(
                  isActive: true,
                  onTap: null,
                  child: Text('Disabled'),
                ),
              ],
            ),
          ),
        ),
      );

      await tester.tap(find.text('Tap me'));
      await tester.pumpAndSettle();
      expect(tapped, 1);

      await tester.tap(find.text('Disabled'));
      await tester.pumpAndSettle();
      expect(tapped, 1);
    });

    testWidgets('NeuWell highlights rim on focus without stealing FocusNode',
        (tester) async {
      final node = FocusNode();
      addTearDown(node.dispose);

      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.light),
          home: Scaffold(
            body: NeuWell(
              child: TextField(focusNode: node),
            ),
          ),
        ),
      );

      node.requestFocus();
      await tester.pumpAndSettle();
      expect(node.hasFocus, isTrue);

      final box = tester.widget<NeuBox>(find.byType(NeuBox));
      expect(box.borderColor, AppColors.light.inputFocusBorder);
    });

    testWidgets('NeuSegmentedTrack switches active segment on tap',
        (tester) async {
      var selected = 0;
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(brightness: Brightness.dark),
          home: Scaffold(
            body: StatefulBuilder(
              builder: (context, setState) {
                return NeuSegmentedTrack(
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      NeuSegment(
                        selected: selected == 0,
                        onTap: () => setState(() => selected = 0),
                        child: const Text('First'),
                      ),
                      NeuSegment(
                        selected: selected == 1,
                        useAccentFill: true,
                        onTap: () => setState(() => selected = 1),
                        child: const Text('Second'),
                      ),
                    ],
                  ),
                );
              },
            ),
          ),
        ),
      );

      await tester.tap(find.text('Second'));
      await tester.pumpAndSettle();
      expect(selected, 1);
    });
  });

  group('Neumorphic workbench smoke tests', () {
    for (final size in [const Size(800, 600), const Size(1400, 900)]) {
      testWidgets(
          'MainView renders in dark and light mode at ${size.width.toInt()}x${size.height.toInt()} without overflow',
          (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        await tester.pumpWidget(const UniPaasConverterApp());
        await tester.pump(const Duration(milliseconds: 300));
        expect(tester.takeException(), isNull);

        // Toggle from dark mode to light mode and let AnimatedTheme settle.
        await tester.tap(find.byTooltip('Switch to Light Mode'));
        await tester.pump();
        await tester.pump(const Duration(milliseconds: 250));
        expect(tester.takeException(), isNull);
        expect(find.byTooltip('Switch to Dark Mode'), findsOneWidget);

        await tester.pumpWidget(const SizedBox());
      });

      testWidgets(
          'SchemaView renders in dark and light mode at ${size.width.toInt()}x${size.height.toInt()} without overflow',
          (tester) async {
        tester.view.physicalSize = size;
        tester.view.devicePixelRatio = 1.0;
        addTearDown(tester.view.reset);

        final schema = SchemaService()
          ..parseDataSourcesString('''
<Application><DataSourceRepository><DataObjects>
  <DataObject id="1" name="dJobs" PhysicalName="dJobs" data_source="MyFlo">
    <Columns>
      <Column id="1" name="jobID"><PropertyList model="FIELD"><Model attr_obj="FIELD_NUMERIC"/><Picture valUnicode="9"/></PropertyList></Column>
      <Column id="2" name="jobCustomer"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="10"/></PropertyList></Column>
    </Columns>
  </DataObject>
  <DataObject id="2" name="mCustomers" PhysicalName="mCustomers" data_source="MyFlo">
    <Columns>
      <Column id="1" name="cusCode"><PropertyList model="FIELD"><Model attr_obj="FIELD_ALPHA"/><Picture valUnicode="10"/></PropertyList></Column>
    </Columns>
  </DataObject>
</DataObjects></DataSourceRepository></Application>
''');
        final graph = SchemaGraph.from(const [
          SchemaRelationship(
            fromTable: 'dJobs',
            fromColumn: 'jobCustomer',
            toTable: 'mCustomers',
            toColumn: 'cusCode',
            programs: ['Job Entry'],
          ),
        ]);

        for (final brightness in [Brightness.dark, Brightness.light]) {
          await tester.pumpWidget(
            MaterialApp(
              theme: ThemeData(brightness: brightness),
              home: Scaffold(
                body: SchemaView(
                  schemaService: schema,
                  graph: graph,
                  isScanning: false,
                  needsScan: false,
                  scanDone: 0,
                  scanTotal: 0,
                  onRescan: () {},
                  onOpenProgram: (_) {},
                ),
              ),
            ),
          );
          await tester.pumpAndSettle();
          expect(tester.takeException(), isNull);
          expect(find.text('dJobs'), findsOneWidget);
        }
      });
    }
  });
}
