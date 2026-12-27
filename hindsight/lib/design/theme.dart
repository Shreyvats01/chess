import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// Dark marks on the light bars of the phone, and the other way round.
SystemUiOverlayStyle systemBars() => (HColors.isDark ? SystemUiOverlayStyle.light : SystemUiOverlayStyle.dark).copyWith(
  statusBarColor: Colors.transparent,
  systemNavigationBarColor: HColors.surface,
  systemNavigationBarDividerColor: HColors.surface,
  systemNavigationBarIconBrightness: HColors.isDark ? Brightness.light : Brightness.dark,
);

/// The app theme. Material widgets are restyled to the design tokens so
/// any that remain (dialogs, switches, sliders, text fields) match.
ThemeData buildTheme() {
  final scheme = ColorScheme(
    brightness: HColors.palette.brightness,
    primary: HColors.primary,
    onPrimary: HColors.onPrimary,
    secondary: HColors.accent,
    onSecondary: HColors.onPrimary,
    secondaryContainer: HColors.accentSoft,
    onSecondaryContainer: HColors.accent,
    error: HColors.danger,
    onError: HColors.bg,
    surface: HColors.bg,
    onSurface: HColors.text,
    onSurfaceVariant: HColors.textSecondary,
    surfaceContainerLowest: HColors.surface,
    surfaceContainerLow: HColors.surface,
    surfaceContainer: HColors.surface,
    surfaceContainerHigh: HColors.raised,
    surfaceContainerHighest: HColors.overlay,
    outline: HColors.hairlineStrong,
    outlineVariant: HColors.hairline,
    inverseSurface: HColors.text,
    onInverseSurface: HColors.bg,
  );

  final base = ThemeData(
    colorScheme: scheme,
    brightness: HColors.palette.brightness,
    useMaterial3: true,
    fontFamily: HType.family,
    splashFactory: InkSparkle.splashFactory,
  );

  final text = base.textTheme
      .copyWith(
        displayLarge: HType.display,
        headlineMedium: HType.title1,
        titleLarge: HType.title2,
        titleMedium: HType.headline,
        bodyLarge: HType.body,
        bodyMedium: HType.body,
        bodySmall: HType.caption,
        labelLarge: HType.headline.copyWith(fontSize: 15),
        labelMedium: HType.callout,
        labelSmall: HType.caption,
      )
      .apply(fontFamily: HType.family, bodyColor: HColors.text, displayColor: HColors.text);

  final pressed = WidgetStatePropertyAll(HColors.press);

  return base.copyWith(
    scaffoldBackgroundColor: HColors.bg,
    canvasColor: HColors.bg,
    textTheme: text,
    iconTheme: IconThemeData(color: HColors.textSecondary, size: 22),
    dividerTheme: DividerThemeData(color: HColors.hairline, space: 1, thickness: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: HColors.bg,
      surfaceTintColor: Colors.transparent,
      foregroundColor: HColors.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
      systemOverlayStyle: systemBars(),
      titleTextStyle: HType.headline,
      iconTheme: IconThemeData(color: HColors.text, size: 22),
    ),
    bottomSheetTheme: BottomSheetThemeData(
      backgroundColor: HColors.isDark ? HColors.raised : HColors.bg,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: HColors.isDark ? HColors.raised : HColors.bg,
      modalBarrierColor: const Color(0x80060D0A),
      elevation: 0,
      showDragHandle: false,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(HRadius.sheet))),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: HColors.isDark ? HColors.raised : HColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.sheet)),
      titleTextStyle: HType.title2,
      contentTextStyle: HType.body.copyWith(color: HColors.textSecondary),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: HColors.isDark ? HColors.overlay : HColors.text,
      contentTextStyle: HType.callout.copyWith(color: HColors.isDark ? HColors.text : HColors.bg),
      actionTextColor: HColors.isDark ? HColors.accent : const Color(0xFFA9DCC6),
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.button)),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        foregroundColor: WidgetStatePropertyAll(HColors.accent),
        overlayColor: pressed,
        textStyle: WidgetStatePropertyAll(HType.callout.copyWith(fontWeight: FontWeight.w600)),
        shape: WidgetStatePropertyAll(RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.button))),
      ),
    ),
    filledButtonTheme: FilledButtonThemeData(
      style: FilledButton.styleFrom(
        backgroundColor: HColors.primary,
        foregroundColor: HColors.onPrimary,
        minimumSize: const Size(64, 48),
        textStyle: HType.headline.copyWith(fontSize: 15),
        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.button)),
      ),
    ),
    iconButtonTheme: IconButtonThemeData(
      style: IconButton.styleFrom(foregroundColor: HColors.text, minimumSize: const Size(44, 44)),
    ),
    inputDecorationTheme: InputDecorationTheme(
      filled: true,
      fillColor: HColors.surface,
      hintStyle: HType.body.copyWith(color: HColors.textTertiary),
      labelStyle: HType.callout.copyWith(color: HColors.textSecondary),
      contentPadding: const EdgeInsets.symmetric(horizontal: 16, vertical: 14),
      border: OutlineInputBorder(
        borderRadius: BorderRadius.circular(HRadius.button),
        borderSide: BorderSide(color: HColors.hairline),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(HRadius.button),
        borderSide: BorderSide(color: HColors.hairline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(HRadius.button),
        borderSide: BorderSide(color: HColors.accent, width: 1.5),
      ),
    ),
    textSelectionTheme: TextSelectionThemeData(
      cursorColor: HColors.accent,
      selectionColor: HColors.accent.withValues(alpha: 0.25),
      selectionHandleColor: HColors.accent,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? HColors.onPrimary
            : (HColors.isDark ? HColors.textSecondary : Colors.white),
      ),
      trackColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? HColors.accent
            : (HColors.isDark ? HColors.overlay : const Color(0xFFC3CEC8)),
      ),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    sliderTheme: SliderThemeData(
      activeTrackColor: HColors.accent,
      inactiveTrackColor: HColors.overlay,
      thumbColor: HColors.accent,
      overlayColor: HColors.accent.withValues(alpha: 0.12),
      valueIndicatorColor: HColors.overlay,
      trackHeight: 4,
      tickMarkShape: SliderTickMarkShape.noTickMark,
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected) ? HColors.accent : HColors.textTertiary,
      ),
    ),
    progressIndicatorTheme: ProgressIndicatorThemeData(
      color: HColors.accent,
      linearTrackColor: HColors.overlay,
      circularTrackColor: Colors.transparent,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(
        color: HColors.isDark ? HColors.overlay : HColors.text,
        borderRadius: BorderRadius.circular(HRadius.chip),
      ),
      textStyle: HType.caption.copyWith(color: HColors.isDark ? HColors.text : HColors.bg),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: HColors.isDark ? HColors.raised : HColors.surface,
      surfaceTintColor: Colors.transparent,
      elevation: 6,
      shadowColor: const Color(0x40000000),
      textStyle: HType.callout,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.button)),
    ),
    chipTheme: ChipThemeData(
      showCheckmark: false,
      elevation: 0,
      pressElevation: 0,
      side: BorderSide.none,
      padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
      labelPadding: EdgeInsets.zero,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.chip)),
      color: WidgetStateProperty.resolveWith(
        (s) => s.contains(WidgetState.selected)
            ? HColors.accent
            : (HColors.isDark ? HColors.raised : HColors.overlay.withValues(alpha: 0.6)),
      ),
      labelStyle: HType.callout.copyWith(
        color: WidgetStateColor.resolveWith((s) => s.contains(WidgetState.selected) ? HColors.onPrimary : HColors.text),
      ),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: HColors.textSecondary,
      titleTextStyle: HType.body,
      subtitleTextStyle: HType.caption,
    ),
  );
}
