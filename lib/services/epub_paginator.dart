import 'package:material_ui/material_ui.dart';

import '../models/epub_reader_settings.dart';
import 'epub_parser.dart';

class EpubPageSlice {
  final int blockIndex;
  final int startChar;
  final int endChar;
  final bool isContinuation;

  const EpubPageSlice({
    required this.blockIndex,
    required this.startChar,
    required this.endChar,
    this.isContinuation = false,
  });
}

class EpubPage {
  final List<EpubPageSlice> slices;

  const EpubPage({required this.slices});
}

/// Deterministic `TextPainter`-based chapter paginator and shared typography
/// metric helpers used by both Scroll and Paginated reader modes.
class EpubPaginator {
  EpubPaginator._();

  static TextStyle buildBlockTextStyle(
    EpubBlock block,
    EpubReaderSettings settings,
    Color textColor,
  ) {
    final family = settings.fontFamily.fontFamily;
    switch (block.type) {
      case EpubBlockType.heading:
        return TextStyle(
          color: textColor,
          fontFamily: family,
          fontSize: settings.fontSize + 4.0,
          fontWeight: FontWeight.w800,
          height: 1.32,
          letterSpacing: -0.2,
        );
      case EpubBlockType.blockquote:
        return TextStyle(
          color: textColor,
          fontFamily: family,
          fontSize: (settings.fontSize - 0.5).clamp(13.0, 28.0),
          fontStyle: FontStyle.italic,
          height: settings.lineHeight,
          letterSpacing: 0.15,
        );
      case EpubBlockType.paragraph:
      case EpubBlockType.listItem:
        return TextStyle(
          color: textColor,
          fontFamily: family,
          fontSize: settings.fontSize,
          height: settings.lineHeight,
          letterSpacing: 0.15,
        );
    }
  }

  static TextAlign blockTextAlign(
    EpubBlock block,
    EpubReaderSettings settings,
  ) {
    if (block.isHeading) return TextAlign.start;
    if (block.type == EpubBlockType.listItem) return TextAlign.start;
    return settings.justifyText ? TextAlign.justify : TextAlign.start;
  }

  static double blockIndent(
    EpubBlock block,
    EpubBlock? prevBlock,
    EpubReaderSettings settings,
  ) {
    if (!settings.paragraphIndent) return 0.0;
    if (block.type != EpubBlockType.paragraph) return 0.0;
    if (prevBlock == null || prevBlock.isHeading) return 0.0;
    return settings.fontSize * 1.35;
  }

  static EdgeInsets blockPadding(
    EpubBlock block,
    EpubBlock? prevBlock,
    EpubReaderSettings settings,
  ) {
    switch (block.type) {
      case EpubBlockType.heading:
        return EdgeInsets.only(
          top: prevBlock == null ? 4.0 : 18.0,
          bottom: 12.0,
        );
      case EpubBlockType.blockquote:
        return const EdgeInsets.only(top: 6.0, bottom: 10.0);
      case EpubBlockType.paragraph:
      case EpubBlockType.listItem:
        return EdgeInsets.only(
          top: 0.0,
          bottom: settings.paragraphIndent ? 6.0 : 14.0,
        );
    }
  }

  /// Slices a block's styled inline spans to `[startChar, endChar)`.
  /// Guarantees concatenated span text equals `block.text.substring(startChar, endChar)`.
  static List<EpubInlineSpan> sliceInlineSpans(
    EpubBlock block,
    int startChar,
    int endChar,
  ) {
    final safeStart = startChar.clamp(0, block.text.length);
    final safeEnd = endChar.clamp(safeStart, block.text.length);
    if (safeStart == safeEnd) return const [];

    final sourceSpans = block.effectiveSpans;
    final out = <EpubInlineSpan>[];
    var cursor = 0;

    for (final span in sourceSpans) {
      final spanStart = cursor;
      final spanEnd = cursor + span.text.length;
      cursor = spanEnd;

      if (spanEnd <= safeStart) continue;
      if (spanStart >= safeEnd) break;

      final localStart = (safeStart - spanStart).clamp(0, span.text.length);
      final localEnd = (safeEnd - spanStart).clamp(
        localStart,
        span.text.length,
      );
      final piece = span.text.substring(localStart, localEnd);
      if (piece.isNotEmpty) {
        out.add(
          EpubInlineSpan(
            text: piece,
            isItalic: span.isItalic,
            isBold: span.isBold,
          ),
        );
      }
    }

    if (out.isEmpty) {
      return [EpubInlineSpan(text: block.text.substring(safeStart, safeEnd))];
    }
    return out;
  }

  static List<EpubPage> paginateChapter({
    required EpubChapter chapter,
    required double contentWidth,
    required double contentHeight,
    required EpubReaderSettings settings,
    double textScaleFactor = 1.0,
  }) {
    if (chapter.blocks.isEmpty) {
      return const [EpubPage(slices: [])];
    }

    if (contentWidth <= 40 || contentHeight <= 40) {
      return [
        EpubPage(
          slices: [
            for (var i = 0; i < chapter.blocks.length; i++)
              EpubPageSlice(
                blockIndex: i,
                startChar: 0,
                endChar: chapter.blocks[i].text.length,
              ),
          ],
        ),
      ];
    }

    final pages = <EpubPage>[];
    var currentSlices = <EpubPageSlice>[];
    var usedHeight = 0.0;
    final scaler = TextScaler.linear(textScaleFactor);

    void flushPage() {
      if (currentSlices.isNotEmpty) {
        pages.add(EpubPage(slices: currentSlices));
        currentSlices = <EpubPageSlice>[];
        usedHeight = 0.0;
      }
    }

    for (var i = 0; i < chapter.blocks.length; i++) {
      final block = chapter.blocks[i];
      final prevBlock = i > 0 ? chapter.blocks[i - 1] : null;
      if (block.text.isEmpty) continue;

      final baseStyle = buildBlockTextStyle(block, settings, Colors.black);
      final align = blockTextAlign(block, settings);
      final pad = blockPadding(block, prevBlock, settings);
      final firstIndent = blockIndent(block, prevBlock, settings);
      final isQuote = block.type == EpubBlockType.blockquote;
      final isList = block.type == EpubBlockType.listItem;
      final effectiveWidth = isQuote
          ? (contentWidth - 26.5).clamp(40.0, contentWidth)
          : isList
          ? (contentWidth - 18.0).clamp(40.0, contentWidth)
          : contentWidth;

      var charCursor = 0;
      while (charCursor < block.text.length) {
        final isContinuation = charCursor > 0;
        final indent = isContinuation ? 0.0 : firstIndent;
        final hasIndentSpan = indent > 0.0;
        final topPad = isContinuation ? 0.0 : pad.top;
        final bottomPad = pad.bottom;

        final runs = sliceInlineSpans(block, charCursor, block.text.length);
        final children = <InlineSpan>[
          if (hasIndentSpan)
            WidgetSpan(
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
              child: SizedBox(width: indent, height: 1),
            ),
          for (final run in runs)
            TextSpan(
              text: run.text,
              style: baseStyle.copyWith(
                fontStyle: run.isItalic
                    ? FontStyle.italic
                    : baseStyle.fontStyle,
                fontWeight: run.isBold ? FontWeight.w700 : baseStyle.fontWeight,
              ),
            ),
        ];

        final painter = TextPainter(
          text: TextSpan(children: children),
          textDirection: TextDirection.ltr,
          textAlign: align,
          textScaler: scaler,
        );
        if (hasIndentSpan) {
          painter.setPlaceholderDimensions([
            PlaceholderDimensions(
              size: Size(indent, 1),
              alignment: PlaceholderAlignment.baseline,
              baseline: TextBaseline.alphabetic,
            ),
          ]);
        }
        painter.layout(maxWidth: effectiveWidth);

        final lines = painter.computeLineMetrics();
        final availableHeight = contentHeight - usedHeight - topPad;

        if (lines.isEmpty) {
          break;
        }

        // Count how many full lines fit vertically in availableHeight
        var fitCount = 0;
        var cumulativeHeight = 0.0;
        final lineTops = <double>[];
        for (final line in lines) {
          lineTops.add(cumulativeHeight);
          if (cumulativeHeight + line.height <= availableHeight + 0.5) {
            cumulativeHeight += line.height;
            fitCount++;
          } else {
            break;
          }
        }

        if (fitCount == 0) {
          if (currentSlices.isNotEmpty) {
            flushPage();
            continue;
          }
          // Single giant line exceeds viewport; force forward progress.
          fitCount = 1;
        }

        if (fitCount >= lines.length) {
          currentSlices.add(
            EpubPageSlice(
              blockIndex: i,
              startChar: charCursor,
              endChar: block.text.length,
              isContinuation: isContinuation,
            ),
          );
          usedHeight += topPad + painter.height + bottomPad;
          charCursor = block.text.length;
        } else {
          final nextLineTop = lineTops[fitCount];
          final splitPos = painter.getPositionForOffset(
            Offset(0, nextLineTop + 1.0),
          );
          var relEnd = splitPos.offset - (hasIndentSpan ? 1 : 0);
          final remainingLen = block.text.length - charCursor;
          if (relEnd <= 0) {
            // Fallback: probe end of previous line
            final prevLineBottom =
                (lineTops[fitCount - 1] + lines[fitCount - 1].height - 1.0)
                    .clamp(0.0, painter.height);
            final endPos = painter.getPositionForOffset(
              Offset(effectiveWidth, prevLineBottom),
            );
            relEnd = endPos.offset - (hasIndentSpan ? 1 : 0);
          }
          relEnd = relEnd.clamp(1, remainingLen);

          var sliceEnd = charCursor + relEnd;
          // Avoid splitting UTF-16 surrogate pair
          if (sliceEnd < block.text.length) {
            final unit = block.text.codeUnitAt(sliceEnd);
            if (unit >= 0xDC00 && unit <= 0xDFFF && sliceEnd > charCursor + 1) {
              sliceEnd--;
            }
          }

          currentSlices.add(
            EpubPageSlice(
              blockIndex: i,
              startChar: charCursor,
              endChar: sliceEnd,
              isContinuation: isContinuation,
            ),
          );

          charCursor = sliceEnd;
          // Skip leading plain ASCII spaces on the continuation page
          while (charCursor < block.text.length &&
              block.text[charCursor] == ' ') {
            charCursor++;
          }
          flushPage();
        }
      }
    }

    flushPage();
    if (pages.isEmpty) {
      return const [EpubPage(slices: [])];
    }
    return pages;
  }

  /// Maps a `(blockIndex, charOffset)` content anchor back to the page index
  /// containing that position.
  static int pageIndexForAnchor(
    List<EpubPage> pages,
    int blockIndex,
    int charOffset,
  ) {
    if (pages.isEmpty) return 0;

    // 1. Exact slice match
    for (var p = 0; p < pages.length; p++) {
      for (final slice in pages[p].slices) {
        if (slice.blockIndex == blockIndex &&
            charOffset >= slice.startChar &&
            charOffset < slice.endChar) {
          return p;
        }
      }
    }

    // 2. Nearest preceding page (e.g. charOffset landed on trimmed boundary space)
    var bestPage = 0;
    for (var p = 0; p < pages.length; p++) {
      final first = pages[p].slices.firstOrNull;
      if (first == null) continue;
      if (first.blockIndex < blockIndex ||
          (first.blockIndex == blockIndex && first.startChar <= charOffset)) {
        bestPage = p;
      } else {
        break;
      }
    }
    return bestPage.clamp(0, pages.length - 1);
  }
}
