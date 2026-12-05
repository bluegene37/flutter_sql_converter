import 'dart:convert';
import 'dart:io';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:file_picker/file_picker.dart';
import 'package:google_fonts/google_fonts.dart';
import 'package:shared_preferences/shared_preferences.dart';
import '../app_info.dart';
import '../models/schema_relationship.dart';
import '../models/unipaas_models.dart';
import '../services/program_cache_service.dart';
// Gene - Dec, 4, 2026: Use Rust directory scanner for initial folder scans
import '../services/native_xml_scanner.dart';
import '../services/relationship_scanner_service.dart';
import '../services/schema_service.dart';
import '../services/xml_parser_service.dart';
import '../services/sql_generator_service.dart';
import '../services/settings_service.dart';
import '../services/update/update_controller.dart';
import '../theme/app_theme.dart';
import '../utils/format.dart';
import '../widgets/drag_handle.dart';
// Gene - Dec, 4, 2026: Import reusable neumorphic primitives for the workbench shell
import '../widgets/neumorphic.dart';
import '../widgets/sql_view.dart';
import '../widgets/update_check_button.dart';
import 'dialogs/user_manual_dialog.dart';
import 'schema_view.dart';
import '../widgets/direct_sql_dialog.dart';

/// The two things the app does: turn a program into SQL, and show how the
/// programs wire the database together.
enum AppMode { generator, schema }

class MainView extends StatefulWidget {
  final VoidCallback onToggleTheme;
  final UpdateController? updateController;

  const MainView({super.key, required this.onToggleTheme, this.updateController});

  @override
  State<MainView> createState() => _MainViewState();
}

class _MainViewState extends State<MainView> {
  final SchemaService _schemaService = SchemaService();
  late final XmlParserService _xmlParserService;
  final SqlGeneratorService _sqlGeneratorService = SqlGeneratorService();
  final RelationshipScannerService _relationshipScanner =
      RelationshipScannerService();
  final ProgramCacheService _programCacheService = ProgramCacheService();

  AppMode _mode = AppMode.generator;

  /// Relationship scan state. The sweep is deferred until the schema browser is
  /// opened, because it reads every program in the folder.
  SchemaGraph _schemaGraph = SchemaGraph.empty;
  bool _isScanningRelationships = false;
  bool _hasScannedRelationships = false;

  /// True once the schema browser has been opened and found no usable cached
  /// graph for this folder. Nothing is scanned on the strength of it: it only
  /// puts the offer of a scan in front of the user.
  bool _relationshipScanPending = false;
  int _relationshipScanDone = 0;
  int _relationshipScanTotal = 0;

  /// Bumped whenever a scan is started or abandoned. A sweep that finishes
  /// after its generation has passed belongs to a folder the user has already
  /// navigated away from, so its results are dropped.
  int _relationshipScanGeneration = 0;

  /// Completes once DataSources.xml and Comps.xml have been read; the
  /// relationship scan needs them to turn object ids into names.
  Future<void>? _schemaMetadataReady;

  // Resolved in _initApp from the saved setting, then a `source` folder next
  // to the app. Never seed this with a machine-specific absolute path.
  String _sourceDirectory = '';
  List<ProgramMetadata> _filteredPrograms = [];
  ProgramMetadata? _selectedProgramMeta;
  ParsedProgram? _parsedProgram;
  ParsedTask? _selectedTask;
  List<ProgramParameter> _activeParameters = [];
  String _generatedSql =
      '-- Select a program from the left panel and click Generate SQL';
  bool _isLoading = true;
  bool _isGenerating = false;
  bool _injectValues = false;
  bool _hasSourceChanges = false;

  // Panel geometry. Both side panels are draggable because a fixed width is
  // wrong for a window that gets resized all day.
  double _leftWidth = 300;
  double _rightWidth = 320;
  bool _paramsOpen = true;
  bool _hideEmptyPrograms = false;

  /// Task tree under the selected program: whether it is showing, and which
  /// parents are collapsed (keyed by hierarchy path, e.g. "1.2").
  bool _treeOpen = true;
  final Set<String> _collapsedTasks = {};
  final TextEditingController _searchController = TextEditingController();
  final FocusNode _searchFocusNode = FocusNode();

  /// Owned here rather than by SchemaView so Cmd+F can reach the schema
  /// browser's search box while that tab is showing.
  final FocusNode _schemaSearchFocusNode = FocusNode();
  final Map<String, TextEditingController> _paramControllers = {};

  bool get _canGenerate {
    if (_selectedProgramMeta == null) return false;
    if (!_selectedProgramMeta!.hasTables) return false;
    if (_parsedProgram != null && !_parsedProgram!.hasTables) return false;
    return true;
  }

  @override
  void initState() {
    super.initState();
    _xmlParserService = XmlParserService(_schemaService);
    _initApp();
  }

  @override
  void dispose() {
    _searchController.dispose();
    _searchFocusNode.dispose();
    _schemaSearchFocusNode.dispose();
    for (final ctrl in _paramControllers.values) {
      ctrl.dispose();
    }
    _paramControllers.clear();
    super.dispose();
  }

  Future<void> _initApp() async {
    setState(() => _isLoading = true);
    await _schemaService.loadSchema();

    String? savedDir;
    try {
      savedDir = await SettingsService.loadSourceDirectory();
    } catch (_) {}

    try {
      if (savedDir == null || savedDir.isEmpty) {
        final prefs = await SharedPreferences.getInstance();
        savedDir = prefs.getString('saved_source_directory');
      }
    } catch (_) {}

    if (savedDir != null && savedDir.isNotEmpty && Directory(savedDir).existsSync()) {
      _sourceDirectory = savedDir;
    } else {
      // Only fall back to a folder next to the running app. Absolute
      // developer-machine paths must not ship: on someone else's disk they
      // silently point the app at whatever happens to sit at that path.
      final workspaceSource = '${Directory.current.path}/source';
      if (Directory(workspaceSource).existsSync()) {
        _sourceDirectory = workspaceSource;
      }
    }

    await SettingsService.saveSourceDirectory(_sourceDirectory);
    _filteredPrograms = _schemaService.programs.toList();
    if (Platform.environment.containsKey('FLUTTER_TEST')) {
      setState(() => _isLoading = false);
      return;
    }

    final cached = await _programCacheService.readCache(_sourceDirectory);
    if (cached != null && cached.programs.isNotEmpty) {
      _schemaService.programs.clear();
      _schemaService.programs.addAll(cached.programs);
      _filterPrograms(_searchController.text);

      // Load DataSources.xml in background so relationships and tables remain ready
      _schemaMetadataReady =
          _schemaService.loadDataSourcesXmlFromDir(_sourceDirectory).then((_) {
        return _schemaService.loadComponentsXmlFromDir(_sourceDirectory);
      }).then((_) {
        if (mounted) setState(() {});
      });

      setState(() => _isLoading = false);

      // Check for changes in background (non-blocking)
      _checkSourceDirectoryChanges(cached.fingerprint);
    } else {
      await _scanSourceDirectory();
    }
  }

  Future<void> _checkSourceDirectoryChanges(String cachedFingerprint) async {
    if (_sourceDirectory.isEmpty) return;
    try {
      final hasChanges = await _programCacheService.hasChanges(
        _sourceDirectory,
        cachedFingerprint,
      );
      if (hasChanges && mounted) {
        setState(() {
          _hasSourceChanges = true;
        });
      }
    } catch (_) {}
  }

  Future<void> _changeSourceDirectory() async {
    final colors = AppColors.of(context);
    final controller = TextEditingController(text: _sourceDirectory);
    await showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: colors.cardBg,
        title: Row(
          children: [
            Icon(Icons.folder, color: colors.accentIcon),
            const SizedBox(width: 8),
            Text(
              'Select XML Source Folder',
              style: GoogleFonts.outfit(
                color: colors.textPrimary,
                fontSize: 18,
              ),
            ),
          ],
        ),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(
              'Enter or pick the folder containing UniPaas XML programs:',
              style: GoogleFonts.inter(
                color: colors.textSecondary,
                fontSize: 13,
              ),
            ),
            const SizedBox(height: 12),
            TextField(
              controller: controller,
              style: GoogleFonts.inter(color: colors.textPrimary),
              decoration: InputDecoration(
                labelText: 'Folder Path',
                labelStyle: GoogleFonts.inter(color: colors.textMuted),
                filled: true,
                fillColor: colors.panelBg,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                ),
              ),
            ),
            const SizedBox(height: 12),
            ElevatedButton.icon(
              onPressed: () async {
                try {
                  final dir = await FilePicker.getDirectoryPath(
                    dialogTitle: 'Select UniPaas XML Source Folder',
                    initialDirectory: controller.text.isNotEmpty
                        ? controller.text
                        : null,
                  );
                  if (dir != null) {
                    controller.text = dir;
                  }
                } catch (e) {
                  if (mounted) {
                    ScaffoldMessenger.of(this.context).showSnackBar(
                      SnackBar(content: Text('Browse folder error: $e')),
                    );
                  }
                }
              },
              icon: const Icon(Icons.folder_open, size: 16),
              label: Text('Browse Folder...', style: GoogleFonts.inter()),
              style: ElevatedButton.styleFrom(
                backgroundColor: colors.accentSecondary,
                foregroundColor: colors.textOnAccent,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: Text(
              'Cancel',
              style: GoogleFonts.inter(color: colors.textSecondary),
            ),
          ),
          ElevatedButton(
            onPressed: () {
              final newPath = controller.text.trim();
              Navigator.pop(context);
              if (newPath.isNotEmpty) {
                setState(() {
                  _sourceDirectory = newPath;
                });
                _scanSourceDirectory(showSuccessMessage: true);
              }
            },
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.accent,
              foregroundColor: colors.textOnAccent,
            ),
            child: Text(
              'Apply & Analyze',
              style: GoogleFonts.inter(fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
  }

  Future<void> _scanSourceDirectory({bool showSuccessMessage = false}) async {
    setState(() => _isLoading = true);
    final targetDir = _sourceDirectory;

    try {
      await SettingsService.saveSourceDirectory(targetDir);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('saved_source_directory', targetDir);
    } catch (_) {}

    // Load DataSources.xml in background so scanning remains instant (skip in widget test environment)
    if (!Platform.environment.containsKey('FLUTTER_TEST')) {
      _schemaMetadataReady =
          _schemaService.loadDataSourcesXmlFromDir(targetDir).then((_) {
        // Comps.xml names the data objects owned by other components, whose
        // ids do not exist in DataSources.xml.
        return _schemaService.loadComponentsXmlFromDir(targetDir);
      }).then((_) {
        if (mounted) setState(() {});
      });
    }

    // A different folder describes a different database, so anything the last
    // sweep found no longer applies. Bumping the generation abandons a sweep
    // that is still running over the previous folder, and clearing the flag
    // lets the next one start rather than waiting on it.
    _schemaGraph = SchemaGraph.empty;
    _hasScannedRelationships = false;
    _relationshipScanPending = false;
    _relationshipScanGeneration++;
    _isScanningRelationships = false;

    final dir = Directory(targetDir);
    if (!await dir.exists()) {
      setState(() => _isLoading = false);
      if (mounted) {
        final colors = AppColors.of(context);
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.error_outline, color: Colors.amberAccent, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Folder path does not exist: $targetDir',
                    style: GoogleFonts.inter(
                      color: colors.snackbarText,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            backgroundColor: colors.snackbarBg,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 4),
          ),
        );
      }
      return;
    }

    final existingByFilename = <String, ProgramMetadata>{};
    for (final p in _schemaService.programs) {
      existingByFilename[p.filename.toLowerCase()] = p;
    }

    // Previous implementation:
    // final files = await dir
    //     .list()
    //     .where((e) => e is File && e.path.toLowerCase().endsWith('.xml'))
    //     .cast<File>()
    //     .toList();
    //
    // if (files.isEmpty) {
    //   setState(() => _isLoading = false);
    //   if (mounted) {
    //     final colors = AppColors.of(context);
    //     ScaffoldMessenger.of(context).showSnackBar(
    //       SnackBar(
    //         content: Row(
    //           children: [
    //             const Icon(Icons.warning_amber_outlined, color: Colors.amberAccent, size: 18),
    //             const SizedBox(width: 8),
    //             Expanded(
    //               child: Text(
    //                 'No .xml files found in $targetDir',
    //                 style: GoogleFonts.inter(
    //                   color: colors.snackbarText,
    //                   fontSize: 13,
    //                   fontWeight: FontWeight.w500,
    //                 ),
    //               ),
    //             ),
    //           ],
    //         ),
    //         backgroundColor: colors.snackbarBg,
    //         behavior: SnackBarBehavior.floating,
    //         duration: const Duration(seconds: 4),
    //       ),
    //     );
    //   }
    //   return;
    // }
    //
    // final scannedPrograms = await Future.wait(
    //   files.map((file) async {
    //     final filename = file.uri.pathSegments.last;
    //     bool hasTables = false;
    //     try {
    //       final content = await file.readAsString();
    //       final dbMatches = RegExp(
    //         r'<(?:DB|DataObject)\s+[^>]*?obj="([^"]+)"',
    //       ).allMatches(content);
    //       final hasValidDb = dbMatches.any(
    //         (m) => m.group(1) != '0' && m.group(1)!.isNotEmpty,
    //       );
    //       final hasLnk = content.contains('<LNK ');
    //       final hasDirectSql = content.contains('<SQL_FORM') ||
    //           content.contains('<SQL val="Y"') ||
    //           content.contains("<SQL val='Y'");
    //       hasTables = hasValidDb || hasLnk || hasDirectSql;
    //     } catch (_) {
    //       hasTables = true;
    //     }
    //
    //     if (existingByFilename.containsKey(filename.toLowerCase())) {
    //       return existingByFilename[filename.toLowerCase()]!.copyWith(
    //         hasTables: hasTables,
    //       );
    //     } else {
    //       final idMatch = RegExp(
    //         r'Prg_(\d+)\.xml',
    //         caseSensitive: false,
    //       ).firstMatch(filename);
    //       final progId = idMatch?.group(1) ?? filename.replaceAll('.xml', '');
    //       return ProgramMetadata(
    //         id: progId,
    //         filename: filename,
    //         name: 'Program $progId',
    //         parameters: [],
    //         hasTables: hasTables,
    //       );
    //     }
    //   }),
    // );
    //
    // final orderMap = <String, int>{};
    // for (final candidate in [
    //   '$targetDir/ProgramHeaders.xml',
    //   '$targetDir/source/ProgramHeaders.xml',
    //   '${dir.parent.path}/ProgramHeaders.xml',
    // ]) {
    //   final f = File(candidate);
    //   if (await f.exists()) {
    //     try {
    //       final content = await f.readAsString();
    //       final matches = RegExp(
    //         r'<Program>\s*<Header\s+[^>]*?id="([^"]+)"',
    //       ).allMatches(content);
    //       int idx = 0;
    //       for (final m in matches) {
    //         final id = m.group(1)!;
    //         if (!orderMap.containsKey(id)) {
    //           orderMap[id] = idx++;
    //         }
    //       }
    //       if (orderMap.isNotEmpty) break;
    //     } catch (_) {}
    //   }
    // }

    // Gene - Dec, 4, 2026: Scan XML files in parallel Rust when available, keeping Dart as fallback
    final prgIdRegex = RegExp(r'Prg_(\d+)\.xml', caseSensitive: false);
    final List<ProgramMetadata> scannedPrograms;
    final orderMap = <String, int>{};
    String? precomputedFingerprint;

    final nativeScan = await NativeXmlScanner.scanSourceDirectory(targetDir);
    if (nativeScan != null) {
      if (nativeScan.files.isEmpty) {
        setState(() => _isLoading = false);
        if (mounted) {
          final colors = AppColors.of(context);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Row(
                children: [
                  const Icon(Icons.warning_amber_outlined, color: Colors.amberAccent, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'No .xml files found in $targetDir',
                      style: GoogleFonts.inter(
                        color: colors.snackbarText,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              backgroundColor: colors.snackbarBg,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
            ),
          );
        }
        return;
      }

      precomputedFingerprint = nativeScan.fingerprint;
      scannedPrograms = nativeScan.files.map((entry) {
        final existing = existingByFilename[entry.filename.toLowerCase()];
        if (existing != null) {
          return existing.copyWith(
            hasTables: entry.cloudEvicted ? existing.hasTables : entry.hasTables,
          );
        }
        final idMatch = prgIdRegex.firstMatch(entry.filename);
        final progId =
            idMatch?.group(1) ?? entry.filename.replaceAll('.xml', '');
        return ProgramMetadata(
          id: progId,
          filename: entry.filename,
          name: 'Program $progId',
          parameters: [],
          hasTables: entry.hasTables,
        );
      }).toList();

      for (var i = 0; i < nativeScan.programOrder.length; i++) {
        orderMap[nativeScan.programOrder[i]] = i;
      }
    } else {
      final files = await dir
          .list()
          .where((e) => e is File && e.path.toLowerCase().endsWith('.xml'))
          .cast<File>()
          .toList();

      if (files.isEmpty) {
        setState(() => _isLoading = false);
        if (mounted) {
          final colors = AppColors.of(context);
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Row(
                children: [
                  const Icon(Icons.warning_amber_outlined, color: Colors.amberAccent, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'No .xml files found in $targetDir',
                      style: GoogleFonts.inter(
                        color: colors.snackbarText,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ),
                ],
              ),
              backgroundColor: colors.snackbarBg,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 4),
            ),
          );
        }
        return;
      }

      final dbAttrRegex = RegExp(r'<(?:DB|DataObject)\s+[^>]*?obj="([^"]+)"');
      scannedPrograms = await Future.wait(
        files.map((file) async {
          final filename = file.uri.pathSegments.last;
          bool hasTables = false;
          try {
            final content = await file.readAsString();
            final dbMatches = dbAttrRegex.allMatches(content);
            final hasValidDb = dbMatches.any(
              (m) => m.group(1) != '0' && m.group(1)!.isNotEmpty,
            );
            final hasLnk = content.contains('<LNK ');
            final hasDirectSql = content.contains('<SQL_FORM') ||
                content.contains('<SQL val="Y"') ||
                content.contains("<SQL val='Y'");
            hasTables = hasValidDb || hasLnk || hasDirectSql;
          } catch (_) {
            hasTables = true;
          }

          if (existingByFilename.containsKey(filename.toLowerCase())) {
            return existingByFilename[filename.toLowerCase()]!.copyWith(
              hasTables: hasTables,
            );
          } else {
            final idMatch = prgIdRegex.firstMatch(filename);
            final progId = idMatch?.group(1) ?? filename.replaceAll('.xml', '');
            return ProgramMetadata(
              id: progId,
              filename: filename,
              name: 'Program $progId',
              parameters: [],
              hasTables: hasTables,
            );
          }
        }),
      );

      final headerIdRegex = RegExp(
        r'<Program>\s*<Header\s+[^>]*?id="([^"]+)"',
      );
      for (final candidate in [
        '$targetDir/ProgramHeaders.xml',
        '$targetDir/source/ProgramHeaders.xml',
        '${dir.parent.path}/ProgramHeaders.xml',
      ]) {
        final f = File(candidate);
        if (await f.exists()) {
          try {
            final content = await f.readAsString();
            final matches = headerIdRegex.allMatches(content);
            int idx = 0;
            for (final m in matches) {
              final id = m.group(1)!;
              if (!orderMap.containsKey(id)) {
                orderMap[id] = idx++;
              }
            }
            if (orderMap.isNotEmpty) break;
          } catch (_) {}
        }
      }
    }

    scannedPrograms.sort((a, b) {
      final idxA = orderMap[a.id];
      final idxB = orderMap[b.id];
      if (idxA != null && idxB != null) return idxA.compareTo(idxB);
      if (idxA != null) return -1;
      if (idxB != null) return 1;
      final numA = int.tryParse(a.id);
      final numB = int.tryParse(b.id);
      if (numA != null && numB != null) return numA.compareTo(numB);
      return a.filename.compareTo(b.filename);
    });

    if (scannedPrograms.isNotEmpty) {
      _schemaService.programs.clear();
      _schemaService.programs.addAll(scannedPrograms);
    }

    // Save to disk cache for instant startup on next launch
    // Previous implementation:
    // try {
    //   final fingerprint = await _programCacheService.computeFingerprint(targetDir);
    //   await _programCacheService.writeCache(
    //     targetDir,
    //     fingerprint,
    //     scannedPrograms,
    //   );
    // } catch (_) {}

    // Gene - Dec, 4, 2026: Reuse fingerprint collected during the Rust directory scan
    try {
      final fingerprint = precomputedFingerprint ??
          await _programCacheService.computeFingerprint(targetDir);
      await _programCacheService.writeCache(
        targetDir,
        fingerprint,
        scannedPrograms,
      );
    } catch (_) {}

    _hasSourceChanges = false;

    _filterPrograms(_searchController.text);
    if (_selectedProgramMeta != null) {
      final newMatch = _schemaService.programs
          .where(
            (p) =>
                p.filename.toLowerCase() ==
                _selectedProgramMeta!.filename.toLowerCase(),
          )
          .firstOrNull;
      if (newMatch != null) {
        await _selectProgram(newMatch, targetTask: _selectedTask);
      }
    }
    setState(() => _isLoading = false);

    // The graph was cleared above. When the schema browser is already the
    // visible tab there is no tab switch coming to put the scan offer (or the
    // cached graph) back, so do it here rather than leave the tables linkless.
    if (_mode == AppMode.schema) _loadCachedRelationships();

    if (showSuccessMessage && mounted) {
      final colors = AppColors.of(context);
      final readyCount = scannedPrograms.where((p) => p.hasTables).length;
      ScaffoldMessenger.of(context).showSnackBar(
        SnackBar(
          content: Row(
            children: [
              const Icon(Icons.check_circle_outline, color: Colors.greenAccent, size: 18),
              const SizedBox(width: 8),
              Expanded(
                child: Text(
                  'Analyzed folder! Found ${scannedPrograms.length} XML programs ($readyCount ready with tables).',
                  style: GoogleFonts.inter(
                    color: colors.snackbarText,
                    fontSize: 13,
                    fontWeight: FontWeight.w500,
                  ),
                ),
              ),
            ],
          ),
          backgroundColor: colors.snackbarBg,
          behavior: SnackBarBehavior.floating,
          duration: const Duration(seconds: 3),
        ),
      );
    }
  }

  Future<void> _rescanAndRefresh() async {
    final currentTask = _selectedTask;
    final currentMeta = _selectedProgramMeta;
    setState(() => _hasSourceChanges = false);
    await _scanSourceDirectory(showSuccessMessage: true);
    if (currentMeta != null) {
      await _selectProgram(currentMeta, targetTask: currentTask);
    }
    // The folder sweep cleared the relationship graph. Rebuilding it in the
    // same pass — whichever tab is showing — means one rescan brings both tabs
    // up to date, instead of the schema browser sweeping again on its own the
    // next time it is opened.
    await _ensureRelationshipScan();
  }

  // ---------------------------------------------------------------------------
  // Schema browser
  // ---------------------------------------------------------------------------

  void _switchMode(AppMode mode) {
    if (_mode == mode) return;
    setState(() => _mode = mode);
    if (mode == AppMode.schema) _loadCachedRelationships();
  }

  /// Opening the schema browser never starts the folder sweep. It takes the
  /// cached graph when the folder still matches it — a fingerprint check, not a
  /// scan — and otherwise raises the offer of one, the same way the generator
  /// offers a rescan when the source folder has moved on.
  Future<void> _loadCachedRelationships() async {
    if (_hasScannedRelationships || _isScanningRelationships) return;
    if (_sourceDirectory.isEmpty) return;
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;

    final generation = _relationshipScanGeneration;
    final graph = await _relationshipScanner.loadCachedGraph(_sourceDirectory);
    if (!mounted || generation != _relationshipScanGeneration) return;

    setState(() {
      if (graph == null) {
        _relationshipScanPending = true;
      } else {
        _schemaGraph = graph;
        _hasScannedRelationships = true;
        _relationshipScanPending = false;
      }
    });
  }

  /// Sweeps every program for table relationships. Cheap after the first run:
  /// the scanner caches its result against a fingerprint of the folder.
  Future<void> _ensureRelationshipScan({bool force = false}) async {
    if (_isScanningRelationships) return;
    if (_hasScannedRelationships && !force) return;
    if (Platform.environment.containsKey('FLUTTER_TEST')) return;

    final generation = ++_relationshipScanGeneration;
    // Pin the folder for this run: awaiting below gives the user time to point
    // the app somewhere else, and the results must be attributed to the folder
    // they were actually read from.
    final directory = _sourceDirectory;
    bool isCurrent() => mounted && generation == _relationshipScanGeneration;

    setState(() {
      _isScanningRelationships = true;
      _relationshipScanPending = false;
      _relationshipScanDone = 0;
      _relationshipScanTotal = 0;
    });

    try {
      // Object ids mean nothing until the data-source repository is loaded.
      await _schemaMetadataReady;

      final result = await _relationshipScanner.scanDirectory(
        directory,
        _schemaService,
        useCache: !force,
        onProgress: (done, total) {
          if (!isCurrent()) return;
          setState(() {
            _relationshipScanDone = done;
            _relationshipScanTotal = total;
          });
        },
      );

      if (!isCurrent()) return;
      setState(() {
        _schemaGraph = result.graph;
        _hasScannedRelationships = true;
        _isScanningRelationships = false;
      });

      if (!result.fromCache) _showRelationshipScanSummary(result);
    } catch (e) {
      if (!isCurrent()) return;
      setState(() {
        _isScanningRelationships = false;
        _relationshipScanPending = true;
      });
      _showSnack(
        'Relationship scan failed: $e',
        icon: Icons.error_outline,
        iconColor: Colors.amberAccent,
      );
    }
  }

  void _showRelationshipScanSummary(RelationshipScanResult result) {
    final seconds = result.duration.inMilliseconds / 1000;
    _showSnack(
      'Scanned ${formatCount(result.filesScanned)} programs in '
      '${seconds.toStringAsFixed(1)}s — '
      '${formatCount(result.graph.relationships.length)} table relationships '
      'across ${formatCount(result.graph.programs.length)} programs.',
      icon: Icons.hub_outlined,
      iconColor: Colors.greenAccent,
    );
  }

  /// Opens a program the schema browser named in the SQL generator.
  Future<void> _openProgramFromSchema(String programName) async {
    final filename = _schemaGraph.fileForProgram(programName);

    ProgramMetadata? match;
    for (final program in _schemaService.programs) {
      if (filename != null &&
          program.filename.toLowerCase() == filename.toLowerCase()) {
        match = program;
        break;
      }
      if (program.name == programName) match ??= program;
    }

    if (match == null) {
      _showSnack(
        'No XML file in this folder matches "$programName".',
        icon: Icons.help_outline,
        iconColor: Colors.amberAccent,
      );
      return;
    }

    if (mounted) Navigator.of(context).popUntil((route) => route.isFirst);
    setState(() => _mode = AppMode.generator);
    _searchController.clear();
    _filterPrograms('');
    await _selectProgram(match);
  }

  void _showSnack(String message, {required IconData icon, Color? iconColor}) {
    if (!mounted) return;
    final colors = AppColors.of(context);
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            Icon(icon, color: iconColor ?? colors.accent, size: 18),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                message,
                style: GoogleFonts.inter(
                  color: colors.snackbarText,
                  fontSize: 13,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ),
          ],
        ),
        backgroundColor: colors.snackbarBg,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 4),
      ),
    );
  }

  void _filterPrograms(String query) {
    if (query.isEmpty) {
      setState(() => _filteredPrograms = _schemaService.programs.toList());
    } else {
      final q = query.toLowerCase();
      final results = _schemaService.programs
          .where(
            (p) =>
                p.id.toLowerCase().contains(q) ||
                p.name.toLowerCase().contains(q) ||
                p.filename.toLowerCase().contains(q),
          )
          .toList();
      setState(() => _filteredPrograms = results);
    }
  }

  /// Replaces the editable parameter list, keeping one entry and one text
  /// controller per name.
  void _setActiveParameters(List<ProgramParameter> params) {
    final byName = <String, ProgramParameter>{};
    for (final p in params) {
      byName.putIfAbsent(p.name, () => p);
    }
    _activeParameters = byName.values.toList()
      ..sort((a, b) => a.name.toLowerCase().compareTo(b.name.toLowerCase()));

    for (final ctrl in _paramControllers.values) {
      ctrl.dispose();
    }
    _paramControllers.clear();
    for (final p in _activeParameters) {
      _paramControllers[p.name] = TextEditingController(text: p.currentValue);
    }
  }

  Future<void> _selectProgram(ProgramMetadata meta, {ParsedTask? targetTask}) async {
    setState(() {
      _selectedProgramMeta = meta;
      _selectedTask = targetTask;
      _treeOpen = true;
      _collapsedTasks.clear();
      _setActiveParameters(meta.parameters.map((p) => p.copyWith()).toList());
      _generatedSql =
          '-- Parsing ${meta.filename}...\n-- Click Generate SQL to build the MSSQL query.';
    });

    final filePath = '$_sourceDirectory/${meta.filename}';
    final parsed = await _xmlParserService.parseProgramFile(filePath);
    setState(() {
      _parsedProgram = parsed;
      if (parsed != null) {
        final usedExpressions = <String>[];
        for (final task in parsed.allTasksFlattened) {
          for (final join in task.joins) {
            // Gene - Dec 4, 2026: Collect link condition expressions and upper BETWEEN bounds for parameter usage checks.
            if (join.conditionExpression.isNotEmpty) {
              usedExpressions.add(join.conditionExpression.toLowerCase());
            }
            for (final cond in join.conditions) {
              usedExpressions.add(cond.sourceExpression.toLowerCase());
              if (cond.upperExpression.isNotEmpty) {
                usedExpressions.add(cond.upperExpression.toLowerCase());
              }
            }
          }
          for (final cond in task.whereConditions) {
            if (cond.lhsExpression.isNotEmpty) {
              usedExpressions.add(cond.lhsExpression.toLowerCase());
            }
            usedExpressions.add(cond.valueExpression.toLowerCase());
            if (cond.upperExpression.isNotEmpty) {
              usedExpressions.add(cond.upperExpression.toLowerCase());
            }
          }
          // Gene - Dec 4, 2026: Include SQL_WHERE_U, task Range Exp, Updates, Link/column init expressions, and Direct SQL args.
          if (task.sqlWhereClause.isNotEmpty) {
            usedExpressions.add(task.sqlWhereClause.toLowerCase());
          }
          if (task.taskRangeExpression.isNotEmpty) {
            usedExpressions.add(task.taskRangeExpression.toLowerCase());
          }
          if (task.magicSqlWhere.isNotEmpty) {
            usedExpressions.add(task.magicSqlWhere.toLowerCase());
          }
          for (final a in task.assignments) {
            usedExpressions.add(a.expression.toLowerCase());
            if (a.conditionExpression.isNotEmpty) {
              usedExpressions.add(a.conditionExpression.toLowerCase());
            }
          }
          for (final col in task.columns) {
            if (col.initExpression.isNotEmpty) {
              usedExpressions.add(col.initExpression.toLowerCase());
            }
          }
          if (task.directSql != null) {
            for (final arg in task.directSql!.inputArguments) {
              usedExpressions.add(arg.expressionSyntax.toLowerCase());
            }
          }
        }

        // Keyed by name, because that is what a DECLARE is keyed by: the same
        // name reached from two different tasks is still one value to fill in.
        // The parser's version wins since it carries the real SQL type.
        final combinedParams = <String, ProgramParameter>{};
        for (final p in parsed.extractedParameters) {
          combinedParams.putIfAbsent(p.name, () => p.copyWith());
        }
        for (final p in meta.parameters) {
          combinedParams.putIfAbsent(p.name, () => p.copyWith());
        }

        final relevantParams = <ProgramParameter>[];
        for (final p in combinedParams.values) {
          final nameLower = p.name.toLowerCase();
          final fieldLower = 'param_${p.fieldId}'.toLowerCase();
          final varLower = 'var_${p.colId}'.toLowerCase();

          bool isUsed = false;
          for (final expr in usedExpressions) {
            if (expr.contains('@$nameLower') ||
                expr.contains('@$fieldLower') ||
                expr.contains('@$varLower') ||
                RegExp(
                  r'\b' + RegExp.escape(nameLower) + r'\b',
                ).hasMatch(expr)) {
              isUsed = true;
              break;
            }
          }
          if (isUsed) {
            relevantParams.add(p);
          }
        }

        _setActiveParameters(relevantParams);
        _generateSql();
      } else {
        _generatedSql = '-- Error: Could not parse XML file at $filePath';
      }
    });
  }

  void _generateSql() {
    if (_parsedProgram == null) return;
    if (!_canGenerate) {
      setState(() {
        _generatedSql =
            '-- No database tables present in this program.\n-- Nothing to generate.';
      });
      return;
    }
    setState(() => _isGenerating = true);

    for (final p in _activeParameters) {
      final ctrl = _paramControllers[p.name];
      if (ctrl != null) {
        p.currentValue = ctrl.text.trim();
      }
    }

    final sql = _sqlGeneratorService.generateSql(
      program: _parsedProgram!,
      parameters: _activeParameters,
      selectedTask: _selectedTask,
      injectValues: _injectValues,
      programNumber: _selectedProgramMeta == null
          ? ''
          : _programNumber(_selectedProgramMeta!, 0),
    );

    setState(() {
      _generatedSql = sql;
      _isGenerating = false;
    });
  }

  void _copyToClipboard() {
    final colors = AppColors.of(context);
    Clipboard.setData(ClipboardData(text: _generatedSql));
    ScaffoldMessenger.of(context).showSnackBar(
      SnackBar(
        content: Row(
          children: [
            const Icon(Icons.check_circle_outline, color: Colors.greenAccent, size: 18),
            const SizedBox(width: 8),
            Text(
              'MSSQL Query copied to clipboard!',
              style: GoogleFonts.inter(
                color: colors.snackbarText,
                fontSize: 13,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ),
        backgroundColor: colors.snackbarBg,
        behavior: SnackBarBehavior.floating,
        duration: const Duration(seconds: 2),
      ),
    );
  }

  Future<void> _exportSqlToFile() async {
    if (_generatedSql.isEmpty || !_canGenerate) return;
    final colors = AppColors.of(context);
    try {
      final defaultName = _selectedProgramMeta != null
          ? '${_selectedProgramMeta!.name.replaceAll(RegExp(r'[^\w\s-]'), '_')}.sql'
          : 'query.sql';
      // file_picker >= 12 writes the bytes itself and returns the saved
      // location as a Uri (a content:// Uri on Android, file:// elsewhere).
      final savedUri = await FilePicker.saveFile(
        dialogTitle: 'Export SQL Query',
        fileName: defaultName,
        bytes: Uint8List.fromList(utf8.encode(_generatedSql)),
        mimeType: 'application/sql',
        type: FileType.custom,
        allowedExtensions: ['sql'],
      );
      if (savedUri != null) {
        final savePath =
            savedUri.scheme == 'file' ? savedUri.toFilePath() : defaultName;
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Row(
                children: [
                  const Icon(Icons.check_circle_outline, color: Colors.greenAccent, size: 18),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      'SQL query exported to: $savePath',
                      style: GoogleFonts.inter(
                        color: colors.snackbarText,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                      maxLines: 2,
                      overflow: TextOverflow.ellipsis,
                    ),
                  ),
                ],
              ),
              backgroundColor: colors.snackbarBg,
              behavior: SnackBarBehavior.floating,
              duration: const Duration(seconds: 3),
            ),
          );
        }
      }
    } catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(
            content: Row(
              children: [
                const Icon(Icons.error_outline, color: Colors.amberAccent, size: 18),
                const SizedBox(width: 8),
                Expanded(
                  child: Text(
                    'Export failed: $e',
                    style: GoogleFonts.inter(
                      color: colors.snackbarText,
                      fontSize: 13,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ),
              ],
            ),
            backgroundColor: colors.snackbarBg,
            behavior: SnackBarBehavior.floating,
            duration: const Duration(seconds: 4),
          ),
        );
      }
    }
  }

  // ---------------------------------------------------------------------------
  // Layout
  // ---------------------------------------------------------------------------

  /// Programs the list is currently showing, after the search box and the
  /// "only programs with tables" filter.
  List<ProgramMetadata> get _visiblePrograms => _hideEmptyPrograms
      ? _filteredPrograms.where((p) => p.hasTables).toList()
      : _filteredPrograms;

  /// The parameters inspector earns its space only when there is something to
  /// fill in, so an empty column never sits between the list and the query.
  bool get _showParameters =>
      _paramsOpen && _canGenerate && _activeParameters.isNotEmpty;

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return CallbackShortcuts(
      bindings: <ShortcutActivator, VoidCallback>{
        const SingleActivator(LogicalKeyboardKey.f1): _openUserManual,
        const SingleActivator(LogicalKeyboardKey.slash, meta: true, shift: true):
            _openUserManual,
        const SingleActivator(LogicalKeyboardKey.slash, control: true, shift: true):
            _openUserManual,
        const SingleActivator(LogicalKeyboardKey.slash, meta: true):
            _openUserManual,
        const SingleActivator(LogicalKeyboardKey.slash, control: true):
            _openUserManual,
        const SingleActivator(LogicalKeyboardKey.question, meta: true):
            _openUserManual,
        const SingleActivator(LogicalKeyboardKey.question, control: true):
            _openUserManual,
        const SingleActivator(LogicalKeyboardKey.keyF, meta: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.keyF, control: true):
            _focusSearch,
        const SingleActivator(LogicalKeyboardKey.keyG, meta: true):
            _generateSqlShortcut,
        const SingleActivator(LogicalKeyboardKey.keyG, control: true):
            _generateSqlShortcut,
        const SingleActivator(LogicalKeyboardKey.enter, meta: true):
            _generateSqlShortcut,
        const SingleActivator(LogicalKeyboardKey.enter, control: true):
            _generateSqlShortcut,
        const SingleActivator(LogicalKeyboardKey.keyS, meta: true):
            _exportSqlShortcut,
        const SingleActivator(LogicalKeyboardKey.keyS, control: true):
            _exportSqlShortcut,
        const SingleActivator(LogicalKeyboardKey.keyR, meta: true): () {
          if (!_isLoading) _rescanAndRefresh();
        },
        const SingleActivator(LogicalKeyboardKey.keyR, control: true): () {
          if (!_isLoading) _rescanAndRefresh();
        },
      },
      child: Focus(
        autofocus: true,
        child: Scaffold(
          backgroundColor: colors.scaffoldBg,
          body: Column(
            children: [
              _buildHeader(),
              if (_hasSourceChanges) _buildSourceChangesBanner(),
              if (_isLoading)
                LinearProgressIndicator(
                  color: colors.accent,
                  backgroundColor: colors.panelBg,
                  minHeight: 2,
                ),
              // IndexedStack rather than a swap, so panel widths, the selected
              // program and the schema filters all survive tab switching.
              Expanded(
                child: IndexedStack(
                  index: _mode.index,
                  children: [
                    _buildGeneratorBody(),
                    SchemaView(
                      schemaService: _schemaService,
                      graph: _schemaGraph,
                      isScanning: _isScanningRelationships,
                      needsScan: _relationshipScanPending,
                      scanDone: _relationshipScanDone,
                      scanTotal: _relationshipScanTotal,
                      onRescan: () => _ensureRelationshipScan(force: true),
                      onOpenProgram: _openProgramFromSchema,
                      searchFocusNode: _schemaSearchFocusNode,
                    ),
                  ],
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  /// Both tabs stay mounted in the IndexedStack, so a shortcut has to be aimed
  /// at the one the user can actually see.
  void _focusSearch() {
    if (_mode == AppMode.schema) {
      _schemaSearchFocusNode.requestFocus();
    } else {
      _searchFocusNode.requestFocus();
    }
  }

  void _generateSqlShortcut() {
    if (_mode == AppMode.generator && _canGenerate) _generateSql();
  }

  void _exportSqlShortcut() {
    if (_mode != AppMode.generator) return;
    if (_canGenerate && _generatedSql.isNotEmpty) _exportSqlToFile();
  }

  void _openUserManual({String? topicId}) {
    final effectiveTopicId = topicId ??
        (_mode == AppMode.schema ? 'schema_browser' : 'getting_started');
    UserManualDialog.show(context, initialTopicId: effectiveTopicId);
  }

  Widget _buildGeneratorBody() {
    // Gene - Dec, 4, 2026: Wrap generator panes in floating raised neumorphic cards
    return Padding(
      padding: const EdgeInsets.all(12),
      child: LayoutBuilder(
        builder: (context, constraints) {
          final half = constraints.maxWidth * 0.5;
          final leftMax = half < 220.0 ? 220.0 : half;
          final rightMax = half < 260.0 ? 260.0 : half;
          return Row(
            children: [
              SizedBox(
                width: _leftWidth.clamp(220.0, leftMax),
                child: _buildProgramsPanel(),
              ),
              DragHandle(
                onDrag: (dx) => setState(
                  () => _leftWidth = (_leftWidth + dx).clamp(220.0, leftMax),
                ),
              ),
              Expanded(child: _buildOutputPanel()),
              if (_showParameters) ...[
                DragHandle(
                  onDrag: (dx) => setState(
                    () => _rightWidth = (_rightWidth - dx).clamp(260.0, rightMax),
                  ),
                ),
                SizedBox(
                  width: _rightWidth.clamp(260.0, rightMax),
                  child: _buildParametersPanel(),
                ),
              ],
            ],
          );
        },
      ),
    );
    /*
    return LayoutBuilder(
      builder: (context, constraints) {
        // Leave the query at least half the window however the side panels are
        // dragged.
        final maxSide = constraints.maxWidth * 0.5;
        return Row(
          children: [
            SizedBox(
              width: _leftWidth.clamp(220.0, maxSide),
              child: _buildProgramsPanel(),
            ),
            DragHandle(
              onDrag: (dx) => setState(
                () => _leftWidth = (_leftWidth + dx).clamp(220.0, maxSide),
              ),
            ),
            Expanded(child: _buildOutputPanel()),
            if (_showParameters) ...[
              DragHandle(
                onDrag: (dx) => setState(
                  () => _rightWidth = (_rightWidth - dx).clamp(260.0, maxSide),
                ),
              ),
              SizedBox(
                width: _rightWidth.clamp(260.0, maxSide),
                child: _buildParametersPanel(),
              ),
            ],
          ],
        );
      },
    );
    */
  }

  Widget _buildSourceChangesBanner() {
    final colors = AppColors.of(context);
    // Gene - Dec, 4, 2026: Render source change banner as a soft floating card
    return Padding(
      padding: const EdgeInsets.fromLTRB(12, 10, 12, 0),
      child: NeuBox(
        kind: NeuSurfaceKind.raised,
        depth: NeuDepth.subtle,
        borderRadius: 12,
        color: colors.warningBg,
        borderColor: colors.warningBorder,
        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 8),
        child: Row(
          children: [
            Icon(
              Icons.sync_problem_outlined,
              size: 16,
              color: colors.warningAccent,
            ),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                'Changes detected in UniPaaS XML source folder since last scan.',
                style: GoogleFonts.inter(
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                  color: colors.warningText,
                ),
              ),
            ),
            const SizedBox(width: 12),
            NeuAccentButtonShell(
              enabled: !_isLoading,
              borderRadius: 8,
              startColor: colors.warningAccent,
              endColor: const Color(0xFFB45309),
              child: ElevatedButton.icon(
                onPressed: _isLoading ? null : _rescanAndRefresh,
                icon: const Icon(Icons.refresh, size: 14),
                label: Text(
                  'Rescan (⌘R)',
                  style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w600),
                ),
                style: ElevatedButton.styleFrom(
                  backgroundColor: Colors.transparent,
                  shadowColor: Colors.transparent,
                  disabledBackgroundColor: Colors.transparent,
                  foregroundColor: Colors.white,
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
                  visualDensity: VisualDensity.compact,
                  elevation: 0,
                  shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                ),
              ),
            ),
            const SizedBox(width: 8),
            NeuInteractive(
              tooltip: 'Dismiss',
              borderRadius: 8,
              depth: NeuDepth.subtle,
              padding: const EdgeInsets.all(5),
              onTap: () => setState(() => _hasSourceChanges = false),
              child: Icon(Icons.close, size: 15, color: colors.warningText),
            ),
          ],
        ),
      ),
    );
    /*
    return Container(
      width: double.infinity,
      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 7),
      decoration: BoxDecoration(
        color: colors.isDark
            ? const Color(0xFF2B210A)
            : const Color(0xFFFEF3C7),
        border: Border(
          bottom: BorderSide(
            color: colors.isDark
                ? const Color(0xFF785B12)
                : const Color(0xFFFDE68A),
          ),
        ),
      ),
      child: Row(
        children: [
          Icon(
            Icons.sync_problem_outlined,
            size: 16,
            color: colors.isDark
                ? const Color(0xFFFBBF24)
                : const Color(0xFFB45309),
          ),
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              'Changes detected in UniPaaS XML source folder since last scan.',
              style: GoogleFonts.inter(
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
                color: colors.isDark
                    ? const Color(0xFFFDE68A)
                    : const Color(0xFF92400E),
              ),
            ),
          ),
          const SizedBox(width: 12),
          ElevatedButton.icon(
            onPressed: _isLoading ? null : _rescanAndRefresh,
            icon: const Icon(Icons.refresh, size: 14),
            label: Text(
              'Rescan (⌘R)',
              style: GoogleFonts.inter(fontSize: 12, fontWeight: FontWeight.w600),
            ),
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.isDark
                  ? const Color(0xFFD97706)
                  : const Color(0xFFF59E0B),
              foregroundColor: Colors.white,
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 6),
              visualDensity: VisualDensity.compact,
              elevation: 0,
            ),
          ),
          const SizedBox(width: 8),
          IconButton(
            icon: const Icon(Icons.close, size: 16),
            tooltip: 'Dismiss',
            color: colors.isDark
                ? const Color(0xFFFDE68A)
                : const Color(0xFF92400E),
            onPressed: () {
              setState(() => _hasSourceChanges = false);
            },
            padding: EdgeInsets.zero,
            constraints: const BoxConstraints(minWidth: 28, minHeight: 28),
          ),
        ],
      ),
    );
    */
  }

  // ---------------------------------------------------------------------------
  // Header
  // ---------------------------------------------------------------------------

  Widget _buildHeader() {
    final colors = AppColors.of(context);

    return LayoutBuilder(
      builder: (context, constraints) {
        final isCompact = constraints.maxWidth < 860;
        final isVeryCompact = constraints.maxWidth < 680;

        // Gene - Dec, 4, 2026: Soft extruded top bar with recessed folder well and tactile pills
        return Container(
          height: 64,
          padding: const EdgeInsets.symmetric(horizontal: 14),
          decoration: BoxDecoration(
            gradient: LinearGradient(
              begin: Alignment.topCenter,
              end: Alignment.bottomCenter,
              colors: [colors.neuSurfaceLight, colors.headerBg],
            ),
            border: Border(bottom: BorderSide(color: colors.neuRim)),
            boxShadow: [
              BoxShadow(
                color: colors.neuShadowDark.withValues(alpha: colors.isDark ? 0.72 : 0.42),
                offset: const Offset(0, 4),
                blurRadius: 10,
              ),
            ],
          ),
          child: Row(
            children: [
              NeuBox(
                kind: NeuSurfaceKind.convex,
                depth: NeuDepth.subtle,
                borderRadius: 10,
                padding: const EdgeInsets.all(2),
                child: ClipRRect(
                  borderRadius: BorderRadius.circular(8),
                  child: Image.asset(
                    'assets/logo_icon.png',
                    width: 30,
                    height: 30,
                    fit: BoxFit.cover,
                    // Gene - Dec, 5, 2026: Match logo fallback to pure black and white icon
                    errorBuilder: (context, error, stackTrace) => Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        color: Colors.black,
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.data_object, color: Colors.white, size: 17),
                    ),
                    /*
                    errorBuilder: (context, error, stackTrace) => Container(
                      width: 30,
                      height: 30,
                      decoration: BoxDecoration(
                        gradient: const LinearGradient(
                          colors: [Color(0xFFF2EDE3), Color(0xFFE7E0D0)],
                        ),
                        borderRadius: BorderRadius.circular(8),
                      ),
                      child: const Icon(Icons.data_object, color: Color(0xFF16161A), size: 17),
                    ),
                    */
                  ),
                ),
              ),
              if (!isVeryCompact) ...[
                const SizedBox(width: 10),
                // Gene - Dec, 5, 2026: show QueryBridge brand in top header instead of UniPaaS
                // Text(
                //   'UniPaaS',
                //   style: GoogleFonts.outfit(
                //     color: colors.textPrimary,
                //     fontSize: 17,
                //     fontWeight: FontWeight.w600,
                //     letterSpacing: -0.2,
                //   ),
                // ),
                Text(
                  'QueryBridge',
                  style: GoogleFonts.outfit(
                    color: colors.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.2,
                  ),
                ),
              ],
              const SizedBox(width: 12),

              _buildAppModeToggle(showLabels: !isCompact),
              const SizedBox(width: 12),

              Expanded(
                child: NeuBox(
                  kind: NeuSurfaceKind.recessed,
                  depth: NeuDepth.subtle,
                  borderRadius: 10,
                  padding: const EdgeInsets.fromLTRB(10, 4, 5, 4),
                  child: Row(
                    children: [
                      Icon(Icons.folder_outlined, color: colors.accentIcon, size: 15),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Tooltip(
                          message: _sourceDirectory,
                          child: Text(
                            _sourceDirectory,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.firaCode(
                              color: colors.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      NeuInteractive(
                        tooltip: 'Change XML source folder',
                        borderRadius: 7,
                        depth: NeuDepth.subtle,
                        padding: const EdgeInsets.all(4),
                        onTap: _changeSourceDirectory,
                        child: Icon(Icons.folder_open, size: 14, color: colors.accent),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(width: 10),

              NeuBox(
                kind: NeuSurfaceKind.recessed,
                depth: NeuDepth.subtle,
                borderRadius: 10,
                padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                color: colors.successBg.withValues(
                  alpha: colors.isDark ? 0.55 : 0.9,
                ),
                borderColor: colors.successBorder.withValues(alpha: 0.45),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(Icons.check_circle_outline, size: 14, color: colors.successText),
                    const SizedBox(width: 6),
                    Text(
                      _isLoading
                          ? 'Scanning…'
                          : (isCompact
                              ? '${formatCount(_schemaService.programs.length)} ready'
                              : '${formatCount(_schemaService.programs.length)} programs ready'),
                      style: GoogleFonts.inter(
                        color: colors.successText,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),

              _HeaderButton(
                icon: Icons.refresh,
                iconColor: _hasSourceChanges
                    ? (colors.isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706))
                    : colors.textSecondary,
                label: isCompact ? null : 'Rescan',
                tooltip: _hasSourceChanges
                    ? 'Source files updated — click to rescan (⌘R)'
                    : 'Rescan XML folder for new or updated files (⌘R)',
                onTap: _isLoading ? null : _rescanAndRefresh,
              ),
              const SizedBox(width: 8),

              _HeaderButton(
                icon: Icons.menu_book_outlined,
                iconColor: colors.textSecondary,
                label: isCompact ? null : 'Manual',
                tooltip: 'User Guide & Manual (F1)',
                onTap: _openUserManual,
              ),
              const SizedBox(width: 8),

              _HeaderButton(
                icon: colors.isDark ? Icons.light_mode : Icons.dark_mode,
                iconColor: colors.isDark ? const Color(0xFFFBBF24) : colors.accent,
                tooltip: colors.isDark ? 'Switch to Light Mode' : 'Switch to Dark Mode',
                onTap: widget.onToggleTheme,
              ),
              const SizedBox(width: 8),

              // Gene - Dec, 5, 2026: hide header update check button and spacer in Store builds
              // if (widget.updateController != null) ...[
              //   UpdateCheckButton(controller: widget.updateController!),
              //   const SizedBox(width: 8),
              // ],
              if (widget.updateController != null &&
                  !widget.updateController!.updatesDisabled) ...[
                UpdateCheckButton(controller: widget.updateController!),
                const SizedBox(width: 8),
              ],

              _HeaderButton(
                icon: Icons.info_outline,
                iconColor: colors.textSecondary,
                // Gene - Dec, 5, 2026: rename header info tooltip to QueryBridge
                // tooltip: 'About MagicSoftSQL',
                tooltip: 'About QueryBridge',
                onTap: _showAboutAppDialog,
              ),
            ],
          ),
        );
        /*
        return Container(
          height: 60,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: colors.headerBg,
            border: Border(bottom: BorderSide(color: colors.border)),
          ),
          child: Row(
            children: [
              // App Logo and Name
              ClipRRect(
                borderRadius: BorderRadius.circular(8),
                child: Image.asset(
                  'assets/logo_icon.png',
                  width: 32,
                  height: 32,
                  fit: BoxFit.cover,
                  errorBuilder: (context, error, stackTrace) => Container(
                    width: 32,
                    height: 32,
                    decoration: BoxDecoration(
                      gradient: const LinearGradient(
                        colors: [Color(0xFFF2EDE3), Color(0xFFE7E0D0)],
                      ),
                      borderRadius: BorderRadius.circular(8),
                    ),
                    child: const Icon(Icons.data_object, color: Color(0xFF16161A), size: 18),
                  ),
                ),
              ),
              if (!isVeryCompact) ...[
                const SizedBox(width: 10),
                // Gene - Dec, 5, 2026: show QueryBridge brand in top header instead of UniPaaS
                // Text(
                //   'UniPaaS',
                //   style: GoogleFonts.outfit(
                //     color: colors.textPrimary,
                //     fontSize: 17,
                //     fontWeight: FontWeight.w600,
                //     letterSpacing: -0.2,
                //   ),
                // ),
                Text(
                  'QueryBridge',
                  style: GoogleFonts.outfit(
                    color: colors.textPrimary,
                    fontSize: 17,
                    fontWeight: FontWeight.w600,
                    letterSpacing: -0.2,
                  ),
                ),
              ],
              const SizedBox(width: 12),

              // The two halves of the app: build a query, or explore how the
              // programs wire the database together. The labels are the first
              // thing to go when the window is narrow.
              _buildAppModeToggle(showLabels: !isCompact),
              const SizedBox(width: 12),

              // Read-only Folder Path Display
              Expanded(
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 10, vertical: 6),
                  decoration: BoxDecoration(
                    color: colors.panelBg,
                    borderRadius: BorderRadius.circular(8),
                    border: Border.all(color: colors.border),
                  ),
                  child: Row(
                    children: [
                      Icon(Icons.folder_outlined, color: colors.accentIcon, size: 15),
                      const SizedBox(width: 8),
                      Expanded(
                        child: Tooltip(
                          message: _sourceDirectory,
                          child: Text(
                            _sourceDirectory,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: GoogleFonts.firaCode(
                              color: colors.textSecondary,
                              fontSize: 12,
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(width: 6),
                      Tooltip(
                        message: 'Change XML source folder',
                        child: InkWell(
                          onTap: _changeSourceDirectory,
                          borderRadius: BorderRadius.circular(5),
                          child: Padding(
                            padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 2),
                            child: Icon(Icons.folder_open, size: 15, color: colors.accent),
                          ),
                        ),
                      ),
                    ],
                  ),
                ),
              ),

              const SizedBox(width: 10),

              // Programs Ready Counter
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 6),
                decoration: BoxDecoration(
                  color: colors.successBg.withValues(
                    alpha: colors.isDark ? 0.35 : 1.0,
                  ),
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(
                    color: colors.successBorder.withValues(alpha: 0.5),
                  ),
                ),
                child: Row(
                  mainAxisSize: MainAxisSize.min,
                  crossAxisAlignment: CrossAxisAlignment.center,
                  children: [
                    Icon(Icons.check_circle_outline, size: 14, color: colors.successText),
                    const SizedBox(width: 6),
                    Text(
                      _isLoading
                          ? 'Scanning…'
                          : (isCompact
                              ? '${formatCount(_schemaService.programs.length)} ready'
                              : '${formatCount(_schemaService.programs.length)} programs ready'),
                      style: GoogleFonts.inter(
                        color: colors.successText,
                        fontSize: 11.5,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(width: 8),

              // Rescan Button
              _HeaderButton(
                icon: Icons.refresh,
                iconColor: _hasSourceChanges
                    ? (colors.isDark ? const Color(0xFFFBBF24) : const Color(0xFFD97706))
                    : colors.textSecondary,
                label: isCompact ? null : 'Rescan',
                tooltip: _hasSourceChanges
                    ? 'Source files updated — click to rescan (⌘R)'
                    : 'Rescan XML folder for new or updated files (⌘R)',
                onTap: _isLoading ? null : _rescanAndRefresh,
              ),
              const SizedBox(width: 8),

              // User Manual / Knowledge Base Button
              _HeaderButton(
                icon: Icons.menu_book_outlined,
                iconColor: colors.textSecondary,
                label: isCompact ? null : 'Manual',
                tooltip: 'User Guide & Manual (F1)',
                onTap: _openUserManual,
              ),
              const SizedBox(width: 8),

              // Theme Toggle
              _HeaderButton(
                icon: colors.isDark ? Icons.light_mode : Icons.dark_mode,
                iconColor: colors.isDark ? const Color(0xFFFBBF24) : colors.accent,
                tooltip: colors.isDark ? 'Switch to Light Mode' : 'Switch to Dark Mode',
                onTap: widget.onToggleTheme,
              ),
              const SizedBox(width: 8),

              // Check for Updates Button
              // Gene - Dec, 5, 2026: hide header update check button and spacer in Store builds
              // if (widget.updateController != null) ...[
              //   UpdateCheckButton(controller: widget.updateController!),
              //   const SizedBox(width: 8),
              // ],
              if (widget.updateController != null &&
                  !widget.updateController!.updatesDisabled) ...[
                UpdateCheckButton(controller: widget.updateController!),
                const SizedBox(width: 8),
              ],

              // About App Button
              _HeaderButton(
                icon: Icons.info_outline,
                iconColor: colors.textSecondary,
                tooltip: 'About MagicSoftSQL',
                onTap: _showAboutAppDialog,
              ),
            ],
          ),
        );
        */
      },
    );
  }

  void _showAboutAppDialog() {
    final colors = AppColors.of(context);
    // Gene - Dec, 4, 2026: Upgrade About dialog with raised shell, recessed shortcut well, and raised buttons
    showDialog(
      context: context,
      barrierColor: Colors.black.withValues(alpha: 0.52),
      builder: (context) => Dialog(
        backgroundColor: Colors.transparent,
        elevation: 0,
        shadowColor: Colors.transparent,
        surfaceTintColor: Colors.transparent,
        insetPadding: const EdgeInsets.symmetric(horizontal: 24, vertical: 24),
        child: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 468),
          child: NeuBox(
            kind: NeuSurfaceKind.raised,
            depth: NeuDepth.strong,
            isModalShell: true,
            borderRadius: 20,
            padding: const EdgeInsets.fromLTRB(24, 22, 24, 18),
            child: Column(
              mainAxisSize: MainAxisSize.min,
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Row(
                  children: [
                    NeuBox(
                      kind: NeuSurfaceKind.convex,
                      depth: NeuDepth.subtle,
                      borderRadius: 12,
                      padding: const EdgeInsets.all(3),
                      child: ClipRRect(
                        borderRadius: BorderRadius.circular(9),
                        child: Image.asset(
                          'assets/logo_icon.png',
                          width: 38,
                          height: 38,
                          fit: BoxFit.cover,
                          // Gene - Dec, 5, 2026: Match logo fallback to pure black and white icon
                          errorBuilder: (context, error, stackTrace) => Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              color: Colors.black,
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: const Icon(Icons.data_object, color: Colors.white, size: 22),
                          ),
                          /*
                          errorBuilder: (context, error, stackTrace) => Container(
                            width: 38,
                            height: 38,
                            decoration: BoxDecoration(
                              gradient: const LinearGradient(
                                colors: [Color(0xFFF2EDE3), Color(0xFFE7E0D0)],
                              ),
                              borderRadius: BorderRadius.circular(9),
                            ),
                            child: const Icon(Icons.data_object, color: Color(0xFF16161A), size: 22),
                          ),
                          */
                        ),
                      ),
                    ),
                    const SizedBox(width: 14),
                    Expanded(
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          // Gene - Dec, 5, 2026: update About dialog title to QueryBridge
                          // Text(
                          //   'MagicSoftSQL',
                          //   style: GoogleFonts.outfit(
                          //     color: colors.textPrimary,
                          //     fontSize: 18,
                          //     fontWeight: FontWeight.w700,
                          //   ),
                          // ),
                          Text(
                            'QueryBridge',
                            style: GoogleFonts.outfit(
                              color: colors.textPrimary,
                              fontSize: 18,
                              fontWeight: FontWeight.w700,
                            ),
                          ),
                          const SizedBox(height: 3),
                          Row(
                            children: [
                              NeuBox(
                                kind: NeuSurfaceKind.recessed,
                                depth: NeuDepth.subtle,
                                borderRadius: 6,
                                padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                                color: colors.accent.withValues(alpha: 0.14),
                                borderColor: colors.accent.withValues(alpha: 0.35),
                                child: Text(
                                  'v${AppInfo.appVersion}',
                                  style: GoogleFonts.firaCode(
                                    color: colors.accent,
                                    fontSize: 11,
                                    fontWeight: FontWeight.w600,
                                  ),
                                ),
                              ),
                              const SizedBox(width: 8),
                              Text(
                                'Production Release',
                                style: GoogleFonts.inter(
                                  color: colors.textMuted,
                                  fontSize: 12,
                                ),
                              ),
                            ],
                          ),
                        ],
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 16),
                Text(
                  'A high-performance desktop workbench designed to analyze, parse, and convert UniPaaS / Magic / XPA XML repositories into clean, optimized Microsoft SQL Server (T-SQL) queries and explore database schema relationships.',
                  style: GoogleFonts.inter(
                    color: colors.textSecondary,
                    fontSize: 12.5,
                    height: 1.45,
                  ),
                ),
                const SizedBox(height: 14),
                NeuBox(
                  kind: NeuSurfaceKind.recessed,
                  depth: NeuDepth.subtle,
                  borderRadius: 12,
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        'KEYBOARD SHORTCUTS',
                        style: GoogleFonts.inter(
                          color: colors.textMuted,
                          fontSize: 10.5,
                          fontWeight: FontWeight.w700,
                          letterSpacing: 0.5,
                        ),
                      ),
                      const SizedBox(height: 8),
                      _buildAboutShortcutRow(colors, 'F1 or Cmd / Ctrl + ?', 'User Manual & Help Center'),
                      _buildAboutShortcutRow(colors, 'Cmd / Ctrl + G or Enter', 'Generate SQL Query'),
                      _buildAboutShortcutRow(colors, 'Cmd / Ctrl + F', 'Focus Search Field'),
                      _buildAboutShortcutRow(colors, 'Cmd / Ctrl + S', 'Export SQL to .sql file'),
                      _buildAboutShortcutRow(colors, 'Cmd / Ctrl + R', 'Rescan XML Directory'),
                    ],
                  ),
                ),
                const SizedBox(height: 12),
                Row(
                  children: [
                    Expanded(
                      // Gene - Dec, 5, 2026: align About copyright with genexis.dev publisher metadata
                      // child: Text(
                      //   '© 2026 UniPaaS Tools. All rights reserved.',
                      //   style: GoogleFonts.inter(
                      //     color: colors.textMuted,
                      //     fontSize: 11,
                      //   ),
                      // ),
                      child: Text(
                        '© 2026 genexis.dev. All rights reserved.',
                        style: GoogleFonts.inter(
                          color: colors.textMuted,
                          fontSize: 11,
                        ),
                      ),
                    ),
                    Text(
                      'macOS & Windows',
                      style: GoogleFonts.inter(
                        color: colors.accent,
                        fontSize: 11,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                  ],
                ),
                const SizedBox(height: 18),
                Row(
                  mainAxisAlignment: MainAxisAlignment.end,
                  children: [
                    NeuOutlinedButtonShell(
                      borderRadius: 9,
                      child: OutlinedButton.icon(
                        onPressed: () {
                          Navigator.pop(context);
                          _openUserManual();
                        },
                        icon: Icon(Icons.menu_book_outlined, size: 15, color: colors.accent),
                        label: Text(
                          'User Manual (F1)',
                          style: GoogleFonts.inter(
                            fontSize: 12.5,
                            fontWeight: FontWeight.w600,
                            color: colors.accent,
                          ),
                        ),
                        style: OutlinedButton.styleFrom(
                          side: BorderSide.none,
                          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                        ),
                      ),
                    ),
                    const SizedBox(width: 10),
                    NeuAccentButtonShell(
                      borderRadius: 9,
                      child: ElevatedButton(
                        onPressed: () => Navigator.pop(context),
                        style: ElevatedButton.styleFrom(
                          backgroundColor: Colors.transparent,
                          shadowColor: Colors.transparent,
                          foregroundColor: colors.textOnAccent,
                          elevation: 0,
                          padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
                          shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(9)),
                        ),
                        child: Text(
                          'Done',
                          style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w600),
                        ),
                      ),
                    ),
                  ],
                ),
              ],
            ),
          ),
        ),
      ),
    );
    /*
    showDialog(
      context: context,
      builder: (context) => AlertDialog(
        backgroundColor: colors.cardBg,
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(14),
          side: BorderSide(color: colors.border),
        ),
        titlePadding: const EdgeInsets.fromLTRB(24, 20, 24, 12),
        contentPadding: const EdgeInsets.fromLTRB(24, 0, 24, 20),
        actionsPadding: const EdgeInsets.fromLTRB(24, 0, 24, 16),
        title: Row(
          children: [
            ClipRRect(
              borderRadius: BorderRadius.circular(10),
              child: Image.asset(
                'assets/logo_icon.png',
                width: 40,
                height: 40,
                fit: BoxFit.cover,
                errorBuilder: (context, error, stackTrace) => Container(
                  width: 40,
                  height: 40,
                  decoration: BoxDecoration(
                    gradient: const LinearGradient(
                      colors: [Color(0xFFF2EDE3), Color(0xFFE7E0D0)],
                    ),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: const Icon(Icons.data_object, color: Color(0xFF16161A), size: 24),
                ),
              ),
            ),
            const SizedBox(width: 14),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Text(
                    'MagicSoftSQL',
                    style: GoogleFonts.outfit(
                      color: colors.textPrimary,
                      fontSize: 18,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                  const SizedBox(height: 2),
                  Row(
                    children: [
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
                        decoration: BoxDecoration(
                          color: colors.accent.withValues(alpha: 0.15),
                          borderRadius: BorderRadius.circular(4),
                          border: Border.all(color: colors.accent.withValues(alpha: 0.3)),
                        ),
                        child: Text(
                          'v${AppInfo.appVersion}',
                          style: GoogleFonts.firaCode(
                            color: colors.accent,
                            fontSize: 11,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ),
                      const SizedBox(width: 8),
                      Text(
                        'Production Release',
                        style: GoogleFonts.inter(
                          color: colors.textMuted,
                          fontSize: 12,
                        ),
                      ),
                    ],
                  ),
                ],
              ),
            ),
          ],
        ),
        content: ConstrainedBox(
          constraints: const BoxConstraints(maxWidth: 440),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const SizedBox(height: 10),
              Text(
                'A high-performance desktop workbench designed to analyze, parse, and convert UniPaaS / Magic / XPA XML repositories into clean, optimized Microsoft SQL Server (T-SQL) queries and explore database schema relationships.',
                style: GoogleFonts.inter(
                  color: colors.textSecondary,
                  fontSize: 12.5,
                  height: 1.45,
                ),
              ),
              const SizedBox(height: 14),
              Container(
                padding: const EdgeInsets.all(10),
                decoration: BoxDecoration(
                  color: colors.panelBg,
                  borderRadius: BorderRadius.circular(8),
                  border: Border.all(color: colors.border),
                ),
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Text(
                      'KEYBOARD SHORTCUTS',
                      style: GoogleFonts.inter(
                        color: colors.textMuted,
                        fontSize: 10.5,
                        fontWeight: FontWeight.w700,
                        letterSpacing: 0.5,
                      ),
                    ),
                    const SizedBox(height: 6),
                    _buildAboutShortcutRow(colors, 'F1 or Cmd / Ctrl + ?', 'User Manual & Help Center'),
                    _buildAboutShortcutRow(colors, 'Cmd / Ctrl + G or Enter', 'Generate SQL Query'),
                    _buildAboutShortcutRow(colors, 'Cmd / Ctrl + F', 'Focus Search Field'),
                    _buildAboutShortcutRow(colors, 'Cmd / Ctrl + S', 'Export SQL to .sql file'),
                    _buildAboutShortcutRow(colors, 'Cmd / Ctrl + R', 'Rescan XML Directory'),
                  ],
                ),
              ),
              const SizedBox(height: 12),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      '© 2026 UniPaaS Tools. All rights reserved.',
                      style: GoogleFonts.inter(
                        color: colors.textMuted,
                        fontSize: 11,
                      ),
                    ),
                  ),
                  Text(
                    'macOS & Windows',
                    style: GoogleFonts.inter(
                      color: colors.accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w500,
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
        actions: [
          OutlinedButton.icon(
            onPressed: () {
              Navigator.pop(context);
              _openUserManual();
            },
            icon: Icon(Icons.menu_book_outlined, size: 15, color: colors.accent),
            label: Text(
              'User Manual (F1)',
              style: GoogleFonts.inter(
                fontSize: 12.5,
                fontWeight: FontWeight.w600,
                color: colors.accent,
              ),
            ),
            style: OutlinedButton.styleFrom(
              side: BorderSide(color: colors.accent.withValues(alpha: 0.4)),
              padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
            ),
          ),
          ElevatedButton(
            onPressed: () => Navigator.pop(context),
            style: ElevatedButton.styleFrom(
              backgroundColor: colors.accent,
              foregroundColor: colors.textOnAccent,
              padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 8),
              shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(6)),
            ),
            child: Text(
              'Done',
              style: GoogleFonts.inter(fontSize: 13, fontWeight: FontWeight.w600),
            ),
          ),
        ],
      ),
    );
    */
  }

  Widget _buildAboutShortcutRow(AppColors colors, String shortcut, String description) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3.0),
      child: Row(
        children: [
          // Gene - Dec, 4, 2026: Render shortcut badges as raised tactile keycaps
          NeuBox(
            kind: NeuSurfaceKind.convex,
            depth: NeuDepth.subtle,
            borderRadius: 5,
            padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 2),
            child: Text(
              shortcut,
              style: GoogleFonts.firaCode(
                color: colors.textPrimary,
                fontSize: 10.5,
              ),
            ),
          ),
          /*
          Container(
            padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1.5),
            decoration: BoxDecoration(
              color: colors.cardBg,
              borderRadius: BorderRadius.circular(4),
              border: Border.all(color: colors.border),
            ),
            child: Text(
              shortcut,
              style: GoogleFonts.firaCode(
                color: colors.textPrimary,
                fontSize: 10.5,
              ),
            ),
          ),
          */
          const SizedBox(width: 8),
          Expanded(
            child: Text(
              description,
              textAlign: TextAlign.right,
              style: GoogleFonts.inter(
                color: colors.textSecondary,
                fontSize: 11,
              ),
            ),
          ),
        ],
      ),
    );
  }

  Widget _buildAppModeToggle({required bool showLabels}) {
    final colors = AppColors.of(context);
    const modes = [
      (AppMode.generator, Icons.code, 'SQL Generator'),
      (AppMode.schema, Icons.schema_outlined, 'SQL Schema'),
    ];

    // Gene - Dec, 4, 2026: Use recessed track and raised active pill for top mode switch
    return NeuSegmentedTrack(
      borderRadius: 11,
      padding: const EdgeInsets.all(3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (mode, icon, label) in modes)
            NeuSegment(
              selected: _mode == mode,
              tooltip: showLabels ? '' : label,
              borderRadius: 8,
              padding: EdgeInsets.symmetric(
                horizontal: showLabels ? 11 : 9,
                vertical: 6,
              ),
              onTap: () => _switchMode(mode),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(
                    icon,
                    size: 14,
                    color: _mode == mode ? colors.accent : colors.textMuted,
                  ),
                  if (showLabels) ...[
                    const SizedBox(width: 7),
                    Text(
                      label,
                      style: GoogleFonts.inter(
                        color: _mode == mode
                            ? colors.textPrimary
                            : colors.textSecondary,
                        fontSize: 12,
                        fontWeight: FontWeight.w600,
                      ),
                    ),
                  ],
                ],
              ),
            ),
        ],
      ),
    );
    /*
    return Container(
      padding: const EdgeInsets.all(2),
      decoration: BoxDecoration(
        color: colors.panelBg,
        borderRadius: BorderRadius.circular(9),
        border: Border.all(color: colors.border),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          for (final (mode, icon, label) in modes)
            Tooltip(
              message: showLabels ? '' : label,
              child: InkWell(
                onTap: () => _switchMode(mode),
                borderRadius: BorderRadius.circular(7),
                child: AnimatedContainer(
                  duration: const Duration(milliseconds: 130),
                  padding: EdgeInsets.symmetric(
                    horizontal: showLabels ? 11 : 9,
                    vertical: 6,
                  ),
                  decoration: BoxDecoration(
                    color: _mode == mode ? colors.cardBg : Colors.transparent,
                    borderRadius: BorderRadius.circular(7),
                    border: Border.all(
                      color: _mode == mode
                          ? colors.selectedBorder
                          : Colors.transparent,
                    ),
                  ),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        icon,
                        size: 14,
                        color:
                            _mode == mode ? colors.accent : colors.textMuted,
                      ),
                      if (showLabels) ...[
                        const SizedBox(width: 7),
                        Text(
                          label,
                          style: GoogleFonts.inter(
                            color: _mode == mode
                                ? colors.textPrimary
                                : colors.textSecondary,
                            fontSize: 12,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ),
              ),
            ),
        ],
      ),
    );
    */
  }


  // ---------------------------------------------------------------------------
  // Programs
  // ---------------------------------------------------------------------------

  Widget _buildProgramsPanel() {
    final colors = AppColors.of(context);
    final programs = _visiblePrograms;

    // Gene - Dec, 4, 2026: Raise programs pane into a soft floating card with recessed search well
    return NeuBox(
      kind: NeuSurfaceKind.raised,
      depth: NeuDepth.medium,
      borderRadius: 16,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: NeuWell(
              borderRadius: 11,
              child: TextField(
                controller: _searchController,
                focusNode: _searchFocusNode,
                onChanged: _filterPrograms,
                style: GoogleFonts.inter(color: colors.textPrimary, fontSize: 13),
                decoration: InputDecoration(
                  hintText: 'Search programs...',
                  hintStyle: GoogleFonts.inter(color: colors.inputHint, fontSize: 13),
                  prefixIcon: Icon(Icons.search, color: colors.textMuted, size: 17),
                  prefixIconConstraints: const BoxConstraints(minWidth: 36),
                  suffixIcon: _searchController.text.isEmpty
                      ? null
                      : IconButton(
                          icon: Icon(Icons.close, size: 15, color: colors.textMuted),
                          splashRadius: 14,
                          onPressed: () {
                            _searchController.clear();
                            _filterPrograms('');
                          },
                        ),
                  filled: false,
                  isDense: true,
                  border: InputBorder.none,
                  enabledBorder: InputBorder.none,
                  focusedBorder: InputBorder.none,
                  contentPadding: const EdgeInsets.symmetric(vertical: 11),
                ),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 12, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${formatCount(programs.length)} shown',
                    style: GoogleFonts.inter(
                      color: colors.textMuted,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                NeuInteractive(
                  tooltip: _hideEmptyPrograms
                      ? 'Showing only programs with database tables'
                      : 'Showing all programs',
                  isActive: _hideEmptyPrograms,
                  borderRadius: 8,
                  depth: NeuDepth.subtle,
                  activeColor: colors.accent.withValues(alpha: 0.14),
                  activeBorderColor: colors.accent,
                  padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
                  onTap: () => setState(() => _hideEmptyPrograms = !_hideEmptyPrograms),
                  child: Row(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Icon(
                        _hideEmptyPrograms
                            ? Icons.filter_alt
                            : Icons.filter_alt_outlined,
                        size: 13,
                        color: _hideEmptyPrograms ? colors.accent : colors.textMuted,
                      ),
                      const SizedBox(width: 4),
                      Text(
                        'With tables',
                        style: GoogleFonts.inter(
                          color: _hideEmptyPrograms ? colors.accent : colors.textSecondary,
                          fontSize: 11,
                          fontWeight: _hideEmptyPrograms ? FontWeight.w600 : FontWeight.w500,
                        ),
                      ),
                    ],
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Stack(
              children: [
                if (programs.isEmpty && !_isLoading)
                  _EmptyState(
                    icon: Icons.search_off,
                    title: 'No programs match',
                    body: _searchController.text.isEmpty
                        ? 'Pick a different folder to scan.'
                        : 'Try a shorter search, or clear it to see everything.',
                  )
                else
                  ListView.builder(
                    padding: const EdgeInsets.fromLTRB(8, 2, 8, 12),
                    itemCount: programs.length,
                    itemBuilder: (context, index) =>
                        _buildProgramRow(programs[index], index),
                  ),
                if (_isLoading)
                  Positioned.fill(
                    child: Container(
                      color: colors.neuSurface.withValues(alpha: 0.85),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: colors.accent,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Reading XML files',
                              style: GoogleFonts.inter(
                                color: colors.textSecondary,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    /*
    return Container(
      color: colors.panelBg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: const EdgeInsets.fromLTRB(12, 12, 12, 8),
            child: TextField(
              controller: _searchController,
              focusNode: _searchFocusNode,
              onChanged: _filterPrograms,
              style: GoogleFonts.inter(color: colors.textPrimary, fontSize: 13),
              decoration: InputDecoration(
                hintText: 'Search programs...',
                hintStyle: GoogleFonts.inter(color: colors.textMuted, fontSize: 13),
                prefixIcon: Icon(Icons.search, color: colors.textMuted, size: 17),
                prefixIconConstraints: const BoxConstraints(minWidth: 36),
                suffixIcon: _searchController.text.isEmpty
                    ? null
                    : IconButton(
                        icon: Icon(Icons.close, size: 15, color: colors.textMuted),
                        splashRadius: 14,
                        onPressed: () {
                          _searchController.clear();
                          _filterPrograms('');
                        },
                      ),
                filled: true,
                fillColor: colors.cardBg,
                isDense: true,
                border: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide.none,
                ),
                focusedBorder: OutlineInputBorder(
                  borderRadius: BorderRadius.circular(8),
                  borderSide: BorderSide(color: colors.inputFocusBorder),
                ),
                contentPadding: const EdgeInsets.symmetric(vertical: 11),
              ),
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(14, 0, 10, 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    '${formatCount(programs.length)} shown',
                    style: GoogleFonts.inter(
                      color: colors.textMuted,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                      letterSpacing: 0.4,
                    ),
                  ),
                ),
                Tooltip(
                  message: _hideEmptyPrograms
                      ? 'Showing only programs with database tables'
                      : 'Showing all programs',
                  child: InkWell(
                    onTap: () => setState(() => _hideEmptyPrograms = !_hideEmptyPrograms),
                    borderRadius: BorderRadius.circular(6),
                    child: Container(
                      padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
                      decoration: BoxDecoration(
                        color: _hideEmptyPrograms
                            ? colors.accent.withValues(alpha: 0.15)
                            : colors.cardBg,
                        borderRadius: BorderRadius.circular(6),
                        border: Border.all(
                          color: _hideEmptyPrograms ? colors.accent : colors.border,
                        ),
                      ),
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Icon(
                            _hideEmptyPrograms
                                ? Icons.filter_alt
                                : Icons.filter_alt_outlined,
                            size: 13,
                            color: _hideEmptyPrograms ? colors.accent : colors.textMuted,
                          ),
                          const SizedBox(width: 4),
                          Text(
                            'With tables',
                            style: GoogleFonts.inter(
                              color: _hideEmptyPrograms ? colors.accent : colors.textSecondary,
                              fontSize: 11,
                              fontWeight: _hideEmptyPrograms ? FontWeight.w600 : FontWeight.w500,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                ),
              ],
            ),
          ),
          Expanded(
            child: Stack(
              children: [
                if (programs.isEmpty && !_isLoading)
                  _EmptyState(
                    icon: Icons.search_off,
                    title: 'No programs match',
                    body: _searchController.text.isEmpty
                        ? 'Pick a different folder to scan.'
                        : 'Try a shorter search, or clear it to see everything.',
                  )
                else
                  ListView.builder(
                    padding: const EdgeInsets.fromLTRB(8, 0, 8, 12),
                    itemCount: programs.length,
                    itemBuilder: (context, index) =>
                        _buildProgramRow(programs[index], index),
                  ),
                if (_isLoading)
                  Positioned.fill(
                    child: Container(
                      color: colors.panelBg.withValues(alpha: 0.85),
                      child: Center(
                        child: Column(
                          mainAxisSize: MainAxisSize.min,
                          children: [
                            SizedBox(
                              width: 22,
                              height: 22,
                              child: CircularProgressIndicator(
                                strokeWidth: 2.5,
                                color: colors.accent,
                              ),
                            ),
                            const SizedBox(height: 12),
                            Text(
                              'Reading XML files',
                              style: GoogleFonts.inter(
                                color: colors.textSecondary,
                                fontSize: 12,
                                fontWeight: FontWeight.w500,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ],
      ),
    );
    */
  }

  /// The program number as shown in the list, which is also the first segment
  /// of every task number underneath it.
  String _programNumber(ProgramMetadata prog, int fallbackIndex) {
    final repoIdx = _schemaService.programs.indexWhere((p) => p.id == prog.id);
    return (repoIdx >= 0 ? repoIdx + 1 : fallbackIndex + 1).toString();
  }

  Widget _buildProgramRow(ProgramMetadata prog, int index) {
    final isSelected = _selectedProgramMeta?.id == prog.id;
    final showTree = isSelected && _treeOpen && _parsedProgram != null;

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      mainAxisSize: MainAxisSize.min,
      children: [
        _buildProgramHeaderRow(prog, index, isSelected),
        if (showTree) _buildTaskTree(_programNumber(prog, index)),
      ],
    );
  }

  Widget _buildProgramHeaderRow(ProgramMetadata prog, int index, bool isSelected) {
    final colors = AppColors.of(context);
    final isDisabled = !prog.hasTables;
    final hasTree = isSelected && (_parsedProgram?.tasks.isNotEmpty ?? false);
    // Selecting the program means "the whole program", which is also what the
    // All-tasks output shows.
    final wholeProgramSelected = isSelected && _selectedTask == null;

    // Gene - Dec, 4, 2026: Highlight active program row with a recessed soft pill
    return InkWell(
      onTap: isDisabled
          ? null
          : () {
              if (isSelected) {
                setState(() {
                  _selectedTask = null;
                  _treeOpen = true;
                  _generateSql();
                });
              } else {
                _selectProgram(prog);
              }
            },
      borderRadius: BorderRadius.circular(10),
      hoverColor: colors.hoverBg.withValues(alpha: 0.45),
      child: NeuBox(
        kind: wholeProgramSelected ? NeuSurfaceKind.recessed : NeuSurfaceKind.flat,
        depth: NeuDepth.subtle,
        margin: const EdgeInsets.only(bottom: 3),
        padding: const EdgeInsets.only(left: 4, right: 8, top: 7, bottom: 7),
        borderRadius: 10,
        color: wholeProgramSelected
            ? colors.selectedBg
            : (isSelected ? colors.selectedBg.withValues(alpha: 0.45) : Colors.transparent),
        borderColor: wholeProgramSelected
            ? colors.selectedBorder
            : (isSelected ? colors.selectedBorder.withValues(alpha: 0.35) : Colors.transparent),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              child: hasTree
                  ? InkWell(
                      onTap: () => setState(() => _treeOpen = !_treeOpen),
                      borderRadius: BorderRadius.circular(4),
                      child: Icon(
                        _treeOpen ? Icons.arrow_drop_down : Icons.arrow_right,
                        size: 18,
                        color: colors.textSecondary,
                      ),
                    )
                  : null,
            ),
            SizedBox(
              // Wide enough for the highest repository position we can render
              // ("#99999"); at 30 a 4-digit position wrapped and read as a
              // different, smaller number.
              width: 40,
              child: Text(
                '#${_programNumber(prog, index)}',
                textAlign: TextAlign.right,
                maxLines: 1,
                softWrap: false,
                style: GoogleFonts.firaCode(
                  color: isDisabled
                      ? colors.textMuted.withValues(alpha: 0.5)
                      : (isSelected ? colors.accent : colors.textMuted),
                  fontSize: 10.5,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    prog.name,
                    style: GoogleFonts.inter(
                      color: isDisabled
                          ? colors.textMuted
                          : (isSelected ? colors.textPrimary : colors.textSecondary),
                      fontSize: 12.5,
                      fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 1),
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          prog.filename,
                          style: GoogleFonts.firaCode(
                            color: colors.textMuted.withValues(alpha: isDisabled ? 0.5 : 0.85),
                            fontSize: 9.5,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      if (wholeProgramSelected) ...[
                        const SizedBox(width: 6),
                        Text(
                          '· whole program',
                          style: GoogleFonts.inter(
                            color: colors.accent,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            if (isDisabled)
              Tooltip(
                message: 'No database tables, so there is nothing to generate',
                child: Icon(Icons.block, size: 12, color: colors.textMuted.withValues(alpha: 0.6)),
              ),
          ],
        ),
      ),
    );
    /*
    return InkWell(
      onTap: isDisabled
          ? null
          : () {
              if (isSelected) {
                setState(() {
                  _selectedTask = null;
                  _treeOpen = true;
                  _generateSql();
                });
              } else {
                _selectProgram(prog);
              }
            },
      borderRadius: BorderRadius.circular(7),
      child: Container(
        margin: const EdgeInsets.only(bottom: 2),
        padding: const EdgeInsets.only(left: 4, right: 8, top: 7, bottom: 7),
        decoration: BoxDecoration(
          color: wholeProgramSelected
              ? colors.selectedBg
              : (isSelected ? colors.selectedBg.withValues(alpha: 0.45) : Colors.transparent),
          borderRadius: BorderRadius.circular(7),
          border: Border.all(
            color: wholeProgramSelected ? colors.selectedBorder : Colors.transparent,
          ),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 18,
              child: hasTree
                  ? InkWell(
                      onTap: () => setState(() => _treeOpen = !_treeOpen),
                      borderRadius: BorderRadius.circular(4),
                      child: Icon(
                        _treeOpen ? Icons.arrow_drop_down : Icons.arrow_right,
                        size: 18,
                        color: colors.textSecondary,
                      ),
                    )
                  : null,
            ),
            SizedBox(
              // Wide enough for the highest repository position we can render
              // ("#99999"); at 30 a 4-digit position wrapped and read as a
              // different, smaller number.
              width: 40,
              child: Text(
                '#${_programNumber(prog, index)}',
                textAlign: TextAlign.right,
                maxLines: 1,
                softWrap: false,
                style: GoogleFonts.firaCode(
                  color: isDisabled
                      ? colors.textMuted.withValues(alpha: 0.5)
                      : (isSelected ? colors.accent : colors.textMuted),
                  fontSize: 10.5,
                  fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
                ),
              ),
            ),
            const SizedBox(width: 9),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                children: [
                  Text(
                    prog.name,
                    style: GoogleFonts.inter(
                      color: isDisabled
                          ? colors.textMuted
                          : (isSelected ? colors.textPrimary : colors.textSecondary),
                      fontSize: 12.5,
                      fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                    ),
                    maxLines: 1,
                    overflow: TextOverflow.ellipsis,
                  ),
                  const SizedBox(height: 1),
                  Row(
                    children: [
                      Flexible(
                        child: Text(
                          prog.filename,
                          style: GoogleFonts.firaCode(
                            color: colors.textMuted.withValues(alpha: isDisabled ? 0.5 : 0.85),
                            fontSize: 9.5,
                          ),
                          maxLines: 1,
                          overflow: TextOverflow.ellipsis,
                        ),
                      ),
                      // The root task below carries the same name and number,
                      // so say what picking the program itself means.
                      if (wholeProgramSelected) ...[
                        const SizedBox(width: 6),
                        Text(
                          '· whole program',
                          style: GoogleFonts.inter(
                            color: colors.accent,
                            fontSize: 9.5,
                            fontWeight: FontWeight.w600,
                          ),
                        ),
                      ],
                    ],
                  ),
                ],
              ),
            ),
            if (isDisabled)
              Tooltip(
                message: 'No database tables, so there is nothing to generate',
                child: Icon(Icons.block, size: 12, color: colors.textMuted.withValues(alpha: 0.6)),
              ),
          ],
        ),
      ),
    );
    */
  }

  // ---------------------------------------------------------------------------
  // Task tree
  // ---------------------------------------------------------------------------

  /// Tasks in tree order, skipping anything inside a collapsed parent.
  List<ParsedTask> _visibleTasks() {
    final visible = <ParsedTask>[];
    void walk(ParsedTask task) {
      visible.add(task);
      if (_collapsedTasks.contains(task.hierarchyPath)) return;
      for (final child in task.subTasks) {
        walk(child);
      }
    }

    for (final root in _parsedProgram?.tasks ?? const <ParsedTask>[]) {
      walk(root);
    }
    return visible;
  }

  Widget _buildTaskTree(String programNumber) {
    final colors = AppColors.of(context);
    final tasks = _visibleTasks();
    final total = _parsedProgram!.allTasksFlattened.length;
    final anyParents = _parsedProgram!.allTasksFlattened.any((t) => t.hasSubTasks);

    // Gene - Dec, 4, 2026: Tuck task tree inside a recessed soft pocket
    return NeuBox(
      kind: NeuSurfaceKind.recessed,
      depth: NeuDepth.subtle,
      margin: const EdgeInsets.only(left: 10, right: 2, top: 2, bottom: 8),
      padding: const EdgeInsets.fromLTRB(6, 5, 4, 5),
      borderRadius: 10,
      color: colors.neuRecessed.withValues(alpha: colors.isDark ? 0.85 : 0.9),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (anyParents)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 1, bottom: 4),
              child: Row(
                children: [
                  Text(
                    '$total ${total == 1 ? 'task' : 'tasks'}',
                    style: GoogleFonts.inter(
                      color: colors.textMuted,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  _TreeAction(
                    label: _collapsedTasks.isEmpty ? 'Collapse all' : 'Expand all',
                    onTap: () => setState(() {
                      if (_collapsedTasks.isEmpty) {
                        _collapsedTasks.addAll(_parsedProgram!.allTasksFlattened
                            .where((t) => t.hasSubTasks)
                            .map((t) => t.hierarchyPath));
                      } else {
                        _collapsedTasks.clear();
                      }
                    }),
                  ),
                ],
              ),
            ),
          for (final task in tasks) _buildTaskRow(task, programNumber),
        ],
      ),
    );
    /*
    return Container(
      margin: const EdgeInsets.only(left: 13, bottom: 8),
      padding: const EdgeInsets.only(left: 5),
      decoration: BoxDecoration(
        border: Border(
          left: BorderSide(color: colors.accent.withValues(alpha: 0.35), width: 2),
        ),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        mainAxisSize: MainAxisSize.min,
        children: [
          if (anyParents)
            Padding(
              padding: const EdgeInsets.only(left: 4, top: 2, bottom: 3),
              child: Row(
                children: [
                  Text(
                    '$total ${total == 1 ? 'task' : 'tasks'}',
                    style: GoogleFonts.inter(
                      color: colors.textMuted,
                      fontSize: 10,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                  const Spacer(),
                  _TreeAction(
                    label: _collapsedTasks.isEmpty ? 'Collapse all' : 'Expand all',
                    onTap: () => setState(() {
                      if (_collapsedTasks.isEmpty) {
                        _collapsedTasks.addAll(_parsedProgram!.allTasksFlattened
                            .where((t) => t.hasSubTasks)
                            .map((t) => t.hierarchyPath));
                      } else {
                        _collapsedTasks.clear();
                      }
                    }),
                  ),
                ],
              ),
            ),
          for (final task in tasks) _buildTaskRow(task, programNumber),
        ],
      ),
    );
    */
  }

  Widget _buildTaskRow(ParsedTask task, String programNumber) {
    final colors = AppColors.of(context);
    final isSelected = identical(_selectedTask, task);
    final isCollapsed = _collapsedTasks.contains(task.hierarchyPath);
    final accent = task.isChild ? colors.accentSecondary : colors.accent;

    return InkWell(
      onTap: () => setState(() {
        _selectedTask = task;
        _generateSql();
      }),
      borderRadius: BorderRadius.circular(5),
      child: Container(
        margin: EdgeInsets.only(left: task.level * 11.0, bottom: 1),
        padding: const EdgeInsets.only(right: 6, top: 4, bottom: 4),
        decoration: BoxDecoration(
          color: isSelected ? accent.withValues(alpha: 0.18) : Colors.transparent,
          borderRadius: BorderRadius.circular(5),
          border: Border.all(color: isSelected ? accent : Colors.transparent),
        ),
        child: Row(
          children: [
            SizedBox(
              width: 16,
              child: task.hasSubTasks
                  ? InkWell(
                      onTap: () => setState(() {
                        if (isCollapsed) {
                          _collapsedTasks.remove(task.hierarchyPath);
                        } else {
                          _collapsedTasks.add(task.hierarchyPath);
                        }
                      }),
                      borderRadius: BorderRadius.circular(3),
                      child: Icon(
                        isCollapsed ? Icons.arrow_right : Icons.arrow_drop_down,
                        size: 16,
                        color: colors.textSecondary,
                      ),
                    )
                  : Icon(
                      Icons.remove,
                      size: 8,
                      color: colors.textMuted.withValues(alpha: 0.4),
                    ),
            ),
            const SizedBox(width: 2),
            Text(
              task.numberWithin(programNumber),
              style: GoogleFonts.firaCode(
                color: isSelected ? accent : colors.textMuted,
                fontSize: 9.5,
                fontWeight: isSelected ? FontWeight.w700 : FontWeight.w400,
              ),
            ),
            const SizedBox(width: 7),
            Expanded(
              child: Text(
                task.description,
                style: GoogleFonts.inter(
                  color: isSelected ? colors.textPrimary : colors.textSecondary,
                  fontSize: 11.5,
                  fontWeight: isSelected ? FontWeight.w600 : FontWeight.w400,
                ),
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
              ),
            ),
            if (isCollapsed && task.subTasks.isNotEmpty) ...[
              const SizedBox(width: 4),
              Text(
                '+${_countDescendants(task)}',
                style: GoogleFonts.firaCode(color: colors.textMuted, fontSize: 9),
              ),
            ],
            if (task.isDirectSql) ...[
              const SizedBox(width: 4),
              Tooltip(
                message: 'Direct SQL (${task.directSql?.database ?? ""})',
                child: Container(
                  padding: const EdgeInsets.symmetric(horizontal: 4, vertical: 1),
                  decoration: BoxDecoration(
                    color: colors.accentSecondary.withValues(alpha: 0.16),
                    borderRadius: BorderRadius.circular(3),
                    border: Border.all(
                      color: colors.accentSecondary.withValues(alpha: 0.4),
                      width: 0.8,
                    ),
                  ),
                  child: Text(
                    'SQL',
                    style: GoogleFonts.firaCode(
                      color: colors.accentSecondary,
                      fontSize: 8.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ),
              ),
            ],
            if (!task.hasDataSource) ...[
              const SizedBox(width: 4),
              Tooltip(
                message: 'No data source, so this task produces no SQL',
                child: Icon(
                  Icons.remove_circle_outline,
                  size: 10,
                  color: colors.textMuted.withValues(alpha: 0.55),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  static int _countDescendants(ParsedTask task) =>
      task.allDescendantsFlattened.length - 1;

  // ---------------------------------------------------------------------------
  // Output
  // ---------------------------------------------------------------------------

  Widget _buildOutputPanel() {
    final colors = AppColors.of(context);
    // Gene - Dec, 4, 2026: Raise center output workbench and inset the SQL canvas well
    return NeuBox(
      kind: NeuSurfaceKind.raised,
      depth: NeuDepth.medium,
      borderRadius: 16,
      clipBehavior: Clip.antiAlias,
      child: Column(
        children: [
          _buildOutputToolbar(),
          Expanded(
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 10, 12, 12),
              child: ClipRRect(
                borderRadius: BorderRadius.circular(12),
                child: _selectedProgramMeta == null
                    ? NeuBox(
                        kind: NeuSurfaceKind.recessed,
                        depth: NeuDepth.subtle,
                        borderRadius: 12,
                        color: colors.codeBg,
                        child: _EmptyState(
                          icon: Icons.bolt_outlined,
                          title: 'Choose a program to convert',
                          body: 'Pick one from the list on the left. Its uniPaaS dataview, '
                              'links and ranges become a MSSQL query here.',
                        ),
                      )
                    : SqlView(sql: _generatedSql),
              ),
            ),
          ),
        ],
      ),
    );
    /*
    return Column(
      children: [
        _buildOutputToolbar(),
        Expanded(
          child: _selectedProgramMeta == null
              ? Container(
                  color: colors.codeBg,
                  child: _EmptyState(
                    icon: Icons.bolt_outlined,
                    title: 'Choose a program to convert',
                    body: 'Pick one from the list on the left. Its uniPaaS dataview, '
                        'links and ranges become a MSSQL query here.',
                  ),
                )
              : SqlView(sql: _generatedSql),
        ),
      ],
    );
    */
  }

  Widget _buildOutputToolbar() {
    final colors = AppColors.of(context);
    final allTasks = _parsedProgram?.allTasksFlattened ?? const <ParsedTask>[];
    final joinCount = allTasks.fold(0, (sum, t) => sum + t.joins.length);
    final hasOutput = _canGenerate &&
        _generatedSql.isNotEmpty &&
        !_generatedSql.startsWith('-- No database tables');

    return LayoutBuilder(
      builder: (context, constraints) {
        // Under pressure the identity gives up space first, then the counts;
        // the actions stay put so Generate is never scrolled out of reach.
        final showStats = constraints.maxWidth > 880 && _parsedProgram != null;
        final showLabels = constraints.maxWidth > 720;

        // Gene - Dec, 4, 2026: Soften toolbar separation and use raised primary CTA shell
        return Container(
          height: 58,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: colors.neuSurfaceLight.withValues(alpha: 0.45),
            border: Border(bottom: BorderSide(color: colors.border.withValues(alpha: 0.55))),
          ),
          child: Row(
            children: [
              Flexible(child: _buildIdentity(allTasks)),
              if (showStats) ...[
                const SizedBox(width: 14),
                _StatPill(label: 'tasks', value: allTasks.length, color: colors.statTasks),
                const SizedBox(width: 6),
                _StatPill(label: 'joins', value: joinCount, color: colors.statJoins),
              ],
              const Spacer(),
              if (_canGenerate && _activeParameters.isNotEmpty) ...[
                _ToolbarButton(
                  icon: Icons.tune,
                  label: showLabels ? '${_activeParameters.length} Params' : '${_activeParameters.length}',
                  isActive: _paramsOpen,
                  tooltip: _paramsOpen ? 'Hide parameters panel' : 'Show parameters panel (${_activeParameters.length} active)',
                  onTap: () => setState(() => _paramsOpen = !_paramsOpen),
                ),
                const SizedBox(width: 8),
              ],
              _buildModeToggle(showLabels),
              const SizedBox(width: 8),
              Tooltip(
                message: _canGenerate ? 'Generate T-SQL query' : 'No tables available to generate SQL',
                child: NeuAccentButtonShell(
                  enabled: _canGenerate,
                  borderRadius: 10,
                  child: ElevatedButton.icon(
                    onPressed: _canGenerate ? _generateSql : null,
                    style: ElevatedButton.styleFrom(
                      backgroundColor: Colors.transparent,
                      shadowColor: Colors.transparent,
                      disabledBackgroundColor: Colors.transparent,
                      foregroundColor: colors.textOnAccent,
                      disabledForegroundColor: colors.textMuted,
                      elevation: 0,
                      padding: EdgeInsets.symmetric(horizontal: showLabels ? 14 : 10, vertical: 11),
                      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(10)),
                    ),
                    icon: _isGenerating
                        ? const SizedBox(
                            width: 14,
                            height: 14,
                            child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                          )
                        : const Icon(Icons.bolt, size: 16),
                    label: Text(
                      showLabels ? 'Generate SQL' : 'Generate',
                      style: GoogleFonts.inter(fontSize: 12.5, fontWeight: FontWeight.w600),
                    ),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _ToolbarButton(
                icon: Icons.copy_all_outlined,
                label: showLabels ? 'Copy' : null,
                tooltip: hasOutput ? 'Copy SQL query to clipboard' : 'No SQL output to copy',
                onTap: hasOutput ? _copyToClipboard : null,
              ),
              const SizedBox(width: 8),
              _ToolbarButton(
                icon: Icons.file_download_outlined,
                label: showLabels ? 'Export' : null,
                tooltip: hasOutput ? 'Export SQL query to file (Cmd/Ctrl+S)' : 'No SQL output to export',
                onTap: hasOutput ? _exportSqlToFile : null,
              ),
            ],
          ),
        );
        /*
        return Container(
          height: 56,
          padding: const EdgeInsets.symmetric(horizontal: 16),
          decoration: BoxDecoration(
            color: colors.headerBg,
            border: Border(bottom: BorderSide(color: colors.border)),
          ),
          child: Row(
            children: [
              Flexible(child: _buildIdentity(allTasks)),
              if (showStats) ...[
                const SizedBox(width: 14),
                _StatPill(label: 'tasks', value: allTasks.length, color: colors.statTasks),
                const SizedBox(width: 6),
                _StatPill(label: 'joins', value: joinCount, color: colors.statJoins),
              ],
              const Spacer(),
              if (_canGenerate && _activeParameters.isNotEmpty) ...[
                _ToolbarButton(
                  icon: Icons.tune,
                  label: showLabels ? '${_activeParameters.length} Params' : '${_activeParameters.length}',
                  isActive: _paramsOpen,
                  tooltip: _paramsOpen ? 'Hide parameters panel' : 'Show parameters panel (${_activeParameters.length} active)',
                  onTap: () => setState(() => _paramsOpen = !_paramsOpen),
                ),
                const SizedBox(width: 8),
              ],
              _buildModeToggle(showLabels),
              const SizedBox(width: 8),
              Tooltip(
                message: _canGenerate ? 'Generate T-SQL query' : 'No tables available to generate SQL',
                child: ElevatedButton.icon(
                  onPressed: _canGenerate ? _generateSql : null,
                  style: ElevatedButton.styleFrom(
                    backgroundColor: colors.accent,
                    foregroundColor: colors.textOnAccent,
                    disabledBackgroundColor: colors.disabledBg,
                    disabledForegroundColor: colors.textMuted,
                    elevation: 0,
                    padding: EdgeInsets.symmetric(horizontal: showLabels ? 14 : 10, vertical: 11),
                    shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
                  ),
                  icon: _isGenerating
                      ? const SizedBox(
                          width: 14,
                          height: 14,
                          child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2),
                        )
                      : const Icon(Icons.bolt, size: 16),
                  label: Text(
                    showLabels ? 'Generate SQL' : 'Generate',
                    style: GoogleFonts.inter(fontSize: 12.5, fontWeight: FontWeight.w600),
                  ),
                ),
              ),
              const SizedBox(width: 8),
              _ToolbarButton(
                icon: Icons.copy_all_outlined,
                label: showLabels ? 'Copy' : null,
                tooltip: hasOutput ? 'Copy SQL query to clipboard' : 'No SQL output to copy',
                onTap: hasOutput ? _copyToClipboard : null,
              ),
              const SizedBox(width: 8),
              _ToolbarButton(
                icon: Icons.file_download_outlined,
                label: showLabels ? 'Export' : null,
                tooltip: hasOutput ? 'Export SQL query to file (Cmd/Ctrl+S)' : 'No SQL output to export',
                onTap: hasOutput ? _exportSqlToFile : null,
              ),
            ],
          ),
        );
        */
      },
    );
  }

  /// What you are looking at. The tree on the left is what chooses it, so this
  /// states the selection rather than offering a second way to change it.
  Widget _buildIdentity(List<ParsedTask> allTasks) {
    final colors = AppColors.of(context);
    final meta = _selectedProgramMeta;

    if (meta == null) {
      return Text(
        'No program selected',
        style: GoogleFonts.inter(color: colors.textMuted, fontSize: 13),
      );
    }

    final programNumber = _programNumber(meta, 0);
    final task = _selectedTask;

    return Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        Text(
          task == null ? '#$programNumber' : task.numberWithin(programNumber),
          style: GoogleFonts.firaCode(
            color: colors.accent,
            fontSize: 12.5,
            fontWeight: FontWeight.w700,
          ),
        ),
        const SizedBox(width: 10),
        Flexible(
          child: Text(
            task?.description ?? meta.name,
            style: GoogleFonts.outfit(
              color: colors.textPrimary,
              fontSize: 15,
              fontWeight: FontWeight.w600,
            ),
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (task == null && allTasks.length > 1) ...[
          const SizedBox(width: 9),
          Text(
            'all tasks',
            style: GoogleFonts.inter(color: colors.textMuted, fontSize: 11.5),
          ),
        ],
        if (task != null && task.isDirectSql) ...[
          const SizedBox(width: 10),
          // Gene - Dec, 4, 2026: Render Direct SQL badge as a tactile NeuInteractive pill
          NeuInteractive(
            borderRadius: 8,
            depth: NeuDepth.subtle,
            color: colors.accentSecondary.withValues(alpha: 0.14),
            borderColor: colors.accentSecondary.withValues(alpha: 0.4),
            padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
            onTap: () => showDirectSqlCommandDialog(
              context,
              task: task,
              programName: meta.name,
              programNumber: programNumber,
            ),
            child: Row(
              mainAxisSize: MainAxisSize.min,
              children: [
                Icon(Icons.terminal, size: 13, color: colors.accentSecondary),
                const SizedBox(width: 5),
                Text(
                  'Direct SQL: ${task.directSql!.database.isEmpty ? "(Default)" : task.directSql!.database}',
                  style: GoogleFonts.inter(
                    fontSize: 11.5,
                    fontWeight: FontWeight.w600,
                    color: colors.accentSecondary,
                  ),
                ),
              ],
            ),
          ),
          /*
          InkWell(
            onTap: () => showDirectSqlCommandDialog(
              context,
              task: task,
              programName: meta.name,
              programNumber: programNumber,
            ),
            borderRadius: BorderRadius.circular(6),
            child: Container(
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 4),
              decoration: BoxDecoration(
                color: colors.accentSecondary.withValues(alpha: 0.15),
                borderRadius: BorderRadius.circular(6),
                border: Border.all(
                  color: colors.accentSecondary.withValues(alpha: 0.45),
                ),
              ),
              child: Row(
                mainAxisSize: MainAxisSize.min,
                children: [
                  Icon(Icons.terminal, size: 13, color: colors.accentSecondary),
                  const SizedBox(width: 5),
                  Text(
                    'Direct SQL: ${task.directSql!.database.isEmpty ? "(Default)" : task.directSql!.database}',
                    style: GoogleFonts.inter(
                      fontSize: 11.5,
                      fontWeight: FontWeight.w600,
                      color: colors.accentSecondary,
                    ),
                  ),
                ],
              ),
            ),
          ),
          */
        ],
      ],
    );
  }

  Widget _buildModeToggle(bool showLabels) {
    final colors = AppColors.of(context);

    Widget segment(String text, bool selected, VoidCallback onTap) {
      return NeuSegment(
        selected: selected,
        useAccentFill: true,
        borderRadius: 7,
        padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 5),
        onTap: _canGenerate ? onTap : null,
        child: Text(
          text,
          style: GoogleFonts.inter(
            fontSize: 12,
            fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
            color: selected
                ? colors.textOnAccent
                : (_canGenerate ? colors.textSecondary : colors.textMuted),
          ),
        ),
      );
    }

    // Gene - Dec, 4, 2026: Switch Params/Values toggle to NeuSegmentedTrack
    return Tooltip(
      message: 'Params: keeps @variables in the query.\nValues: writes literal values into the query.',
      child: NeuSegmentedTrack(
        borderRadius: 10,
        padding: const EdgeInsets.all(3),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            segment(showLabels ? 'Params' : '@', !_injectValues, () {
              setState(() {
                _injectValues = false;
                _generateSql();
              });
            }),
            const SizedBox(width: 2),
            segment(showLabels ? 'Values' : '"', _injectValues, () {
              setState(() {
                _injectValues = true;
                _generateSql();
              });
            }),
          ],
        ),
      ),
    );
    /*
    Widget segment(String text, bool selected, VoidCallback onTap) {
      return InkWell(
        onTap: _canGenerate ? onTap : null,
        borderRadius: BorderRadius.circular(6),
        child: AnimatedContainer(
          duration: const Duration(milliseconds: 120),
          padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 5),
          decoration: BoxDecoration(
            color: selected ? colors.accent : Colors.transparent,
            borderRadius: BorderRadius.circular(6),
          ),
          child: Text(
            text,
            style: GoogleFonts.inter(
              fontSize: 12,
              fontWeight: selected ? FontWeight.w600 : FontWeight.w500,
              color: selected
                  ? colors.textOnAccent
                  : (_canGenerate ? colors.textSecondary : colors.textMuted),
            ),
          ),
        ),
      );
    }

    return Tooltip(
      message: 'Params: keeps @variables in the query.\nValues: writes literal values into the query.',
      child: Container(
        padding: const EdgeInsets.all(3),
        decoration: BoxDecoration(
          color: colors.chipBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          children: [
            segment(showLabels ? 'Params' : '@', !_injectValues, () {
              setState(() {
                _injectValues = false;
                _generateSql();
              });
            }),
            const SizedBox(width: 2),
            segment(showLabels ? 'Values' : '"', _injectValues, () {
              setState(() {
                _injectValues = true;
                _generateSql();
              });
            }),
          ],
        ),
      ),
    );
    */
  }

  // ---------------------------------------------------------------------------
  // Parameters
  // ---------------------------------------------------------------------------

  Widget _buildParametersPanel() {
    final colors = AppColors.of(context);

    // Gene - Dec, 4, 2026: Raise parameters inspector into a floating soft card
    return NeuBox(
      kind: NeuSurfaceKind.raised,
      depth: NeuDepth.medium,
      borderRadius: 16,
      clipBehavior: Clip.antiAlias,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 58,
            padding: const EdgeInsets.only(left: 16, right: 12),
            decoration: BoxDecoration(
              color: colors.neuSurfaceLight.withValues(alpha: 0.45),
              border: Border(bottom: BorderSide(color: colors.border.withValues(alpha: 0.55))),
            ),
            child: Row(
              children: [
                Icon(Icons.tune, size: 16, color: colors.accent),
                const SizedBox(width: 8),
                Text(
                  'Parameters',
                  style: GoogleFonts.outfit(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 8),
                NeuBox(
                  kind: NeuSurfaceKind.recessed,
                  depth: NeuDepth.subtle,
                  borderRadius: 10,
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  color: colors.accent.withValues(alpha: 0.14),
                  borderColor: colors.accent.withValues(alpha: 0.35),
                  child: Text(
                    '${_activeParameters.length}',
                    style: GoogleFonts.firaCode(
                      color: colors.accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Spacer(),
                NeuInteractive(
                  tooltip: 'Hide parameters',
                  borderRadius: 8,
                  depth: NeuDepth.subtle,
                  padding: const EdgeInsets.all(6),
                  onTap: () => setState(() => _paramsOpen = false),
                  child: Icon(Icons.close, size: 15, color: colors.textMuted),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              _injectValues
                  ? 'These values are written into the query as literals.'
                  : 'Fill these in to switch the query to literal values.',
              style: GoogleFonts.inter(
                color: colors.textMuted,
                fontSize: 11.5,
                height: 1.45,
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              itemCount: _activeParameters.length,
              itemBuilder: (context, index) =>
                  _buildParameterField(_activeParameters[index]),
            ),
          ),
        ],
      ),
    );
    /*
    return Container(
      color: colors.panelBg,
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Container(
            height: 56,
            padding: const EdgeInsets.only(left: 16, right: 8),
            decoration: BoxDecoration(
              color: colors.headerBg,
              border: Border(bottom: BorderSide(color: colors.border)),
            ),
            child: Row(
              children: [
                Icon(Icons.tune, size: 16, color: colors.accent),
                const SizedBox(width: 8),
                Text(
                  'Parameters',
                  style: GoogleFonts.outfit(
                    color: colors.textPrimary,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                const SizedBox(width: 8),
                Container(
                  padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 2),
                  decoration: BoxDecoration(
                    color: colors.accent.withValues(alpha: 0.15),
                    borderRadius: BorderRadius.circular(10),
                  ),
                  child: Text(
                    '${_activeParameters.length}',
                    style: GoogleFonts.firaCode(
                      color: colors.accent,
                      fontSize: 11,
                      fontWeight: FontWeight.w600,
                    ),
                  ),
                ),
                const Spacer(),
                IconButton(
                  tooltip: 'Hide parameters',
                  icon: Icon(Icons.close, size: 16, color: colors.textMuted),
                  splashRadius: 15,
                  onPressed: () => setState(() => _paramsOpen = false),
                ),
              ],
            ),
          ),
          Padding(
            padding: const EdgeInsets.fromLTRB(16, 12, 16, 4),
            child: Text(
              _injectValues
                  ? 'These values are written into the query as literals.'
                  : 'Fill these in to switch the query to literal values.',
              style: GoogleFonts.inter(
                color: colors.textMuted,
                fontSize: 11.5,
                height: 1.45,
              ),
            ),
          ),
          Expanded(
            child: ListView.builder(
              padding: const EdgeInsets.fromLTRB(16, 8, 16, 16),
              itemCount: _activeParameters.length,
              itemBuilder: (context, index) =>
                  _buildParameterField(_activeParameters[index]),
            ),
          ),
        ],
      ),
    );
    */
  }

  Widget _buildParameterField(ProgramParameter param) {
    final colors = AppColors.of(context);
    final ctrl = _paramControllers[param.name];

    // Gene - Dec, 4, 2026: Put parameter TextField inside a recessed NeuWell
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  '@${param.name}',
                  style: GoogleFonts.firaCode(
                    color: colors.syntaxParam,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: param.isFromEnclosingTask
                      ? colors.varBadgeBg
                      : (param.isParameter ? colors.paramBadgeBg : colors.varBadgeBg),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: param.isFromEnclosingTask
                        ? colors.accentSecondary
                        : (param.isParameter
                            ? colors.paramBadgeBorder
                            : colors.varBadgeBorder),
                  ),
                ),
                child: Text(
                  param.isFromEnclosingTask
                      ? 'FROM PARENT'
                      : (param.isParameter ? 'PARAM' : 'VAR'),
                  style: GoogleFonts.inter(
                    color: param.isFromEnclosingTask
                        ? colors.accentIcon
                        : (param.isParameter
                            ? colors.paramBadgeText
                            : colors.varBadgeText),
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            SqlGeneratorService.sqlTypeFor(param.type),
            style: GoogleFonts.firaCode(color: colors.textMuted, fontSize: 10),
          ),
          if (param.isFromEnclosingTask) ...[
            const SizedBox(height: 3),
            Text(
              param.sourceNote,
              style: GoogleFonts.inter(
                color: colors.textMuted,
                fontSize: 10,
                height: 1.35,
              ),
            ),
          ],
          const SizedBox(height: 6),
          NeuWell(
            borderRadius: 10,
            child: TextField(
              controller: ctrl,
              onChanged: (val) {
                param.currentValue = val;
                if (_injectValues) {
                  _generateSql();
                }
              },
              onSubmitted: (_) => _generateSqlShortcut(),
              style: GoogleFonts.firaCode(color: colors.textPrimary, fontSize: 12),
              decoration: InputDecoration(
                hintText: 'NULL',
                hintStyle: GoogleFonts.firaCode(color: colors.inputHint, fontSize: 12),
                filled: false,
                isDense: true,
                contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
                border: InputBorder.none,
                enabledBorder: InputBorder.none,
                focusedBorder: InputBorder.none,
              ),
            ),
          ),
        ],
      ),
    );
    /*
    return Padding(
      padding: const EdgeInsets.only(bottom: 14),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Row(
            children: [
              Flexible(
                child: Text(
                  '@${param.name}',
                  style: GoogleFonts.firaCode(
                    color: colors.syntaxParam,
                    fontSize: 12,
                    fontWeight: FontWeight.w600,
                  ),
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ),
              const SizedBox(width: 6),
              Container(
                padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 1),
                decoration: BoxDecoration(
                  color: param.isFromEnclosingTask
                      ? colors.varBadgeBg
                      : (param.isParameter ? colors.paramBadgeBg : colors.varBadgeBg),
                  borderRadius: BorderRadius.circular(4),
                  border: Border.all(
                    color: param.isFromEnclosingTask
                        ? colors.accentSecondary
                        : (param.isParameter
                            ? colors.paramBadgeBorder
                            : colors.varBadgeBorder),
                  ),
                ),
                child: Text(
                  param.isFromEnclosingTask
                      ? 'FROM PARENT'
                      : (param.isParameter ? 'PARAM' : 'VAR'),
                  style: GoogleFonts.inter(
                    color: param.isFromEnclosingTask
                        ? colors.accentIcon
                        : (param.isParameter
                            ? colors.paramBadgeText
                            : colors.varBadgeText),
                    fontSize: 9,
                    fontWeight: FontWeight.w700,
                  ),
                ),
              ),
            ],
          ),
          const SizedBox(height: 3),
          Text(
            SqlGeneratorService.sqlTypeFor(param.type),
            style: GoogleFonts.firaCode(color: colors.textMuted, fontSize: 10),
          ),
          // A value the parent task supplies per row is not the caller's to
          // fill in, so name its origin instead of leaving it looking blank.
          if (param.isFromEnclosingTask) ...[
            const SizedBox(height: 3),
            Text(
              param.sourceNote,
              style: GoogleFonts.inter(
                color: colors.textMuted,
                fontSize: 10,
                height: 1.35,
              ),
            ),
          ],
          const SizedBox(height: 6),
          TextField(
            controller: ctrl,
            onChanged: (val) {
              param.currentValue = val;
              if (_injectValues) {
                _generateSql();
              }
            },
            // The manual and the About sheet both tell the user Enter
            // re-synthesizes the query from here, so honour it.
            onSubmitted: (_) => _generateSqlShortcut(),
            style: GoogleFonts.firaCode(color: colors.textPrimary, fontSize: 12),
            decoration: InputDecoration(
              hintText: 'NULL',
              hintStyle: GoogleFonts.firaCode(color: colors.inputHint, fontSize: 12),
              filled: true,
              fillColor: colors.inputBg,
              isDense: true,
              contentPadding: const EdgeInsets.symmetric(horizontal: 10, vertical: 10),
              border: OutlineInputBorder(
                borderRadius: BorderRadius.circular(7),
                borderSide: BorderSide(color: colors.border),
              ),
              enabledBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(7),
                borderSide: BorderSide(color: colors.border),
              ),
              focusedBorder: OutlineInputBorder(
                borderRadius: BorderRadius.circular(7),
                borderSide: BorderSide(color: colors.inputFocusBorder),
              ),
            ),
          ),
        ],
      ),
    );
    */
  }
}

// -----------------------------------------------------------------------------
// Small shared pieces
// -----------------------------------------------------------------------------

class _HeaderButton extends StatelessWidget {
  final IconData icon;
  final Color? iconColor;
  final String? label;
  final String? tooltip;
  final VoidCallback? onTap;

  const _HeaderButton({
    required this.icon,
    this.iconColor,
    this.label,
    this.tooltip,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final enabled = onTap != null;

    // Gene - Dec, 4, 2026: Use NeuInteractive for tactile header action buttons
    return NeuInteractive(
      tooltip: tooltip,
      borderRadius: 10,
      depth: NeuDepth.subtle,
      padding: EdgeInsets.symmetric(horizontal: label == null ? 9 : 11, vertical: 7),
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            icon,
            size: 15,
            color: enabled ? (iconColor ?? colors.textSecondary) : colors.textMuted,
          ),
          if (label != null) ...[
            const SizedBox(width: 7),
            Text(
              label!,
              style: GoogleFonts.inter(
                color: enabled ? colors.textPrimary : colors.textMuted,
                fontSize: 12.5,
                fontWeight: FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
    /*
    final btn = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: label == null ? 8 : 11, vertical: 7),
        decoration: BoxDecoration(
          color: colors.cardBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(color: colors.border),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 15,
              color: enabled ? (iconColor ?? colors.textSecondary) : colors.textMuted,
            ),
            if (label != null) ...[
              const SizedBox(width: 7),
              Text(
                label!,
                style: GoogleFonts.inter(
                  color: enabled ? colors.textPrimary : colors.textMuted,
                  fontSize: 12.5,
                  fontWeight: FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ),
    );

    if (tooltip != null) {
      return Tooltip(message: tooltip!, child: btn);
    }
    return btn;
    */
  }
}

class _ToolbarButton extends StatelessWidget {
  final IconData icon;
  final String? label;
  final String? tooltip;
  final bool isActive;
  final VoidCallback? onTap;

  const _ToolbarButton({
    required this.icon,
    this.label,
    this.tooltip,
    this.isActive = false,
    this.onTap,
  });

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    final enabled = onTap != null;

    // Gene - Dec, 4, 2026: Use NeuInteractive for tactile output toolbar buttons
    return NeuInteractive(
      tooltip: tooltip,
      isActive: isActive,
      borderRadius: 10,
      depth: NeuDepth.subtle,
      activeColor: colors.accent.withValues(alpha: 0.14),
      activeBorderColor: colors.accent,
      padding: EdgeInsets.symmetric(horizontal: label == null ? 10 : 12, vertical: 7),
      onTap: onTap,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        crossAxisAlignment: CrossAxisAlignment.center,
        children: [
          Icon(
            icon,
            size: 15,
            color: enabled
                ? (isActive ? colors.accent : colors.textPrimary)
                : colors.textMuted,
          ),
          if (label != null) ...[
            const SizedBox(width: 7),
            Text(
              label!,
              style: GoogleFonts.inter(
                color: enabled
                    ? (isActive ? colors.accent : colors.textPrimary)
                    : colors.textMuted,
                fontSize: 12.5,
                fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
              ),
            ),
          ],
        ],
      ),
    );
    /*
    final btn = InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(8),
      child: Container(
        padding: EdgeInsets.symmetric(horizontal: label == null ? 10 : 12, vertical: 7),
        decoration: BoxDecoration(
          color: isActive ? colors.accent.withValues(alpha: 0.15) : colors.cardBg,
          borderRadius: BorderRadius.circular(8),
          border: Border.all(
            color: isActive ? colors.accent : colors.border,
          ),
        ),
        child: Row(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.center,
          children: [
            Icon(
              icon,
              size: 15,
              color: enabled
                  ? (isActive ? colors.accent : colors.textPrimary)
                  : colors.textMuted,
            ),
            if (label != null) ...[
              const SizedBox(width: 7),
              Text(
                label!,
                style: GoogleFonts.inter(
                  color: enabled
                      ? (isActive ? colors.accent : colors.textPrimary)
                      : colors.textMuted,
                  fontSize: 12.5,
                  fontWeight: isActive ? FontWeight.w600 : FontWeight.w500,
                ),
              ),
            ],
          ],
        ),
      ),
    );

    if (tooltip != null) {
      return Tooltip(message: tooltip!, child: btn);
    }
    return btn;
    */
  }
}

class _TreeAction extends StatelessWidget {
  final String label;
  final VoidCallback onTap;

  const _TreeAction({required this.label, required this.onTap});

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return InkWell(
      onTap: onTap,
      borderRadius: BorderRadius.circular(4),
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 5, vertical: 2),
        child: Text(
          label,
          style: GoogleFonts.inter(
            color: colors.accentIcon,
            fontSize: 10,
            fontWeight: FontWeight.w600,
          ),
        ),
      ),
    );
  }
}

class _StatPill extends StatelessWidget {
  final String label;
  final int value;
  final Color color;

  const _StatPill({required this.label, required this.value, required this.color});

  @override
  Widget build(BuildContext context) {
    // Gene - Dec, 4, 2026: Render stat pills inside soft recessed containers
    return NeuBox(
      kind: NeuSurfaceKind.recessed,
      depth: NeuDepth.subtle,
      borderRadius: 8,
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      color: color.withValues(alpha: 0.12),
      borderColor: color.withValues(alpha: 0.3),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$value',
            style: GoogleFonts.firaCode(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: GoogleFonts.inter(
              color: color.withValues(alpha: 0.85),
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
    /*
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 9, vertical: 4),
      decoration: BoxDecoration(
        color: color.withValues(alpha: 0.12),
        borderRadius: BorderRadius.circular(6),
        border: Border.all(color: color.withValues(alpha: 0.3)),
      ),
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          Text(
            '$value',
            style: GoogleFonts.firaCode(
              color: color,
              fontSize: 11.5,
              fontWeight: FontWeight.w600,
            ),
          ),
          const SizedBox(width: 4),
          Text(
            label,
            style: GoogleFonts.inter(
              color: color.withValues(alpha: 0.85),
              fontSize: 11,
            ),
          ),
        ],
      ),
    );
    */
  }
}

class _EmptyState extends StatelessWidget {
  final IconData icon;
  final String title;
  final String body;

  const _EmptyState({required this.icon, required this.title, required this.body});

  @override
  Widget build(BuildContext context) {
    final colors = AppColors.of(context);
    return Center(
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 340),
        child: Padding(
          padding: const EdgeInsets.all(28),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              // Gene - Dec, 4, 2026: Place empty-state icon inside a circular raised medallion
              NeuIconMedallion(
                icon: icon,
                size: 58,
                iconSize: 24,
                iconColor: colors.textMuted,
                isCircle: true,
              ),
              /*
              Icon(icon, size: 26, color: colors.textMuted),
              */
              const SizedBox(height: 16),
              Text(
                title,
                textAlign: TextAlign.center,
                style: GoogleFonts.outfit(
                  color: colors.textSecondary,
                  fontSize: 15,
                  fontWeight: FontWeight.w600,
                ),
              ),
              const SizedBox(height: 7),
              Text(
                body,
                textAlign: TextAlign.center,
                style: GoogleFonts.inter(
                  color: colors.textMuted,
                  fontSize: 12.5,
                  height: 1.5,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
