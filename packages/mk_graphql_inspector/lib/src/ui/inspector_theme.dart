import 'package:material_ui/material_ui.dart';

import '../model/inspected_call.dart';

/// How the inspector picks light or dark, and its accent colour.
enum InspectorThemeMode {
  /// Follow the host app's theme: its brightness, and its primary colour as
  /// the accent when that is readable on the inspector's surfaces. Falls back
  /// to the platform brightness when the app has no Material theme.
  app,

  /// Follow the platform's light or dark setting, with the default accent.
  system,

  /// Always light, with the default accent.
  light,

  /// Always dark, with the default accent.
  dark,
}

/// WCAG contrast ratio between two colours.
double contrastRatio(Color a, Color b) {
  final la = a.computeLuminance();
  final lb = b.computeLuminance();
  final hi = la > lb ? la : lb;
  final lo = la > lb ? lb : la;
  return (hi + 0.05) / (lo + 0.05);
}

/// Colours of the inspector UI: one graphite ramp, one accent and two
/// semantic colours. The inspector always uses its own look, whatever the
/// host app's theme, so a call reads the same in every app.
@immutable
class InspectorPalette extends ThemeExtension<InspectorPalette> {
  /// Creates a palette.
  const InspectorPalette({
    required this.brightness,
    required this.deep,
    required this.background,
    required this.surface,
    required this.raised,
    required this.text,
    required this.textSecondary,
    required this.textMuted,
    required this.accent,
    required this.positive,
    required this.negative,
  });

  /// Graphite on dark.
  static const dark = InspectorPalette(
    brightness: Brightness.dark,
    deep: Color(0xFF0F0F10),
    background: Color(0xFF141415),
    surface: Color(0xFF19191B),
    raised: Color(0xFF232325),
    text: Color(0xFFEDEDED),
    textSecondary: Color(0xFFA1A1A6),
    textMuted: Color(0xFF85858B),
    accent: Color(0xFF6CB4FF),
    positive: Color(0xFF4CC38A),
    negative: Color(0xFFE5484D),
  );

  /// Graphite on light.
  static const light = InspectorPalette(
    brightness: Brightness.light,
    deep: Color(0xFFF4F4F5),
    background: Color(0xFFFAFAFA),
    surface: Color(0xFFFFFFFF),
    raised: Color(0xFFF4F4F5),
    text: Color(0xFF171717),
    textSecondary: Color(0xFF525252),
    textMuted: Color(0xFF737373),
    accent: Color(0xFF0B63CE),
    positive: Color(0xFF16A34A),
    negative: Color(0xFFDC2626),
  );

  /// Light or dark.
  final Brightness brightness;

  /// Deepest surface, behind headers.
  final Color deep;

  /// Page background.
  final Color background;

  /// Cards and code blocks.
  final Color surface;

  /// Inputs, selected rows and other raised elements.
  final Color raised;

  /// Primary text.
  final Color text;

  /// Secondary text.
  final Color textSecondary;

  /// Meta text and icons.
  final Color textMuted;

  /// Selection, live calls and the one figure that matters.
  final Color accent;

  /// Successful calls.
  final Color positive;

  /// Failed calls.
  final Color negative;

  /// Hairline borders.
  Color get hairline => text.withValues(alpha: 0.08);

  /// The palette of the nearest inspector theme.
  static InspectorPalette of(BuildContext context) =>
      Theme.of(context).extension<InspectorPalette>() ??
      (Theme.of(context).brightness == Brightness.dark ? dark : light);

  /// Colour of the status dot of [s].
  Color status(InspectedStatus s) => switch (s) {
    InspectedStatus.ok => positive,
    InspectedStatus.graphqlError || InspectedStatus.transportError => negative,
    InspectedStatus.pending => accent,
    InspectedStatus.cancelled => textMuted,
  };

  @override
  InspectorPalette copyWith({Color? accent}) => InspectorPalette(
    brightness: brightness,
    deep: deep,
    background: background,
    surface: surface,
    raised: raised,
    text: text,
    textSecondary: textSecondary,
    textMuted: textMuted,
    accent: accent ?? this.accent,
    positive: positive,
    negative: negative,
  );

  @override
  InspectorPalette lerp(InspectorPalette? other, double t) =>
      t < 0.5 || other == null ? this : other;
}

/// Monospace style for figures, durations and code, with tabular digits.
TextStyle inspectorMono(
  BuildContext context, {
  double size = 12,
  double height = 16 / 12,
  Color? color,
  FontWeight weight = FontWeight.w400,
}) => TextStyle(
  fontFamily: 'Menlo',
  fontFamilyFallback: const ['SF Mono', 'Consolas', 'Roboto Mono', 'monospace'],
  fontSize: size,
  height: height,
  fontWeight: weight,
  color: color ?? InspectorPalette.of(context).textSecondary,
  fontFeatures: const [FontFeature.tabularFigures()],
  letterSpacing: 0,
);

/// The inspector's theme for [brightness].
///
/// [accent], usually the host app's primary colour, replaces the default
/// accent when it reaches a 3:1 contrast on the inspector's background, so
/// selections and live calls stay visible whatever the app's brand colour.
ThemeData inspectorTheme(Brightness brightness, {Color? accent}) {
  var p = brightness == Brightness.dark
      ? InspectorPalette.dark
      : InspectorPalette.light;
  if (accent != null && contrastRatio(accent, p.background) >= 3) {
    p = p.copyWith(accent: accent);
  }
  final scheme = ColorScheme(
    brightness: brightness,
    primary: p.accent,
    onPrimary: brightness == Brightness.dark ? p.deep : Colors.white,
    secondary: p.textSecondary,
    onSecondary: p.background,
    error: p.negative,
    onError: Colors.white,
    surface: p.background,
    onSurface: p.text,
    onSurfaceVariant: p.textSecondary,
    surfaceContainerLowest: p.deep,
    surfaceContainerLow: p.surface,
    surfaceContainer: p.surface,
    surfaceContainerHigh: p.raised,
    surfaceContainerHighest: p.raised,
    outline: p.textMuted,
    outlineVariant: p.hairline,
    inverseSurface: p.text,
    onInverseSurface: p.background,
  );
  TextStyle t(double size, double height, FontWeight w, Color c) => TextStyle(
    fontSize: size,
    height: height / size,
    fontWeight: w,
    color: c,
    letterSpacing: 0,
  );
  return ThemeData(
    useMaterial3: true,
    brightness: brightness,
    colorScheme: scheme,
    scaffoldBackgroundColor: p.background,
    canvasColor: p.background,
    dividerColor: p.hairline,
    splashFactory: NoSplash.splashFactory,
    highlightColor: p.text.withValues(alpha: 0.04),
    hoverColor: p.text.withValues(alpha: 0.04),
    focusColor: p.accent.withValues(alpha: 0.16),
    extensions: [p],
    textTheme: TextTheme(
      titleLarge: t(20, 28, FontWeight.w500, p.text),
      titleMedium: t(15, 22, FontWeight.w500, p.text),
      titleSmall: t(14, 20, FontWeight.w500, p.text),
      bodyLarge: t(15, 22, FontWeight.w400, p.text),
      bodyMedium: t(14, 20, FontWeight.w400, p.text),
      bodySmall: t(13, 20, FontWeight.w400, p.textSecondary),
      labelLarge: t(14, 20, FontWeight.w500, p.text),
      labelMedium: t(13, 18, FontWeight.w400, p.textSecondary),
      labelSmall: t(12, 16, FontWeight.w400, p.textMuted),
    ),
    iconTheme: IconThemeData(color: p.textSecondary, size: 18),
    appBarTheme: AppBarTheme(
      backgroundColor: p.background,
      foregroundColor: p.text,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      toolbarHeight: 56,
      titleTextStyle: t(17, 24, FontWeight.w500, p.text),
      iconTheme: IconThemeData(color: p.textSecondary, size: 20),
      actionsIconTheme: IconThemeData(color: p.textSecondary, size: 20),
      shape: Border(bottom: BorderSide(color: p.hairline)),
    ),
    tabBarTheme: TabBarThemeData(
      labelColor: p.text,
      unselectedLabelColor: p.textMuted,
      labelStyle: t(14, 20, FontWeight.w500, p.text),
      unselectedLabelStyle: t(14, 20, FontWeight.w400, p.textMuted),
      indicatorColor: p.accent,
      indicatorSize: TabBarIndicatorSize.label,
      dividerColor: p.hairline,
      overlayColor: WidgetStatePropertyAll(p.text.withValues(alpha: 0.04)),
      tabAlignment: TabAlignment.start,
    ),
    inputDecorationTheme: InputDecorationTheme(
      isDense: true,
      filled: true,
      fillColor: p.raised,
      hintStyle: t(14, 20, FontWeight.w400, p.textMuted),
      contentPadding: const EdgeInsets.symmetric(horizontal: 12, vertical: 10),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: p.hairline),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: p.hairline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(8),
        borderSide: BorderSide(color: p.accent),
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: p.text,
        textStyle: t(13, 18, FontWeight.w500, p.text),
        padding: const EdgeInsets.symmetric(horizontal: 12),
        minimumSize: const Size(0, 32),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      ),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: p.text,
      contentTextStyle: t(13, 18, FontWeight.w400, p.background),
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(8)),
      elevation: 0,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: p.text,
        borderRadius: BorderRadius.circular(6),
      ),
      textStyle: t(12, 16, FontWeight.w400, p.background),
      waitDuration: const Duration(milliseconds: 400),
    ),
  );
}
