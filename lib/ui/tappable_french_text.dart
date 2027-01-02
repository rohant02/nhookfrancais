import 'package:flutter/gestures.dart';
import 'package:material_ui/material_ui.dart';

import '../services/epub_parser.dart';

/// Renders a French paragraph/line where every individual word can be tapped
/// to open the offline dictionary & conjugation sheet, automatically capturing
/// the surrounding sentence as context.
class TappableFrenchText extends StatefulWidget {
  final String text;
  final TextStyle style;
  final TextAlign textAlign;
  final List<EpubInlineSpan>? styledSpans;
  final double firstLineIndent;
  final String? fullContextText;
  final int contextCharOffset;
  final void Function(String word, String sentenceContext) onTapWord;

  const TappableFrenchText({
    super.key,
    required this.text,
    required this.style,
    this.textAlign = TextAlign.start,
    this.styledSpans,
    this.firstLineIndent = 0.0,
    this.fullContextText,
    this.contextCharOffset = 0,
    required this.onTapWord,
  });

  /// Extracts the sentence within [paragraph] containing character offset [charIndex].
  static String extractSentenceAt(String paragraph, int charIndex) {
    if (paragraph.isEmpty) return '';
    final clamped = charIndex.clamp(0, paragraph.length - 1);
    final boundary = RegExp(r'[.!?…]+(?:[\s\u00A0\u202F]+|$)');
    var start = 0;
    var end = paragraph.length;

    for (final m in boundary.allMatches(paragraph)) {
      if (m.end <= clamped) {
        start = m.end;
      } else {
        end = m.end;
        break;
      }
    }
    return paragraph.substring(start, end).trim();
  }

  @override
  State<TappableFrenchText> createState() => _TappableFrenchTextState();
}

class _TappableFrenchTextState extends State<TappableFrenchText> {
  static final RegExp _wordRegex =
      RegExp(r"[\p{L}]+(?:['’\-][\p{L}]+)*", unicode: true);

  final List<TapGestureRecognizer> _recognizers = [];
  late List<InlineSpan> _spans;

  @override
  void initState() {
    super.initState();
    _rebuildSpans();
  }

  @override
  void didUpdateWidget(covariant TappableFrenchText oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.text != widget.text ||
        oldWidget.style != widget.style ||
        oldWidget.styledSpans != widget.styledSpans ||
        oldWidget.firstLineIndent != widget.firstLineIndent ||
        oldWidget.fullContextText != widget.fullContextText ||
        oldWidget.contextCharOffset != widget.contextCharOffset) {
      _rebuildSpans();
    }
  }

  @override
  void dispose() {
    _disposeRecognizers();
    super.dispose();
  }

  void _disposeRecognizers() {
    for (final r in _recognizers) {
      r.dispose();
    }
    _recognizers.clear();
  }

  void _rebuildSpans() {
    _disposeRecognizers();
    final spans = <InlineSpan>[];

    if (widget.firstLineIndent > 0) {
      spans.add(
        WidgetSpan(
          alignment: PlaceholderAlignment.baseline,
          baseline: TextBaseline.alphabetic,
          child: SizedBox(width: widget.firstLineIndent, height: 1),
        ),
      );
    }

    final runs = (widget.styledSpans != null && widget.styledSpans!.isNotEmpty)
        ? widget.styledSpans!
        : [EpubInlineSpan(text: widget.text)];

    final contextSource = widget.fullContextText ?? widget.text;
    var runGlobalOffset = widget.contextCharOffset;

    for (final run in runs) {
      final runStyle = widget.style.copyWith(
        fontStyle: run.isItalic ? FontStyle.italic : widget.style.fontStyle,
        fontWeight: run.isBold ? FontWeight.w700 : widget.style.fontWeight,
      );

      final runText = run.text;
      var cursor = 0;

      for (final match in _wordRegex.allMatches(runText)) {
        if (match.start > cursor) {
          spans.add(
            TextSpan(
              text: runText.substring(cursor, match.start),
              style: runStyle,
            ),
          );
        }
        final word = match.group(0)!;
        final globalMatchStart = runGlobalOffset + match.start;
        final recognizer = TapGestureRecognizer()
          ..onTap = () {
            final sentence = TappableFrenchText.extractSentenceAt(
              contextSource,
              globalMatchStart,
            );
            widget.onTapWord(
              word,
              sentence.isNotEmpty ? sentence : contextSource,
            );
          };
        _recognizers.add(recognizer);
        spans.add(
          TextSpan(
            text: word,
            style: runStyle,
            recognizer: recognizer,
          ),
        );
        cursor = match.end;
      }

      if (cursor < runText.length) {
        spans.add(
          TextSpan(
            text: runText.substring(cursor),
            style: runStyle,
          ),
        );
      }

      runGlobalOffset += runText.length;
    }

    _spans = spans;
  }

  @override
  Widget build(BuildContext context) {
    return Text.rich(
      TextSpan(children: _spans),
      textAlign: widget.textAlign,
    );
  }
}
