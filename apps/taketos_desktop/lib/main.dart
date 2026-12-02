import 'package:flutter/material.dart';

import 'browser.dart';
import 'local_store.dart';
import 'workspace.dart';

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(TakeTosApp(browser: BrowserController(WindowsWorkspaceStore())));
}

class TakeTosApp extends StatefulWidget {
  const TakeTosApp({super.key, required this.browser});
  final BrowserController browser;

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
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'TakeTOS',
    debugShowCheckedModeBanner: false,
    theme: _theme(Brightness.light),
    darkTheme: _theme(Brightness.dark),
    home: WorkspaceScreen(browser: widget.browser),
  );
}

ThemeData _theme(Brightness brightness) {
  final dark = brightness == Brightness.dark;
  final colors =
      ColorScheme.fromSeed(
        seedColor: const Color(0xff237d6d),
        brightness: brightness,
      ).copyWith(
        surface: Color(dark ? 0xff1a1d1f : 0xfffcfcfb),
        onSurface: Color(dark ? 0xffedefed : 0xff242927),
        onSurfaceVariant: Color(dark ? 0xffa4aeaa : 0xff56615d),
        surfaceContainerLow: Color(dark ? 0xff202426 : 0xfff4f5f3),
        surfaceContainer: Color(dark ? 0xff252a2c : 0xffeff1ee),
        surfaceContainerHigh: Color(dark ? 0xff2e3437 : 0xffe8ece8),
        outlineVariant: Color(dark ? 0xff363d3f : 0xffe2e6e2),
        primary: Color(dark ? 0xff8bdbca : 0xff246d5e),
        onPrimary: Color(dark ? 0xff092b24 : 0xffffffff),
        primaryContainer: Color(dark ? 0xff20433b : 0xffdcefe9),
        onPrimaryContainer: Color(dark ? 0xffbceee1 : 0xff174b40),
      );
  final border = OutlineInputBorder(
    borderRadius: BorderRadius.circular(8),
    borderSide: BorderSide(color: colors.outlineVariant),
  );
  return ThemeData(
    colorScheme: colors,
    useMaterial3: true,
    fontFamily: 'Segoe UI',
    dividerTheme: DividerThemeData(
      color: colors.outlineVariant,
      thickness: 1,
      space: 1,
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: colors.surface,
      border: border,
      enabledBorder: border,
      focusedBorder: border.copyWith(
        borderSide: BorderSide(color: colors.primary),
      ),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 11),
    ),
    tooltipTheme: const TooltipThemeData(
      waitDuration: Duration(milliseconds: 450),
    ),
  );
}
