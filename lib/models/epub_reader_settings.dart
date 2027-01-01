import 'package:material_ui/material_ui.dart';

import '../theme/innerfrench_theme.dart';

enum EpubReaderTheme {
  auto('auto', 'Auto'),
  paper('paper', 'Paper'),
  sepia('sepia', 'Sepia'),
  midnight('midnight', 'Midnight');

  final String id;
  final String label;

  const EpubReaderTheme(this.id, this.label);

  static EpubReaderTheme fromId(String? raw) {
    for (final v in EpubReaderTheme.values) {
      if (v.id == raw) return v;
    }
    return EpubReaderTheme.auto;
  }
}

enum EpubFontFamily {
  literata('literata', 'Literata', 'Literata'),
  lora('lora', 'Lora', 'Lora'),
  systemSans('systemSans', 'Sans', null);

  final String id;
  final String label;
  final String? fontFamily;

  const EpubFontFamily(this.id, this.label, this.fontFamily);

  static EpubFontFamily fromId(String? raw) {
    for (final v in EpubFontFamily.values) {
      if (v.id == raw) return v;
    }
    return EpubFontFamily.literata;
  }
}

enum EpubReadingMode {
  scroll('scroll', 'Scroll'),
  paginated('paginated', 'Paginated');

  final String id;
  final String label;

  const EpubReadingMode(this.id, this.label);

  static EpubReadingMode fromId(String? raw) {
    for (final v in EpubReadingMode.values) {
      if (v.id == raw) return v;
    }
    return EpubReadingMode.scroll;
  }
}

class EpubReaderPalette {
  final Color background;
  final Color text;
  final Color secondaryText;
  final Color chromeBg;
  final Color divider;
  final Color accent;
  final Color blockquoteBorder;
  final Brightness brightness;

  const EpubReaderPalette({
    required this.background,
    required this.text,
    required this.secondaryText,
    required this.chromeBg,
    required this.divider,
    required this.accent,
    required this.blockquoteBorder,
    required this.brightness,
  });

  static const EpubReaderPalette paper = EpubReaderPalette(
    background: Color(0xFFFAF8F4),
    text: Color(0xFF1F1F1D),
    secondaryText: Color(0xFF6B6860),
    chromeBg: Color(0xFFF2EFE8),
    divider: Color(0xFFE2DDD2),
    accent: InnerFrenchColors.cobalt,
    blockquoteBorder: Color(0xFFB8B2A4),
    brightness: Brightness.light,
  );

  static const EpubReaderPalette sepia = EpubReaderPalette(
    background: Color(0xFFF2E8D5),
    text: Color(0xFF3A2E21),
    secondaryText: Color(0xFF7A6A56),
    chromeBg: Color(0xFFE8DBC2),
    divider: Color(0xFFD6C5A7),
    accent: Color(0xFF8B5A2B),
    blockquoteBorder: Color(0xFFBDA98A),
    brightness: Brightness.light,
  );

  static const EpubReaderPalette midnight = EpubReaderPalette(
    background: Color(0xFF141519),
    text: Color(0xFFCFCAC0),
    secondaryText: Color(0xFF8B8E9B),
    chromeBg: Color(0xFF1B1D24),
    divider: Color(0xFF292C38),
    accent: InnerFrenchColors.mint,
    blockquoteBorder: Color(0xFF474D61),
    brightness: Brightness.dark,
  );

  static EpubReaderPalette resolve(
    EpubReaderTheme theme,
    Brightness appBrightness,
  ) {
    switch (theme) {
      case EpubReaderTheme.paper:
        return paper;
      case EpubReaderTheme.sepia:
        return sepia;
      case EpubReaderTheme.midnight:
        return midnight;
      case EpubReaderTheme.auto:
        return appBrightness == Brightness.dark ? midnight : paper;
    }
  }
}

class EpubReaderSettings {
  static const double minFontSize = 14.0;
  static const double maxFontSize = 28.0;
  static const double minLineHeight = 1.30;
  static const double maxLineHeight = 1.85;
  static const List<double> marginPresets = [16.0, 24.0, 32.0];

  final double fontSize;
  final EpubFontFamily fontFamily;
  final double lineHeight;
  final double horizontalMargin;
  final EpubReaderTheme theme;
  final bool justifyText;
  final bool paragraphIndent;
  final EpubReadingMode readingMode;
  final bool hintDismissed;

  const EpubReaderSettings({
    this.fontSize = 18.5,
    this.fontFamily = EpubFontFamily.literata,
    this.lineHeight = 1.52,
    this.horizontalMargin = 24.0,
    this.theme = EpubReaderTheme.auto,
    this.justifyText = true,
    this.paragraphIndent = true,
    this.readingMode = EpubReadingMode.scroll,
    this.hintDismissed = false,
  });

  EpubReaderSettings copyWith({
    double? fontSize,
    EpubFontFamily? fontFamily,
    double? lineHeight,
    double? horizontalMargin,
    EpubReaderTheme? theme,
    bool? justifyText,
    bool? paragraphIndent,
    EpubReadingMode? readingMode,
    bool? hintDismissed,
  }) {
    return EpubReaderSettings(
      fontSize: (fontSize ?? this.fontSize).clamp(minFontSize, maxFontSize),
      fontFamily: fontFamily ?? this.fontFamily,
      lineHeight:
          (lineHeight ?? this.lineHeight).clamp(minLineHeight, maxLineHeight),
      horizontalMargin:
          (horizontalMargin ?? this.horizontalMargin).clamp(12.0, 48.0),
      theme: theme ?? this.theme,
      justifyText: justifyText ?? this.justifyText,
      paragraphIndent: paragraphIndent ?? this.paragraphIndent,
      readingMode: readingMode ?? this.readingMode,
      hintDismissed: hintDismissed ?? this.hintDismissed,
    );
  }

  Map<String, dynamic> toJson() => {
        'fontSize': fontSize,
        'fontFamily': fontFamily.id,
        'lineHeight': lineHeight,
        'horizontalMargin': horizontalMargin,
        'theme': theme.id,
        'justifyText': justifyText,
        'paragraphIndent': paragraphIndent,
        'readingMode': readingMode.id,
        'hintDismissed': hintDismissed,
      };

  factory EpubReaderSettings.fromJson(Map<String, dynamic> json) {
    final fontSize = ((json['fontSize'] as num?)?.toDouble() ?? 18.5)
        .clamp(minFontSize, maxFontSize);
    final lineHeight = ((json['lineHeight'] as num?)?.toDouble() ?? 1.52)
        .clamp(minLineHeight, maxLineHeight);
    final margin =
        ((json['horizontalMargin'] as num?)?.toDouble() ?? 24.0).clamp(12.0, 48.0);
    return EpubReaderSettings(
      fontSize: fontSize,
      fontFamily: EpubFontFamily.fromId(json['fontFamily']?.toString()),
      lineHeight: lineHeight,
      horizontalMargin: margin,
      theme: EpubReaderTheme.fromId(json['theme']?.toString()),
      justifyText: json['justifyText'] as bool? ?? true,
      paragraphIndent: json['paragraphIndent'] as bool? ?? true,
      readingMode: EpubReadingMode.fromId(json['readingMode']?.toString()),
      hintDismissed: json['hintDismissed'] as bool? ?? false,
    );
  }

  @override
  bool operator ==(Object other) =>
      identical(this, other) ||
      other is EpubReaderSettings &&
          runtimeType == other.runtimeType &&
          fontSize == other.fontSize &&
          fontFamily == other.fontFamily &&
          lineHeight == other.lineHeight &&
          horizontalMargin == other.horizontalMargin &&
          theme == other.theme &&
          justifyText == other.justifyText &&
          paragraphIndent == other.paragraphIndent &&
          readingMode == other.readingMode &&
          hintDismissed == other.hintDismissed;

  @override
  int get hashCode => Object.hash(
        fontSize,
        fontFamily,
        lineHeight,
        horizontalMargin,
        theme,
        justifyText,
        paragraphIndent,
        readingMode,
        hintDismissed,
      );
}
