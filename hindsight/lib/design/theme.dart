import 'package:material_ui/material_ui.dart';

import 'tokens.dart';

/// The app theme. Material widgets are restyled to the design tokens so
/// any that remain (dialogs, switches, sliders, text fields) match.
ThemeData buildTheme() {
  const scheme = ColorScheme(
    brightness: Brightness.dark,
    primary: HColors.primary,
    onPrimary: HColors.onPrimary,
    secondary: HColors.textSecondary,
    onSecondary: HColors.bg,
    error: HColors.danger,
    onError: HColors.bg,
    surface: HColors.bg,
    onSurface: HColors.text,
    onSurfaceVariant: HColors.textSecondary,
    surfaceContainerLowest: HColors.bg,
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
    brightness: Brightness.dark,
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

  const pressed = WidgetStatePropertyAll(Color(0x14FFFFFF));

  return base.copyWith(
    scaffoldBackgroundColor: HColors.bg,
    canvasColor: HColors.bg,
    textTheme: text,
    iconTheme: const IconThemeData(color: HColors.textSecondary, size: 22),
    dividerTheme: const DividerThemeData(color: HColors.hairline, space: 1, thickness: 1),
    appBarTheme: AppBarTheme(
      backgroundColor: HColors.bg,
      surfaceTintColor: Colors.transparent,
      foregroundColor: HColors.text,
      elevation: 0,
      scrolledUnderElevation: 0,
      centerTitle: true,
      titleTextStyle: HType.headline,
      iconTheme: const IconThemeData(color: HColors.text, size: 22),
    ),
    bottomSheetTheme: const BottomSheetThemeData(
      backgroundColor: HColors.raised,
      surfaceTintColor: Colors.transparent,
      modalBackgroundColor: HColors.raised,
      modalBarrierColor: Color(0x99000000),
      elevation: 0,
      showDragHandle: false,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.vertical(top: Radius.circular(HRadius.sheet))),
    ),
    dialogTheme: DialogThemeData(
      backgroundColor: HColors.raised,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.sheet)),
      titleTextStyle: HType.title2,
      contentTextStyle: HType.body.copyWith(color: HColors.textSecondary),
    ),
    snackBarTheme: SnackBarThemeData(
      behavior: SnackBarBehavior.floating,
      backgroundColor: HColors.overlay,
      contentTextStyle: HType.callout,
      actionTextColor: HColors.text,
      elevation: 0,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.button)),
    ),
    textButtonTheme: TextButtonThemeData(
      style: ButtonStyle(
        foregroundColor: const WidgetStatePropertyAll(HColors.text),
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
        borderSide: const BorderSide(color: HColors.hairline),
      ),
      enabledBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(HRadius.button),
        borderSide: const BorderSide(color: HColors.hairline),
      ),
      focusedBorder: OutlineInputBorder(
        borderRadius: BorderRadius.circular(HRadius.button),
        borderSide: const BorderSide(color: HColors.textSecondary),
      ),
    ),
    textSelectionTheme: const TextSelectionThemeData(
      cursorColor: HColors.text,
      selectionColor: Color(0x55F4F1EA),
      selectionHandleColor: HColors.text,
    ),
    switchTheme: SwitchThemeData(
      thumbColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? HColors.bg : HColors.textSecondary),
      trackColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? HColors.text : HColors.overlay),
      trackOutlineColor: const WidgetStatePropertyAll(Colors.transparent),
    ),
    sliderTheme: const SliderThemeData(
      activeTrackColor: HColors.text,
      inactiveTrackColor: HColors.overlay,
      thumbColor: HColors.text,
      overlayColor: Color(0x1FF4F1EA),
      valueIndicatorColor: HColors.overlay,
      trackHeight: 3,
    ),
    radioTheme: RadioThemeData(
      fillColor: WidgetStateProperty.resolveWith((s) => s.contains(WidgetState.selected) ? HColors.text : HColors.textTertiary),
    ),
    progressIndicatorTheme: const ProgressIndicatorThemeData(
      color: HColors.text,
      linearTrackColor: HColors.overlay,
      circularTrackColor: Colors.transparent,
    ),
    tooltipTheme: TooltipThemeData(
      decoration: BoxDecoration(color: HColors.overlay, borderRadius: BorderRadius.circular(HRadius.chip)),
      textStyle: HType.caption.copyWith(color: HColors.text),
    ),
    popupMenuTheme: PopupMenuThemeData(
      color: HColors.overlay,
      surfaceTintColor: Colors.transparent,
      elevation: 0,
      textStyle: HType.callout,
      shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(HRadius.button)),
    ),
    listTileTheme: ListTileThemeData(
      iconColor: HColors.textSecondary,
      titleTextStyle: HType.body,
      subtitleTextStyle: HType.caption,
    ),
  );
}
