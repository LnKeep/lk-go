import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';

/// The andon board: the app is one of the dark board objects of the
/// LineKeeper design system (site/DESIGN.md). Matte black panels divided
/// by white-alpha hairlines, LED-white numerals, and three lamps as the
/// only colour — run green, stop red, warn amber. Square cells, 2px
/// pushbuttons, 4px inputs; circles only as lamps and dots.
abstract final class AppColors {
  // Board surfaces (one tonal step apart, no shadows).
  static const Color background = Color(0xFF0E0F11); // board-black
  static const Color surface = Color(0xFF141517); // board-raised
  static const Color surfaceRaised = Color(0xFF1A1C1F); // board-inset
  static const Color relief = Color(0xFF232529); // unlit lamp / track
  static const Color screen = Color(0xFF121416); // screen glass

  // Hairlines: three weights of white-alpha.
  static const Color hairline = Color(0x1AFFFFFF); // 10%
  static const Color border = Color(0x33FFFFFF); // 20%
  static const Color hairline3 = Color(0x5CFFFFFF); // 36%

  // LED ink.
  static const Color textPrimary = Color(0xFFF2F2EE); // led-white
  static const Color textDim = Color(0xFFC9CBC6); // led-dim
  static const Color textSecondary = Color(0xFF8F928E); // led-muted

  // The three lamps. Green doubles as the one action colour.
  static const Color accent = Color(0xFF3BE37F); // run
  static const Color accentLit = Color(0xFF57EA92); // run-lit (pressed)
  static const Color accentEdge = Color(0xFF1F8A4C); // run-edge (rim)
  static const Color runInk = Color(0xFF052A14); // text on a green face
  static const Color green = accent;
  static const Color red = Color(0xFFFF5F52); // stop
  static const Color amber = Color(0xFFFFB648); // warn

  /// Text on any lit lamp fill (green, red, amber or white).
  static const Color onLamp = Color(0xFF0E0F11);

  /// A pushbutton with no state meaning: white face, like a plain
  /// industrial pushbutton (the former "blue" accent).
  static const Color neutral = Color(0xFFF2F2EE);

  /// Tinted washes for state strips and outlined pushbuttons.
  static const Color runWash = Color(0x1F3BE37F); // 12%
  static const Color stopWash = Color(0x1AFF5F52); // 10%
  static const Color warnWash = Color(0x1AFFB648); // 10%
}

/// Archivo carries hierarchy by width, JetBrains Mono is for anything a
/// PLC would show: tags, values, addresses, time codes.
abstract final class AppFonts {
  static const String body = 'Archivo'; // 100% width
  static const String title = 'Archivo Title'; // 106%: titles, values
  static const String wide = 'Archivo Wide'; // 112%: labels, headlines
  static const String display = 'Archivo Display'; // 125%: display only
  static const String mono = 'JetBrains Mono';
}

/// Tabular figures everywhere a value is shown, so digits never jump.
const List<FontFeature> tabularFigures = [FontFeature.tabularFigures()];

/// Named text styles from the design system, for inline use.
abstract final class AppText {
  /// Board label: the row label of the andon. Tracked caps, muted.
  static const TextStyle label = TextStyle(
    fontFamily: AppFonts.wide,
    fontSize: 12,
    fontWeight: FontWeight.w600,
    letterSpacing: 1.44,
    color: AppColors.textSecondary,
    height: 1.4,
  );

  static const TextStyle labelSmall = TextStyle(
    fontFamily: AppFonts.wide,
    fontSize: 11,
    fontWeight: FontWeight.w600,
    letterSpacing: 1.32,
    color: AppColors.textSecondary,
    height: 1.4,
  );

  /// Sheet and section heading: wide, bold, LED-white.
  static const TextStyle heading = TextStyle(
    fontFamily: AppFonts.wide,
    fontSize: 18,
    fontWeight: FontWeight.w700,
    letterSpacing: -0.2,
    color: AppColors.textPrimary,
    fontFeatures: tabularFigures,
  );

  /// Pushbutton text.
  static const TextStyle pushbutton = TextStyle(
    fontFamily: AppFonts.title,
    fontSize: 14.5,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.58,
    height: 1.25,
  );

  static const TextStyle pushbuttonSmall = TextStyle(
    fontFamily: AppFonts.title,
    fontSize: 13,
    fontWeight: FontWeight.w700,
    letterSpacing: 0.52,
    height: 1.25,
  );

  /// A state word (RUNNING / STOPPED / NO LINK): heavy, plain width.
  static const TextStyle status = TextStyle(
    fontFamily: AppFonts.body,
    fontWeight: FontWeight.w800,
    letterSpacing: 0.4,
    fontFeatures: tabularFigures,
  );

  /// Screen values: mono, tabular.
  static const TextStyle value = TextStyle(
    fontFamily: AppFonts.mono,
    fontWeight: FontWeight.w700,
    color: AppColors.textPrimary,
    fontFeatures: tabularFigures,
  );

  /// Tags, addresses, time codes, chips.
  static const TextStyle mono = TextStyle(
    fontFamily: AppFonts.mono,
    fontSize: 12.5,
    fontWeight: FontWeight.w400,
    color: AppColors.textDim,
    height: 1.45,
    fontFeatures: tabularFigures,
  );
}

ThemeData buildAppTheme() {
  const scheme = ColorScheme.dark(
    primary: AppColors.accent,
    onPrimary: AppColors.runInk,
    primaryContainer: AppColors.surfaceRaised,
    onPrimaryContainer: AppColors.textPrimary,
    secondary: AppColors.amber,
    onSecondary: AppColors.onLamp,
    secondaryContainer: AppColors.surfaceRaised,
    onSecondaryContainer: AppColors.textPrimary,
    tertiary: AppColors.textPrimary,
    onTertiary: AppColors.background,
    error: AppColors.red,
    onError: AppColors.onLamp,
    errorContainer: AppColors.stopWash,
    onErrorContainer: AppColors.red,
    surface: AppColors.background,
    onSurface: AppColors.textPrimary,
    onSurfaceVariant: AppColors.textSecondary,
    surfaceContainerLowest: AppColors.background,
    surfaceContainerLow: AppColors.surface,
    surfaceContainer: AppColors.surface,
    surfaceContainerHigh: AppColors.surfaceRaised,
    surfaceContainerHighest: AppColors.relief,
    surfaceTint: Colors.transparent,
    outline: AppColors.border,
    outlineVariant: AppColors.hairline,
    inverseSurface: AppColors.textPrimary,
    onInverseSurface: AppColors.background,
    inversePrimary: AppColors.accentEdge,
  );

  final cupertino =
      defaultTargetPlatform == TargetPlatform.iOS ||
      defaultTargetPlatform == TargetPlatform.macOS;

  final base = ThemeData(
    useMaterial3: true,
    colorScheme: scheme,
    fontFamily: AppFonts.body,
    scaffoldBackgroundColor: AppColors.background,
    // Native feel on Apple platforms: no ink ripples, iOS overscroll.
    splashFactory: cupertino ? NoSplash.splashFactory : null,
  );

  final text = _textTheme(base.textTheme);

  const square = RoundedRectangleBorder(borderRadius: BorderRadius.zero);
  const pushbuttonShape = RoundedRectangleBorder(
    borderRadius: BorderRadius.all(Radius.circular(2)),
  );
  const controlRadius = BorderRadius.all(Radius.circular(4));

  return base.copyWith(
    textTheme: text,
    primaryTextTheme: text,
    iconTheme: const IconThemeData(color: AppColors.textDim),
    primaryIconTheme: const IconThemeData(color: AppColors.textDim),
    dividerColor: AppColors.border,
    splashColor: const Color(0x14FFFFFF),
    highlightColor: const Color(0x0AFFFFFF),
    hoverColor: const Color(0x0AFFFFFF),
    focusColor: const Color(0x14FFFFFF),
    canvasColor: AppColors.background,
    dialogTheme: DialogThemeData(
      backgroundColor: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: const RoundedRectangleBorder(
        borderRadius: BorderRadius.zero,
        side: BorderSide(color: AppColors.border),
      ),
      titleTextStyle: text.titleLarge,
      contentTextStyle: text.bodyMedium!.copyWith(color: AppColors.textDim),
    ),
    appBarTheme: AppBarTheme(
      backgroundColor: AppColors.background,
      foregroundColor: AppColors.textPrimary,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: false,
      shape: const Border(bottom: BorderSide(color: AppColors.border)),
      titleTextStyle: text.titleLarge!.copyWith(fontSize: 17),
      iconTheme: const IconThemeData(color: AppColors.textDim),
      actionsIconTheme: const IconThemeData(color: AppColors.textDim),
    ),
    cardTheme: const CardThemeData(
      color: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      margin: EdgeInsets.zero,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.zero,
        side: BorderSide(color: AppColors.border),
      ),
    ),
    dividerTheme: const DividerThemeData(
      color: AppColors.border,
      thickness: 1,
      space: 1,
    ),
    listTileTheme: ListTileThemeData(
      iconColor: AppColors.textDim,
      textColor: AppColors.textPrimary,
      subtitleTextStyle: text.bodySmall!.copyWith(
        color: AppColors.textSecondary,
      ),
      shape: square,
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: AppColors.surfaceRaised,
      border: const OutlineInputBorder(
        borderRadius: controlRadius,
        borderSide: BorderSide(color: AppColors.border),
      ),
      enabledBorder: const OutlineInputBorder(
        borderRadius: controlRadius,
        borderSide: BorderSide(color: AppColors.border),
      ),
      focusedBorder: const OutlineInputBorder(
        borderRadius: controlRadius,
        borderSide: BorderSide(color: AppColors.accent, width: 1.5),
      ),
      errorBorder: const OutlineInputBorder(
        borderRadius: controlRadius,
        borderSide: BorderSide(color: AppColors.red),
      ),
      focusedErrorBorder: const OutlineInputBorder(
        borderRadius: controlRadius,
        borderSide: BorderSide(color: AppColors.red, width: 1.5),
      ),
      labelStyle: const TextStyle(color: AppColors.textSecondary),
      floatingLabelStyle: AppText.labelSmall,
      helperStyle: const TextStyle(color: AppColors.textSecondary),
      hintStyle: const TextStyle(color: AppColors.textSecondary),
      prefixStyle: AppText.mono,
      suffixStyle: AppText.mono,
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        shape: pushbuttonShape,
        elevation: 0,
        textStyle: AppText.pushbutton,
      ),
    ),
    outlinedButtonTheme: OutlinedButtonThemeData(
      style: OutlinedButton.styleFrom(
        minimumSize: const Size(48, 48),
        padding: const EdgeInsets.symmetric(horizontal: 20, vertical: 10),
        backgroundColor: AppColors.surface,
        foregroundColor: AppColors.textPrimary,
        side: const BorderSide(color: AppColors.hairline3),
        shape: pushbuttonShape,
        textStyle: AppText.pushbutton,
      ),
    ),
    textButtonTheme: TextButtonThemeData(
      style: TextButton.styleFrom(
        foregroundColor: AppColors.accent,
        shape: pushbuttonShape,
        textStyle: AppText.pushbuttonSmall,
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(
        foregroundColor: AppColors.textDim,
        shape: pushbuttonShape,
      ),
    ),
    floatingActionButtonTheme: const FloatingActionButtonThemeData(
      backgroundColor: AppColors.accent,
      foregroundColor: AppColors.runInk,
      elevation: 0,
      focusElevation: 0,
      hoverElevation: 0,
      highlightElevation: 0,
      shape: pushbuttonShape,
      extendedTextStyle: AppText.pushbutton,
    ),
    segmentedButtonTheme: SegmentedButtonThemeData(
      style: SegmentedButton.styleFrom(
        backgroundColor: AppColors.background,
        foregroundColor: AppColors.textDim,
        selectedBackgroundColor: AppColors.textPrimary,
        selectedForegroundColor: AppColors.background,
        side: const BorderSide(color: AppColors.border),
        shape: square,
        textStyle: const TextStyle(
          fontFamily: AppFonts.wide,
          fontSize: 12.5,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.5,
        ),
      ),
    ),
    chipTheme: ChipThemeData(
      backgroundColor: AppColors.background,
      selectedColor: AppColors.textPrimary,
      disabledColor: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      side: const BorderSide(color: AppColors.border),
      shape: square,
      showCheckmark: false,
      checkmarkColor: AppColors.background,
      labelStyle: const TextStyle(
        fontFamily: AppFonts.wide,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.5,
        color: AppColors.textDim,
      ),
      secondaryLabelStyle: const TextStyle(
        fontFamily: AppFonts.wide,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.5,
        color: AppColors.background,
      ),
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
      labelPadding: EdgeInsets.zero,
    ),
    navigationBarTheme: NavigationBarThemeData(
      backgroundColor: AppColors.background,
      surfaceTintColor: Colors.transparent,
      indicatorColor: AppColors.runWash,
      indicatorShape: square,
      elevation: 0,
      labelTextStyle: WidgetStateProperty.resolveWith(
        (states) => TextStyle(
          fontFamily: AppFonts.wide,
          fontSize: 11,
          fontWeight: FontWeight.w600,
          letterSpacing: 0.55,
          color: states.contains(WidgetState.selected)
              ? AppColors.textPrimary
              : AppColors.textSecondary,
        ),
      ),
      iconTheme: WidgetStateProperty.resolveWith(
        (states) => IconThemeData(
          color: states.contains(WidgetState.selected)
              ? AppColors.accent
              : AppColors.textSecondary,
        ),
      ),
    ),
    tabBarTheme: TabBarThemeData(
      indicatorColor: AppColors.accent,
      indicatorSize: TabBarIndicatorSize.tab,
      dividerColor: AppColors.border,
      labelColor: AppColors.textPrimary,
      unselectedLabelColor: AppColors.textSecondary,
      labelStyle: const TextStyle(
        fontFamily: AppFonts.wide,
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.75,
      ),
      unselectedLabelStyle: const TextStyle(
        fontFamily: AppFonts.wide,
        fontSize: 12.5,
        fontWeight: FontWeight.w600,
        letterSpacing: 0.75,
      ),
      overlayColor: WidgetStateProperty.all(const Color(0x0AFFFFFF)),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: AppColors.surface,
      modalBackgroundColor: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      modalElevation: 0,
      shape: Border(top: BorderSide(color: AppColors.border)),
      modalBarrierColor: Color(0xB308090A),
      dragHandleColor: AppColors.hairline3,
      dragHandleSize: Size(36, 2),
    ),
    snackBarTheme: const SnackBarThemeData(
      backgroundColor: AppColors.surfaceRaised,
      contentTextStyle: TextStyle(
        color: AppColors.textPrimary,
        fontFamily: AppFonts.body,
      ),
      actionTextColor: AppColors.accent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.zero,
        side: BorderSide(color: AppColors.hairline3),
      ),
      behavior: SnackBarBehavior.floating,
    ),
    popupMenuTheme: const PopupMenuThemeData(
      color: AppColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.zero,
        side: BorderSide(color: AppColors.border),
      ),
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? AppColors.runInk
            : AppColors.textDim,
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? AppColors.accent
            : AppColors.relief,
      ),
      trackOutlineColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? AppColors.accentEdge
            : AppColors.hairline3,
      ),
    ),
    checkboxTheme: CheckboxThemeData(
      shape: const RoundedRectangleBorder(borderRadius: BorderRadius.zero),
      side: const BorderSide(color: AppColors.hairline3),
      fillColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? AppColors.accent
            : Colors.transparent,
      ),
      checkColor: WidgetStateProperty.all(AppColors.runInk),
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (states) => states.contains(WidgetState.selected)
            ? AppColors.accent
            : AppColors.hairline3,
      ),
    ),
    sliderTheme: const SliderThemeData(
      activeTrackColor: AppColors.accent,
      inactiveTrackColor: AppColors.relief,
      thumbColor: AppColors.accent,
      overlayColor: AppColors.runWash,
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: AppColors.accent,
      linearTrackColor: AppColors.relief,
      circularTrackColor: Colors.transparent,
      linearMinHeight: 2,
    ),
    badgeTheme: const BadgeThemeData(
      backgroundColor: AppColors.red,
      textColor: AppColors.onLamp,
      textStyle: TextStyle(
        fontFamily: AppFonts.mono,
        fontSize: 10,
        fontWeight: FontWeight.w700,
      ),
    ),
    tooltipTheme: TooltipThemeData(
      decoration: const BoxDecoration(
        color: AppColors.surfaceRaised,
        border: Border.fromBorderSide(BorderSide(color: AppColors.border)),
      ),
      textStyle: text.bodySmall!.copyWith(color: AppColors.textPrimary),
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: AppColors.accent,
      selectionColor: Color(0x4D3BE37F),
      selectionHandleColor: AppColors.accent,
    ),
    scrollbarTheme: ScrollbarThemeData(
      thumbColor: WidgetStateProperty.all(AppColors.relief),
      radius: Radius.zero,
    ),
  );
}

/// One family doing everything by width: wide for headlines and labels,
/// plain for body, tabular numerals throughout.
TextTheme _textTheme(TextTheme base) {
  TextStyle t(
    TextStyle? s, {
    String family = AppFonts.body,
    FontWeight? weight,
    double? spacing,
    Color color = AppColors.textPrimary,
  }) => (s ?? const TextStyle()).copyWith(
    fontFamily: family,
    fontWeight: weight,
    letterSpacing: spacing,
    color: color,
    fontFeatures: tabularFigures,
  );
  return TextTheme(
    displayLarge: t(
      base.displayLarge,
      family: AppFonts.display,
      weight: FontWeight.w800,
      spacing: -0.3,
    ),
    displayMedium: t(
      base.displayMedium,
      family: AppFonts.display,
      weight: FontWeight.w800,
      spacing: -0.2,
    ),
    displaySmall: t(
      base.displaySmall,
      family: AppFonts.wide,
      weight: FontWeight.w700,
      spacing: -0.4,
    ),
    headlineLarge: t(
      base.headlineLarge,
      family: AppFonts.wide,
      weight: FontWeight.w700,
      spacing: -0.4,
    ),
    headlineMedium: t(
      base.headlineMedium,
      family: AppFonts.wide,
      weight: FontWeight.w700,
      spacing: -0.3,
    ),
    headlineSmall: t(
      base.headlineSmall,
      family: AppFonts.wide,
      weight: FontWeight.w700,
      spacing: -0.2,
    ),
    titleLarge: t(
      base.titleLarge,
      family: AppFonts.wide,
      weight: FontWeight.w700,
      spacing: -0.2,
    ),
    titleMedium: t(
      base.titleMedium,
      family: AppFonts.title,
      weight: FontWeight.w600,
      spacing: 0,
    ),
    titleSmall: t(
      base.titleSmall,
      family: AppFonts.title,
      weight: FontWeight.w600,
      spacing: 0,
    ),
    bodyLarge: t(base.bodyLarge, spacing: 0),
    bodyMedium: t(base.bodyMedium, spacing: 0),
    bodySmall: t(base.bodySmall, spacing: 0, color: AppColors.textDim),
    labelLarge: t(
      base.labelLarge,
      family: AppFonts.title,
      weight: FontWeight.w700,
      spacing: 0.5,
    ),
    labelMedium: t(
      base.labelMedium,
      family: AppFonts.wide,
      weight: FontWeight.w600,
      spacing: 0.6,
    ),
    labelSmall: t(
      base.labelSmall,
      family: AppFonts.wide,
      weight: FontWeight.w600,
      spacing: 0.6,
    ),
  );
}
