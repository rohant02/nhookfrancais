import 'package:material_ui/material_ui.dart';

import '../models/epub_reader_settings.dart';

class EpubReaderSettingsSheet extends StatelessWidget {
  final EpubReaderSettings settings;
  final EpubReaderPalette palette;
  final ValueChanged<EpubReaderSettings> onChanged;

  const EpubReaderSettingsSheet({
    super.key,
    required this.settings,
    required this.palette,
    required this.onChanged,
  });

  @override
  Widget build(BuildContext context) {
    final isDark = palette.brightness == Brightness.dark;
    final sheetBg = palette.chromeBg;
    final fg = palette.text;
    final muted = palette.secondaryText;
    final accent = palette.accent;
    final divider = palette.divider;
    final chipBg = isDark
        ? Colors.white.withValues(alpha: 0.07)
        : Colors.black.withValues(alpha: 0.05);

    return SafeArea(
      top: false,
      child: Container(
        decoration: BoxDecoration(
          color: sheetBg,
          borderRadius: const BorderRadius.vertical(top: Radius.circular(24)),
          border: Border(top: BorderSide(color: divider, width: 0.8)),
        ),
        child: SingleChildScrollView(
          padding: const EdgeInsets.fromLTRB(20, 10, 20, 22),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Center(
                child: Container(
                  width: 38,
                  height: 4,
                  margin: const EdgeInsets.only(bottom: 16),
                  decoration: BoxDecoration(
                    color: muted.withValues(alpha: 0.4),
                    borderRadius: BorderRadius.circular(2),
                  ),
                ),
              ),
              Row(
                children: [
                  Text(
                    'Reading Appearance',
                    style: TextStyle(
                      color: fg,
                      fontSize: 16,
                      fontWeight: FontWeight.w800,
                    ),
                  ),
                  const Spacer(),
                  IconButton(
                    visualDensity: VisualDensity.compact,
                    icon: Icon(Icons.close_rounded, color: muted),
                    onPressed: () => Navigator.of(context).pop(),
                  ),
                ],
              ),
              const SizedBox(height: 12),

              // 1. Reading Mode
              _SectionLabel(label: 'READING MODE', color: muted),
              const SizedBox(height: 8),
              Row(
                children: EpubReadingMode.values.map((mode) {
                  final selected = settings.readingMode == mode;
                  return Expanded(
                    child: Padding(
                      padding: EdgeInsets.only(
                        right: mode == EpubReadingMode.scroll ? 6 : 0,
                        left: mode == EpubReadingMode.paginated ? 6 : 0,
                      ),
                      child: _OptionPill(
                        selected: selected,
                        accent: accent,
                        bg: chipBg,
                        onTap: () =>
                            onChanged(settings.copyWith(readingMode: mode)),
                        child: Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(
                              mode == EpubReadingMode.scroll
                                  ? Icons.swap_vert_rounded
                                  : Icons.menu_book_rounded,
                              size: 16,
                              color: selected ? accent : muted,
                            ),
                            const SizedBox(width: 6),
                            Text(
                              mode.label,
                              style: TextStyle(
                                color: selected ? accent : fg,
                                fontSize: 13,
                                fontWeight: selected
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 18),

              // 2. Theme Swatches
              _SectionLabel(label: 'THEME', color: muted),
              const SizedBox(height: 8),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: EpubReaderTheme.values.map((theme) {
                  final selected = settings.theme == theme;
                  final swatchPalette = theme == EpubReaderTheme.auto
                      ? EpubReaderPalette.resolve(
                          EpubReaderTheme.auto,
                          MediaQuery.platformBrightnessOf(context),
                        )
                      : EpubReaderPalette.resolve(theme, Brightness.light);
                  return Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 4),
                      child: InkWell(
                        borderRadius: BorderRadius.circular(14),
                        onTap: () => onChanged(settings.copyWith(theme: theme)),
                        child: Column(
                          children: [
                            Container(
                              height: 46,
                              alignment: Alignment.center,
                              decoration: BoxDecoration(
                                color: swatchPalette.background,
                                borderRadius: BorderRadius.circular(12),
                                border: Border.all(
                                  color: selected ? accent : divider,
                                  width: selected ? 2.2 : 1.0,
                                ),
                              ),
                              child: theme == EpubReaderTheme.auto
                                  ? Row(
                                      mainAxisAlignment:
                                          MainAxisAlignment.center,
                                      children: [
                                        Icon(
                                          Icons.brightness_auto_rounded,
                                          size: 16,
                                          color: swatchPalette.text,
                                        ),
                                      ],
                                    )
                                  : Text(
                                      'Aa',
                                      style: TextStyle(
                                        color: swatchPalette.text,
                                        fontSize: 16,
                                        fontFamily:
                                            settings.fontFamily.fontFamily,
                                        fontWeight: FontWeight.w600,
                                      ),
                                    ),
                            ),
                            const SizedBox(height: 5),
                            Text(
                              theme.label,
                              style: TextStyle(
                                color: selected ? accent : muted,
                                fontSize: 11.5,
                                fontWeight: selected
                                    ? FontWeight.w800
                                    : FontWeight.w600,
                              ),
                            ),
                          ],
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 18),

              // 3. Font Family
              _SectionLabel(label: 'TYPEFACE', color: muted),
              const SizedBox(height: 8),
              Row(
                children: EpubFontFamily.values.map((fam) {
                  final selected = settings.fontFamily == fam;
                  return Expanded(
                    child: Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 3),
                      child: _OptionPill(
                        selected: selected,
                        accent: accent,
                        bg: chipBg,
                        onTap: () =>
                            onChanged(settings.copyWith(fontFamily: fam)),
                        child: Text(
                          fam.label,
                          textAlign: TextAlign.center,
                          style: TextStyle(
                            color: selected ? accent : fg,
                            fontFamily: fam.fontFamily,
                            fontSize: 14,
                            fontWeight: selected
                                ? FontWeight.w700
                                : FontWeight.w500,
                          ),
                        ),
                      ),
                    ),
                  );
                }).toList(),
              ),
              const SizedBox(height: 18),

              // 4. Font Size
              Row(
                children: [
                  _SectionLabel(label: 'FONT SIZE', color: muted),
                  const Spacer(),
                  Text(
                    '${settings.fontSize.toStringAsFixed(1)} pt',
                    style: TextStyle(
                      color: fg,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              Row(
                children: [
                  IconButton(
                    tooltip: 'Smaller text',
                    icon: Icon(Icons.text_decrease_rounded, color: fg),
                    onPressed:
                        settings.fontSize > EpubReaderSettings.minFontSize
                        ? () => onChanged(
                            settings.copyWith(fontSize: settings.fontSize - 1),
                          )
                        : null,
                  ),
                  Expanded(
                    child: SliderTheme(
                      data: SliderTheme.of(context).copyWith(
                        activeTrackColor: accent,
                        inactiveTrackColor: divider,
                        thumbColor: accent,
                      ),
                      child: Slider(
                        min: EpubReaderSettings.minFontSize,
                        max: EpubReaderSettings.maxFontSize,
                        divisions: 28,
                        value: settings.fontSize,
                        onChanged: (v) => onChanged(
                          settings.copyWith(fontSize: (v * 2).round() / 2),
                        ),
                      ),
                    ),
                  ),
                  IconButton(
                    tooltip: 'Larger text',
                    icon: Icon(Icons.text_increase_rounded, color: fg),
                    onPressed:
                        settings.fontSize < EpubReaderSettings.maxFontSize
                        ? () => onChanged(
                            settings.copyWith(fontSize: settings.fontSize + 1),
                          )
                        : null,
                  ),
                ],
              ),
              const SizedBox(height: 10),

              // 5. Line Spacing
              Row(
                children: [
                  _SectionLabel(label: 'LINE SPACING', color: muted),
                  const Spacer(),
                  Text(
                    '${settings.lineHeight.toStringAsFixed(2)}×',
                    style: TextStyle(
                      color: fg,
                      fontSize: 12.5,
                      fontWeight: FontWeight.w700,
                    ),
                  ),
                ],
              ),
              SliderTheme(
                data: SliderTheme.of(context).copyWith(
                  activeTrackColor: accent,
                  inactiveTrackColor: divider,
                  thumbColor: accent,
                ),
                child: Slider(
                  min: EpubReaderSettings.minLineHeight,
                  max: EpubReaderSettings.maxLineHeight,
                  divisions: 11,
                  value: settings.lineHeight,
                  onChanged: (v) => onChanged(
                    settings.copyWith(lineHeight: (v * 20).round() / 20),
                  ),
                ),
              ),
              const SizedBox(height: 10),

              // 6. Margins
              _SectionLabel(label: 'MARGINS', color: muted),
              const SizedBox(height: 8),
              Row(
                children: [
                  for (final preset in const [
                    (16.0, 'Narrow'),
                    (24.0, 'Standard'),
                    (32.0, 'Wide'),
                  ])
                    Expanded(
                      child: Padding(
                        padding: const EdgeInsets.symmetric(horizontal: 3),
                        child: _OptionPill(
                          selected:
                              (settings.horizontalMargin - preset.$1).abs() <
                              1.0,
                          accent: accent,
                          bg: chipBg,
                          onTap: () => onChanged(
                            settings.copyWith(horizontalMargin: preset.$1),
                          ),
                          child: Text(
                            preset.$2,
                            textAlign: TextAlign.center,
                            style: TextStyle(
                              color:
                                  (settings.horizontalMargin - preset.$1)
                                          .abs() <
                                      1.0
                                  ? accent
                                  : fg,
                              fontSize: 13,
                              fontWeight:
                                  (settings.horizontalMargin - preset.$1)
                                          .abs() <
                                      1.0
                                  ? FontWeight.w800
                                  : FontWeight.w600,
                            ),
                          ),
                        ),
                      ),
                    ),
                ],
              ),
              const SizedBox(height: 12),
              Divider(color: divider, height: 16),

              // 7. Layout Toggles
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(
                  'Justify text',
                  style: TextStyle(
                    color: fg,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  'Align both edges like a printed book',
                  style: TextStyle(color: muted, fontSize: 12),
                ),
                activeTrackColor: accent,
                value: settings.justifyText,
                onChanged: (v) => onChanged(settings.copyWith(justifyText: v)),
              ),
              SwitchListTile(
                contentPadding: EdgeInsets.zero,
                dense: true,
                title: Text(
                  'Paragraph indent',
                  style: TextStyle(
                    color: fg,
                    fontSize: 14,
                    fontWeight: FontWeight.w600,
                  ),
                ),
                subtitle: Text(
                  'First-line indent on consecutive paragraphs',
                  style: TextStyle(color: muted, fontSize: 12),
                ),
                activeTrackColor: accent,
                value: settings.paragraphIndent,
                onChanged: (v) =>
                    onChanged(settings.copyWith(paragraphIndent: v)),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class _SectionLabel extends StatelessWidget {
  final String label;
  final Color color;

  const _SectionLabel({required this.label, required this.color});

  @override
  Widget build(BuildContext context) {
    return Text(
      label,
      style: TextStyle(
        color: color,
        fontSize: 11,
        fontWeight: FontWeight.w800,
        letterSpacing: 0.9,
      ),
    );
  }
}

class _OptionPill extends StatelessWidget {
  final bool selected;
  final Color accent;
  final Color bg;
  final VoidCallback onTap;
  final Widget child;

  const _OptionPill({
    required this.selected,
    required this.accent,
    required this.bg,
    required this.onTap,
    required this.child,
  });

  @override
  Widget build(BuildContext context) {
    return Material(
      color: selected ? accent.withValues(alpha: 0.14) : bg,
      borderRadius: BorderRadius.circular(12),
      child: InkWell(
        borderRadius: BorderRadius.circular(12),
        onTap: onTap,
        child: Container(
          padding: const EdgeInsets.symmetric(vertical: 10, horizontal: 8),
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            border: Border.all(
              color: selected ? accent : Colors.transparent,
              width: 1.4,
            ),
          ),
          child: child,
        ),
      ),
    );
  }
}
