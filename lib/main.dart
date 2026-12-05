import 'package:flutter/material.dart';
import 'package:google_fonts/google_fonts.dart';
import 'services/update/update_controller.dart';
// Gene - Dec, 4, 2026: Pull light and dark theme surfaces from AppColors
import 'theme/app_theme.dart';
import 'views/main_view.dart';
import 'widgets/update_gate.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const UniPaasConverterApp());
}

class UniPaasConverterApp extends StatefulWidget {
  const UniPaasConverterApp({super.key});

  @override
  State<UniPaasConverterApp> createState() => _UniPaasConverterAppState();
}

class _UniPaasConverterAppState extends State<UniPaasConverterApp> {
  ThemeMode _themeMode = ThemeMode.dark;
  final UpdateController _updateController = UpdateController();

  @override
  void dispose() {
    _updateController.dispose();
    super.dispose();
  }

  void _toggleTheme() {
    setState(() {
      _themeMode = _themeMode == ThemeMode.dark ? ThemeMode.light : ThemeMode.dark;
    });
  }

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      // Gene - Dec, 5, 2026: rename app title to QueryBridge
      // title: 'MagicSoftSQL',
      title: 'QueryBridge',
      debugShowCheckedModeBanner: false,
      themeMode: _themeMode,
      // Gene - Dec, 4, 2026: Wire MaterialApp ThemeData to neumorphic AppColors tokens
      theme: _buildTheme(AppColors.light),
      darkTheme: _buildTheme(AppColors.dark),
      /*
      theme: ThemeData(
        brightness: Brightness.light,
        scaffoldBackgroundColor: const Color(0xFFF2EDE3),
        primaryColor: const Color(0xFFB4402C),
        colorScheme: const ColorScheme.light(
          primary: Color(0xFFB4402C),
          secondary: Color(0xFF8E3122),
          surface: Color(0xFFFAF7F0),
        ),
        textTheme: GoogleFonts.interTextTheme(ThemeData.light().textTheme),
        snackBarTheme: SnackBarThemeData(
          backgroundColor: const Color(0xFF2B2B2E),
          contentTextStyle: GoogleFonts.inter(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
          behavior: SnackBarBehavior.floating,
        ),
        useMaterial3: true,
      ),
      darkTheme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: const Color(0xFF0B0F19),
        primaryColor: const Color(0xFF06B6D4),
        colorScheme: const ColorScheme.dark(
          primary: Color(0xFF06B6D4),
          secondary: Color(0xFF3B82F6),
          surface: Color(0xFF111827),
        ),
        textTheme: GoogleFonts.interTextTheme(ThemeData.dark().textTheme),
        snackBarTheme: SnackBarThemeData(
          backgroundColor: const Color(0xFF1E293B),
          contentTextStyle: GoogleFonts.inter(
            color: Colors.white,
            fontSize: 13,
            fontWeight: FontWeight.w500,
          ),
          behavior: SnackBarBehavior.floating,
        ),
        useMaterial3: true,
      ),
      */
      // MainView is the app's stable root (never pushReplaced), so the gate
      // mounts exactly once and sits below the MaterialApp Navigator.
      home: UpdateGate(
        controller: _updateController,
        child: MainView(
          onToggleTheme: _toggleTheme,
          updateController: _updateController,
        ),
      ),
    );
  }

  // Gene - Dec, 4, 2026: Shared ThemeData builder for neumorphic light and dark surfaces
  ThemeData _buildTheme(AppColors colors) {
    final baseTheme = colors.isDark ? ThemeData.dark() : ThemeData.light();
    final scheme = colors.isDark
        ? ColorScheme.dark(
            primary: colors.accent,
            secondary: colors.accentSecondary,
            surface: colors.neuSurface,
          )
        : ColorScheme.light(
            primary: colors.accent,
            secondary: colors.accentSecondary,
            surface: colors.neuSurface,
          );

    return ThemeData(
      brightness: colors.brightness,
      scaffoldBackgroundColor: colors.scaffoldBg,
      primaryColor: colors.accent,
      colorScheme: scheme,
      textTheme: GoogleFonts.interTextTheme(baseTheme.textTheme),
      scrollbarTheme: ScrollbarThemeData(
        radius: const Radius.circular(8),
        thickness: const WidgetStatePropertyAll(7),
        thumbColor: WidgetStateProperty.resolveWith((states) {
          final hovered = states.contains(WidgetState.hovered) ||
              states.contains(WidgetState.dragged);
          return colors.textMuted.withValues(alpha: hovered ? 0.55 : 0.3);
        }),
      ),
      snackBarTheme: SnackBarThemeData(
        backgroundColor: colors.snackbarBg,
        contentTextStyle: GoogleFonts.inter(
          color: colors.snackbarText,
          fontSize: 13,
          fontWeight: FontWeight.w500,
        ),
        shape: RoundedRectangleBorder(
          borderRadius: BorderRadius.circular(12),
          side: BorderSide(color: colors.neuRim),
        ),
        behavior: SnackBarBehavior.floating,
      ),
      useMaterial3: true,
    );
  }
}
