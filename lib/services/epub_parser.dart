import 'dart:convert';
import 'dart:typed_data';

import 'package:archive/archive.dart';
import 'package:xml/xml.dart';

enum EpubBlockType { heading, paragraph, blockquote, listItem }

class EpubInlineSpan {
  final String text;
  final bool isItalic;
  final bool isBold;

  const EpubInlineSpan({
    required this.text,
    this.isItalic = false,
    this.isBold = false,
  });
}

class EpubBlock {
  final String text;
  final EpubBlockType type;
  final List<EpubInlineSpan> spans;

  const EpubBlock({
    required this.text,
    bool isHeading = false,
    EpubBlockType? type,
    List<EpubInlineSpan>? spans,
  }) : type =
           type ??
           (isHeading ? EpubBlockType.heading : EpubBlockType.paragraph),
       spans = spans ?? const [];

  bool get isHeading => type == EpubBlockType.heading;

  List<EpubInlineSpan> get effectiveSpans =>
      spans.isNotEmpty ? spans : [EpubInlineSpan(text: text)];
}

class EpubChapter {
  final String title;
  final List<EpubBlock> blocks;

  const EpubChapter({required this.title, required this.blocks});
}

class ParsedEpub {
  final String title;
  final String author;
  final List<EpubChapter> chapters;
  final Uint8List? coverBytes;
  final String coverExtension;

  const ParsedEpub({
    required this.title,
    required this.author,
    required this.chapters,
    this.coverBytes,
    this.coverExtension = 'jpg',
  });
}

/// Lightweight pure-Dart EPUB 2/3 parser built on `archive` + `xml`.
class EpubParser {
  static ParsedEpub parseBytes(
    Uint8List bytes, {
    String fallbackTitle = 'Untitled Book',
  }) {
    final archive = ZipDecoder().decodeBytes(bytes);
    final files = <String, ArchiveFile>{};
    for (final f in archive) {
      if (f.isFile) {
        files[_normalizeZipPath(f.name)] = f;
      }
    }

    final opfPath = _findOpfPath(files);
    if (opfPath == null || !files.containsKey(opfPath)) {
      throw const FormatException(
        'Invalid EPUB: missing OPF package document.',
      );
    }

    final opfDir = _dirname(opfPath);
    final opfXml = _readUtf8(files[opfPath]!);
    final opfDoc = XmlDocument.parse(opfXml);

    final title = _findFirstByLocal(opfDoc, 'title')?.innerText.trim() ?? '';
    final author = _findFirstByLocal(opfDoc, 'creator')?.innerText.trim() ?? '';

    // Build manifest id -> (resolvedPath, mediaType, properties)
    final manifestHref = <String, String>{};
    final manifestType = <String, String>{};
    final manifestProps = <String, String>{};
    String? coverIdFromMeta;

    for (final meta in opfDoc.descendants.whereType<XmlElement>()) {
      if (meta.name.local == 'meta' && meta.getAttribute('name') == 'cover') {
        coverIdFromMeta = meta.getAttribute('content');
      }
      if (meta.name.local == 'item') {
        final id = meta.getAttribute('id') ?? '';
        final href = meta.getAttribute('href') ?? '';
        if (id.isNotEmpty && href.isNotEmpty) {
          manifestHref[id] = _resolvePath(opfDir, Uri.decodeFull(href));
          manifestType[id] = meta.getAttribute('media-type') ?? '';
          manifestProps[id] = meta.getAttribute('properties') ?? '';
        }
      }
    }

    // Locate cover image bytes if present
    Uint8List? coverBytes;
    var coverExt = 'jpg';
    String? coverHref;
    for (final id in manifestHref.keys) {
      if (manifestProps[id]!.contains('cover-image') || id == coverIdFromMeta) {
        coverHref = manifestHref[id];
        break;
      }
    }
    coverHref ??= manifestHref.entries
        .where(
          (e) =>
              (manifestType[e.key] ?? '').startsWith('image/') &&
              e.value.toLowerCase().contains('cover'),
        )
        .map((e) => e.value)
        .firstOrNull;
    if (coverHref != null && files.containsKey(coverHref)) {
      coverBytes = files[coverHref]!.content;
      if (coverHref.toLowerCase().endsWith('.png')) coverExt = 'png';
    }

    // Extract TOC labels (NCX)
    final tocTitles = _parseNcxTitles(files, manifestHref, manifestType);

    // Walk spine items
    final chapters = <EpubChapter>[];
    final spineItems = opfDoc.descendants.whereType<XmlElement>().where(
      (e) => e.name.local == 'itemref',
    );

    var chapterCounter = 0;
    for (final ref in spineItems) {
      final idref = ref.getAttribute('idref');
      if (idref == null) continue;
      final resolved = manifestHref[idref];
      if (resolved == null || !files.containsKey(resolved)) continue;
      final html = _readUtf8(files[resolved]!);
      final blocks = extractBlocksFromHtml(html);
      if (blocks.isEmpty) continue;

      chapterCounter++;
      final headingTitle = blocks
          .where((b) => b.isHeading && b.text.length <= 100)
          .map((b) => b.text)
          .firstOrNull;
      final chTitle =
          tocTitles[resolved] ?? headingTitle ?? 'Chapter $chapterCounter';
      chapters.add(EpubChapter(title: chTitle, blocks: blocks));
    }

    if (chapters.isEmpty) {
      throw const FormatException('No readable text chapters found in EPUB.');
    }

    return ParsedEpub(
      title: title.isNotEmpty ? title : fallbackTitle,
      author: author,
      chapters: chapters,
      coverBytes: coverBytes,
      coverExtension: coverExt,
    );
  }

  /// Extracts clean readable headings, paragraphs, blockquotes, and list items
  /// from an EPUB XHTML document while preserving inline italic/bold runs.
  static List<EpubBlock> extractBlocksFromHtml(String html) {
    // Strip <head>, <script>, <style>
    var body = html;
    final bodyMatch = RegExp(
      r'<body[^>]*>([\s\S]*?)</body>',
      caseSensitive: false,
    ).firstMatch(html);
    if (bodyMatch != null) {
      body = bodyMatch.group(1)!;
    }
    body = body
        .replaceAll(
          RegExp(
            r'<(script|style|head)[^>]*>[\s\S]*?</\1>',
            caseSensitive: false,
          ),
          '',
        )
        .replaceAll(RegExp(r'<br\s*/?>', caseSensitive: false), '\n');

    final blocks = <EpubBlock>[];
    final blockRegex = RegExp(
      r'<(h[1-4]|p|li|blockquote)[^>]*>([\s\S]*?)</\1>',
      caseSensitive: false,
    );

    // Track matched ranges so a <blockquote> containing <p> doesn't double-emit
    // inner <p> blocks; when blockquote contains <p>, emit those inner blocks
    // with type blockquote!
    for (final m in blockRegex.allMatches(body)) {
      final tag = m.group(1)!.toLowerCase();
      final rawInner = m.group(2)!;
      if (tag == 'blockquote') {
        final innerP = RegExp(
          r'<(p|li|h[1-4])[^>]*>([\s\S]*?)</\1>',
          caseSensitive: false,
        ).allMatches(rawInner);
        if (innerP.isNotEmpty) {
          for (final pm in innerP) {
            final block = _parseInlineBlock(
              pm.group(2)!,
              EpubBlockType.blockquote,
            );
            if (block != null) blocks.add(block);
          }
          continue;
        }
      }

      final type = tag.startsWith('h')
          ? EpubBlockType.heading
          : tag == 'blockquote'
          ? EpubBlockType.blockquote
          : tag == 'li'
          ? EpubBlockType.listItem
          : EpubBlockType.paragraph;
      final block = _parseInlineBlock(rawInner, type);
      if (block != null) blocks.add(block);
    }

    // Fallback if document used plain <div>s instead of <p>
    if (blocks.isEmpty) {
      final plain = decodeHtmlEntities(
        body.replaceAll(RegExp(r'<[^>]+>'), '\n'),
      );
      for (final line in plain.split(RegExp(r'\n+'))) {
        final trimmed = formatFrenchTypography(
          line.replaceAll(RegExp(r'[ \t\r]+'), ' ').trim(),
        );
        if (trimmed.isNotEmpty) {
          blocks.add(
            EpubBlock(
              text: trimmed,
              type: EpubBlockType.paragraph,
              spans: [EpubInlineSpan(text: trimmed)],
            ),
          );
        }
      }
    }

    return blocks;
  }

  static EpubBlock? _parseInlineBlock(String rawInner, EpubBlockType type) {
    final tokenRegex = RegExp(r'<[^>]+>');
    final rawSpans = <EpubInlineSpan>[];
    var italicDepth = 0;
    var boldDepth = 0;
    var cursor = 0;

    void addText(String chunk) {
      if (chunk.isEmpty) return;
      final decoded = decodeHtmlEntities(chunk)
          .replaceAll(RegExp(r'[ \t\r]+'), ' ')
          .replaceAll(RegExp(r'\n[ \t\r]*'), '\n');
      if (decoded.isEmpty) return;
      final isItalic = italicDepth > 0;
      final isBold = boldDepth > 0;
      if (rawSpans.isNotEmpty &&
          rawSpans.last.isItalic == isItalic &&
          rawSpans.last.isBold == isBold) {
        final prev = rawSpans.removeLast();
        var merged = prev.text + decoded;
        // Avoid double ASCII spaces at merged inline boundaries
        merged = merged.replaceAll(RegExp(r' {2,}'), ' ');
        rawSpans.add(
          EpubInlineSpan(text: merged, isItalic: isItalic, isBold: isBold),
        );
      } else {
        var text = decoded;
        if (rawSpans.isNotEmpty &&
            rawSpans.last.text.endsWith(' ') &&
            text.startsWith(' ')) {
          text = text.substring(1);
        }
        if (text.isNotEmpty) {
          rawSpans.add(
            EpubInlineSpan(text: text, isItalic: isItalic, isBold: isBold),
          );
        }
      }
    }

    for (final m in tokenRegex.allMatches(rawInner)) {
      if (m.start > cursor) {
        addText(rawInner.substring(cursor, m.start));
      }
      final tagText = m.group(0)!.trim().toLowerCase();
      final isClosing = tagText.startsWith('</');
      final nameMatch = RegExp(r'^</?\s*([a-z0-9]+)').firstMatch(tagText);
      final name = nameMatch?.group(1) ?? '';

      if (name == 'i' || name == 'em') {
        italicDepth = isClosing
            ? (italicDepth > 0 ? italicDepth - 1 : 0)
            : italicDepth + 1;
      } else if (name == 'b' || name == 'strong') {
        boldDepth = isClosing
            ? (boldDepth > 0 ? boldDepth - 1 : 0)
            : boldDepth + 1;
      } else if (name == 'br') {
        addText('\n');
      }
      cursor = m.end;
    }

    if (cursor < rawInner.length) {
      addText(rawInner.substring(cursor));
    }

    final trimmedSpans = _trimBlockSpans(rawSpans);
    if (trimmedSpans.isEmpty) return null;

    final formattedSpans = _applyFrenchTypographyToSpans(trimmedSpans);
    final fullText = formattedSpans.map((s) => s.text).join();
    if (fullText.trim().isEmpty) return null;

    return EpubBlock(text: fullText, type: type, spans: formattedSpans);
  }

  static List<EpubInlineSpan> _trimBlockSpans(List<EpubInlineSpan> spans) {
    if (spans.isEmpty) return const [];
    final out = List<EpubInlineSpan>.from(spans);

    // Trim leading whitespace
    while (out.isNotEmpty) {
      final t = out.first.text.replaceFirst(RegExp(r'^[\s\u00A0\u202F]+'), '');
      if (t.isEmpty) {
        out.removeAt(0);
      } else {
        out[0] = EpubInlineSpan(
          text: t,
          isItalic: out.first.isItalic,
          isBold: out.first.isBold,
        );
        break;
      }
    }

    // Trim trailing whitespace
    while (out.isNotEmpty) {
      final t = out.last.text.replaceFirst(RegExp(r'[\s\u00A0\u202F]+$'), '');
      if (t.isEmpty) {
        out.removeLast();
      } else {
        out[out.length - 1] = EpubInlineSpan(
          text: t,
          isItalic: out.last.isItalic,
          isBold: out.last.isBold,
        );
        break;
      }
    }

    return out;
  }

  /// Applies French non-breaking spacing rules across inline span boundaries
  /// while guaranteeing `spans.map((s) => s.text).join() == block.text`.
  static List<EpubInlineSpan> _applyFrenchTypographyToSpans(
    List<EpubInlineSpan> spans,
  ) {
    final full = spans.map((s) => s.text).join();
    final formatted = formatFrenchTypography(full);
    if (formatted.length != full.length) {
      // Fallback if lengths ever diverged (defensive): format each span individually
      return spans
          .map(
            (s) => EpubInlineSpan(
              text: formatFrenchTypography(s.text),
              isItalic: s.isItalic,
              isBold: s.isBold,
            ),
          )
          .toList();
    }

    final result = <EpubInlineSpan>[];
    var offset = 0;
    for (final s in spans) {
      final slice = formatted.substring(offset, offset + s.text.length);
      offset += s.text.length;
      if (slice.isNotEmpty) {
        result.add(
          EpubInlineSpan(text: slice, isItalic: s.isItalic, isBold: s.isBold),
        );
      }
    }
    return result;
  }

  /// Enforces French non-breaking spaces around guillemets and high punctuation
  /// (`«\u00A0...\u202F»`, `\u202F:`, `\u202F;`, `\u202F!`, `\u202F?`) so
  /// punctuation never orphans onto the start of the next line.
  static String formatFrenchTypography(String text) {
    var s = text;
    // Non-breaking space after opening guillemet «
    s = s.replaceAllMapped(RegExp(r'« +'), (_) => '«\u00A0');
    // Narrow non-breaking space before closing guillemet and high French punctuation
    s = s.replaceAllMapped(
      RegExp(r'(?<=[^\s\u00A0\u202F]) +([»:;!?])'),
      (m) => '\u202F${m.group(1)}',
    );
    return s;
  }

  static String decodeHtmlEntities(String input) {
    var s = input
        .replaceAll('&nbsp;', '\u00A0')
        .replaceAll('&#160;', '\u00A0')
        .replaceAll('&amp;', '&')
        .replaceAll('&lt;', '<')
        .replaceAll('&gt;', '>')
        .replaceAll('&quot;', '"')
        .replaceAll('&#39;', "'")
        .replaceAll('&apos;', "'")
        .replaceAll('&rsquo;', '’')
        .replaceAll('&lsquo;', '‘')
        .replaceAll('&rdquo;', '”')
        .replaceAll('&ldquo;', '“')
        .replaceAll('&laquo;', '«')
        .replaceAll('&raquo;', '»')
        .replaceAll('&hellip;', '…')
        .replaceAll('&mdash;', '—')
        .replaceAll('&ndash;', '–')
        .replaceAll('&oelig;', 'œ')
        .replaceAll('&OElig;', 'Œ')
        .replaceAll('&eacute;', 'é')
        .replaceAll('&egrave;', 'è')
        .replaceAll('&ecirc;', 'ê')
        .replaceAll('&agrave;', 'à')
        .replaceAll('&acirc;', 'â')
        .replaceAll('&ccedil;', 'ç')
        .replaceAll('&icirc;', 'î')
        .replaceAll('&ocirc;', 'ô')
        .replaceAll('&ugrave;', 'ù')
        .replaceAll('&ucirc;', 'û');

    s = s.replaceAllMapped(RegExp(r'&#x([0-9a-fA-F]+);'), (m) {
      final code = int.tryParse(m.group(1)!, radix: 16);
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    });
    s = s.replaceAllMapped(RegExp(r'&#(\d+);'), (m) {
      final code = int.tryParse(m.group(1)!);
      return code != null ? String.fromCharCode(code) : m.group(0)!;
    });
    return s;
  }

  static Map<String, String> _parseNcxTitles(
    Map<String, ArchiveFile> files,
    Map<String, String> manifestHref,
    Map<String, String> manifestType,
  ) {
    final titles = <String, String>{};
    final ncxPath = manifestType.entries
        .where(
          (e) =>
              e.value.contains('dtbncx') ||
              (manifestHref[e.key] ?? '').endsWith('.ncx'),
        )
        .map((e) => manifestHref[e.key]!)
        .firstOrNull;
    if (ncxPath == null || !files.containsKey(ncxPath)) return titles;

    try {
      final ncxDir = _dirname(ncxPath);
      final doc = XmlDocument.parse(_readUtf8(files[ncxPath]!));
      for (final point in doc.descendants.whereType<XmlElement>()) {
        if (point.name.local != 'navPoint') continue;
        final label = point.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'text')
            .firstOrNull
            ?.innerText
            .trim();
        final src = point.descendants
            .whereType<XmlElement>()
            .where((e) => e.name.local == 'content')
            .firstOrNull
            ?.getAttribute('src');
        if (label != null &&
            label.isNotEmpty &&
            src != null &&
            src.isNotEmpty) {
          final cleanSrc = src.split('#').first;
          final resolved = _resolvePath(ncxDir, Uri.decodeFull(cleanSrc));
          titles.putIfAbsent(resolved, () => label);
        }
      }
    } catch (_) {}
    return titles;
  }

  static String? _findOpfPath(Map<String, ArchiveFile> files) {
    final container =
        files['meta-inf/container.xml'] ??
        files.entries
            .where((e) => e.key.toLowerCase() == 'meta-inf/container.xml')
            .map((e) => e.value)
            .firstOrNull;
    if (container != null) {
      try {
        final doc = XmlDocument.parse(_readUtf8(container));
        final rootfile = _findFirstByLocal(doc, 'rootfile');
        final fullPath = rootfile?.getAttribute('full-path');
        if (fullPath != null && fullPath.isNotEmpty) {
          return _normalizeZipPath(fullPath);
        }
      } catch (_) {}
    }
    return files.keys
        .where((k) => k.toLowerCase().endsWith('.opf'))
        .firstOrNull;
  }

  static XmlElement? _findFirstByLocal(XmlNode root, String local) {
    for (final el in root.descendants.whereType<XmlElement>()) {
      if (el.name.local == local) return el;
    }
    return null;
  }

  static String _readUtf8(ArchiveFile file) {
    return utf8.decode(file.content, allowMalformed: true);
  }

  static String _normalizeZipPath(String p) =>
      p.replaceAll('\\', '/').replaceFirst(RegExp(r'^/+'), '');

  static String _dirname(String p) {
    final idx = p.lastIndexOf('/');
    return idx == -1 ? '' : p.substring(0, idx);
  }

  static String _resolvePath(String baseDir, String rel) {
    final cleanRel = _normalizeZipPath(rel);
    if (baseDir.isEmpty) return cleanRel;
    final segments = <String>[...baseDir.split('/'), ...cleanRel.split('/')];
    final normalized = <String>[];
    for (final seg in segments) {
      if (seg.isEmpty || seg == '.') continue;
      if (seg == '..') {
        if (normalized.isNotEmpty) normalized.removeLast();
      } else {
        normalized.add(seg);
      }
    }
    return normalized.join('/');
  }
}
