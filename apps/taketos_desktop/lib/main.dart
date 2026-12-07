import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;
import 'package:path_provider/path_provider.dart';

import 'browser.dart';
import 'local_store.dart';
import 'transfer_history.dart';
import 'workspace.dart';

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  final local = Platform.environment['LOCALAPPDATA'];
  final data = local == null || local.isEmpty
      ? (await getApplicationSupportDirectory()).path
      : p.join(local, 'com.taketos', 'TakeTOS');
  runApp(
    TakeTosApp(
      browser: BrowserController(WindowsWorkspaceStore()),
      history: TransferHistory(p.join(data, 'transfers.sqlite3')),
      useTray: Platform.isWindows,
    ),
  );
}

class TakeTosApp extends StatefulWidget {
  const TakeTosApp({
    super.key,
    required this.browser,
    this.history,
    this.useTray = false,
  });

  final BrowserController browser;
  final TransferHistory? history;
  final bool useTray;

  @override
  State<TakeTosApp> createState() => _TakeTosAppState();
}

class _TakeTosAppState extends State<TakeTosApp> {
  @override
  void initState() {
    super.initState();
    if (widget.browser.restoring) widget.browser.restore();
  }

  @override
  void dispose() {
    widget.browser.dispose();
    widget.history?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'TakeTOS',
    debugShowCheckedModeBanner: false,
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    home: WorkspaceScreen(
      browser: widget.browser,
      history: widget.history,
      useTray: widget.useTray,
    ),
  );
}

ThemeData _theme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final colors =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff176464),
        brightness: brightness,
      ).copyWith(
        surface: Color(dark ? 0xff1c2225 : 0xffffffff),
        onSurface: Color(dark ? 0xffe8edee : 0xff1e2b30),
        onSurfaceVariant: Color(dark ? 0xffaebbbf : 0xff526369),
        surfaceContainerLow: Color(dark ? 0xff242c2f : 0xfff6f8f8),
        surfaceContainer: Color(dark ? 0xff20292c : 0xffeff4f4),
        surfaceContainerHigh: Color(dark ? 0xff344044 : 0xffe8eeee),
        outline: Color(dark ? 0xff68777b : 0xff819195),
        outlineVariant: Color(dark ? 0xff384449 : 0xffdce5e6),
        primary: Color(dark ? 0xff92d6d0 : 0xff176464),
        onPrimary: Color(dark ? 0xff0d3031 : 0xffffffff),
        primaryContainer: Color(dark ? 0xff293f41 : 0xffe2efee),
        onPrimaryContainer: Color(dark ? 0xffc3eeea : 0xff214d4f),
      );
  final outline = OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: BorderSide(color: colors.outlineVariant),
  );
  final buttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.circular(8),
  );
  final theme = ThemeData(
    colorScheme: colors,
    useMaterial3: true,
    fontFamily: 'MiSans',
    fontFamilyFallback: const ['Microsoft YaHei UI', 'Segoe UI'],
    visualDensity: VisualDensity.compact,
    scaffoldBackgroundColor: colors.surfaceContainer,
    dividerTheme: DividerThemeData(
      color: colors.outlineVariant,
      thickness: 1,
      space: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: colors.surface,
      border: outline,
      enabledBorder: outline,
      focusedBorder: outline.copyWith(
        borderSide: BorderSide(color: colors.primary),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 13, vertical: 8),
        shape: buttonShape,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(0, 36),
        padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
        foregroundColor: colors.onSurface,
        side: BorderSide(color: colors.outlineVariant),
        shape: buttonShape,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        minimumSize: const Size(0, 32),
        shape: buttonShape,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        minimumSize: const Size(32, 32),
        padding: const EdgeInsets.all(7),
        shape: buttonShape,
        tapTargetSize: MaterialTapTargetSize.shrinkWrap,
      ),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: colors.surface,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(15)),
      titleTextStyle: TextStyle(
        fontFamily: 'MiSans',
        color: colors.onSurface,
        fontSize: 19,
        fontWeight: FontWeight.w600,
      ),
    ),
    tooltipTheme: const TooltipThemeData(
      waitDuration: Duration(milliseconds: 400),
    ),
  );
  return theme.copyWith(
    textTheme: theme.textTheme.copyWith(
      bodyLarge: theme.textTheme.bodyLarge?.copyWith(letterSpacing: 0),
      bodyMedium: theme.textTheme.bodyMedium?.copyWith(
        fontSize: 13,
        letterSpacing: 0,
        height: 1.45,
      ),
      bodySmall: theme.textTheme.bodySmall?.copyWith(
        fontSize: 12,
        letterSpacing: 0,
        height: 1.4,
      ),
      labelLarge: theme.textTheme.labelLarge?.copyWith(
        fontSize: 13,
        letterSpacing: 0,
      ),
      labelMedium: theme.textTheme.labelMedium?.copyWith(letterSpacing: 0),
      labelSmall: theme.textTheme.labelSmall?.copyWith(letterSpacing: 0),
    ),
  );
}
