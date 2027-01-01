import 'dart:async';
import 'dart:io';
import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import '../models/book.dart';
import '../models/epub_reader_settings.dart';
import '../models/vocab_item.dart';
import '../services/book_library_service.dart';
import '../services/dictionary_service.dart';
import '../services/epub_paginator.dart';
import '../services/epub_parser.dart';
import '../services/progress_service.dart';
import '../services/vocab_service.dart';
import 'epub_reader_settings_sheet.dart';
import 'save_vocab_sheet.dart';
import 'tappable_french_text.dart';
import 'word_lookup_sheet.dart';

class EpubReaderPage extends StatefulWidget {
  final BookItem book;
  final BookLibraryService bookLibraryService;
  final DictionaryService dictionaryService;
  final VocabService vocabService;
  final ProgressService progressService;

  const EpubReaderPage({
    super.key,
    required this.book,
    required this.bookLibraryService,
    required this.dictionaryService,
    required this.vocabService,
    required this.progressService,
  });

  @override
  State<EpubReaderPage> createState() => _EpubReaderPageState();
}

class _EpubReaderPageState extends State<EpubReaderPage>
    with WidgetsBindingObserver {
  final GlobalKey<ScaffoldState> _scaffoldKey = GlobalKey<ScaffoldState>();
  final GlobalKey _viewportKey = GlobalKey();
  final Key _centerKey = const ValueKey<String>('epub_center_sliver');
  final ScrollController _scrollController = ScrollController();

  final Map<int, BuildContext> _mountedBlockContexts = {};
  PageController? _pageController;
  Timer? _saveDebounceTimer;

  late BookItem _bookSnapshot;
  late EpubReaderSettings _settings;

  ParsedEpub? _epub;
  String? _error;
  bool _loading = true;
  bool _hasRestored = false;
  bool _chromeVisible = false;

  int _chapterIndex = 0;
  int _anchorBlockIndex = 0;
  int _currentBlockIndex = 0;
  int _currentCharOffset = 0;
  double _chapterProgress = 0.0;
  int _scrollResetEpoch = 0;

  // Paginated cache
  List<EpubPage> _cachedPages = const [];
  String _cachedPaginationKey = '';
  int _currentPageIndex = 0;
  bool _pendingStartAtLastPage = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bookSnapshot =
        widget.bookLibraryService.findById(widget.book.id) ?? widget.book;
    _settings = widget.progressService.epubReaderSettings;
    _chapterIndex = _bookSnapshot.lastChapterIndex;
    _currentBlockIndex = _bookSnapshot.lastBlockIndex;
    _currentCharOffset = _bookSnapshot.lastCharOffset;
    _chapterProgress = _bookSnapshot.chapterProgress;
    _loadBook();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.inactive ||
        state == AppLifecycleState.paused ||
        state == AppLifecycleState.detached ||
        state == AppLifecycleState.hidden) {
      _flushProgressNow();
    }
  }

  @override
  void dispose() {
    _saveDebounceTimer?.cancel();
    WidgetsBinding.instance.removeObserver(this);
    _flushProgressNow();
    _scrollController.dispose();
    _pageController?.dispose();
    super.dispose();
  }

  Future<void> _loadBook() async {
    try {
      final bytes = await File(_bookSnapshot.filePath).readAsBytes();
      final parsed = EpubParser.parseBytes(
        bytes,
        fallbackTitle: _bookSnapshot.title,
      );
      final clampedChapter = _chapterIndex.clamp(0, parsed.chapters.length - 1);
      final chapter = parsed.chapters[clampedChapter];
      final maxBlock =
          chapter.blocks.isNotEmpty ? chapter.blocks.length - 1 : 0;
      final savedSameChapter = clampedChapter == _bookSnapshot.lastChapterIndex;
      final restoredBlock = savedSameChapter
          ? _bookSnapshot.lastBlockIndex.clamp(0, maxBlock)
          : 0;
      final restoredChar = savedSameChapter ? _bookSnapshot.lastCharOffset : 0;
      final restoredProgress =
          savedSameChapter ? _bookSnapshot.chapterProgress.clamp(0.0, 1.0) : 0.0;

      if (!mounted) return;
      setState(() {
        _epub = parsed;
        _chapterIndex = clampedChapter;
        _anchorBlockIndex = restoredBlock;
        _currentBlockIndex = restoredBlock;
        _currentCharOffset = restoredChar;
        _chapterProgress = restoredProgress;
        _cachedPaginationKey = '';
        _loading = false;
      });

      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted) return;
        if (_settings.readingMode == EpubReadingMode.scroll) {
          _applyInitialScrollOffset(
            chapter: chapter,
            restoredBlock: restoredBlock,
            restoredChar: restoredChar,
            legacyScrollOffset:
                savedSameChapter ? _bookSnapshot.lastScrollOffset : 0.0,
          );
        }
        _hasRestored = true;
      });
    } catch (e) {
      if (mounted) {
        setState(() {
          _error = e.toString();
          _loading = false;
        });
      }
    }
  }

  void _applyInitialScrollOffset({
    required EpubChapter chapter,
    required int restoredBlock,
    required int restoredChar,
    required double legacyScrollOffset,
  }) {
    if (!_scrollController.hasClients) return;
    final pos = _scrollController.position;

    // One-time fallback for books last saved under DB v1 (raw pixel offset only).
    if (restoredBlock == 0 && restoredChar == 0 && legacyScrollOffset > 0) {
      _scrollController.jumpTo(
        legacyScrollOffset.clamp(pos.minScrollExtent, pos.maxScrollExtent),
      );
      return;
    }

    if (restoredChar > 0 && restoredBlock < chapter.blocks.length) {
      final blockText = chapter.blocks[restoredBlock].text;
      final ctx = _mountedBlockContexts[restoredBlock];
      if (ctx != null && blockText.isNotEmpty) {
        final renderObj = ctx.findRenderObject();
        if (renderObj is RenderBox && renderObj.hasSize) {
          final frac = (restoredChar / blockText.length).clamp(0.0, 0.95);
          final target = (renderObj.size.height * frac)
              .clamp(pos.minScrollExtent, pos.maxScrollExtent);
          _scrollController.jumpTo(target);
        }
      }
    }
  }

  void _scheduleScrollSave() {
    if (!_hasRestored) return;
    _saveDebounceTimer?.cancel();
    _saveDebounceTimer = Timer(
      const Duration(milliseconds: 1200),
      _captureAndPersistScrollProgress,
    );
  }

  void _flushProgressNow() {
    _saveDebounceTimer?.cancel();
    if (!_hasRestored || _epub == null) return;
    if (_settings.readingMode == EpubReadingMode.scroll) {
      _captureAndPersistScrollProgress(updateState: false);
    } else {
      _persistCurrentAnchor();
    }
  }

  void _captureAndPersistScrollProgress({bool updateState = true}) {
    final epub = _epub;
    if (!_hasRestored || epub == null || _chapterIndex >= epub.chapters.length) {
      return;
    }
    if (!_scrollController.hasClients) {
      _persistCurrentAnchor();
      return;
    }

    final chapter = epub.chapters[_chapterIndex];
    final blocks = chapter.blocks;
    if (blocks.isEmpty) {
      _persistCurrentAnchor();
      return;
    }

    final viewportRender = _viewportKey.currentContext?.findRenderObject();
    if (viewportRender is! RenderBox || !viewportRender.hasSize) {
      _persistCurrentAnchor();
      return;
    }

    final viewportTop = viewportRender.localToGlobal(Offset.zero).dy;
    int? chosenIndex;
    double chosenTop = 0.0;
    double chosenHeight = 1.0;

    int? firstBelowIndex;
    double firstBelowTop = double.infinity;
    double firstBelowHeight = 1.0;

    final staleKeys = <int>[];
    _mountedBlockContexts.forEach((index, ctx) {
      if (!ctx.mounted) {
        staleKeys.add(index);
        return;
      }
      final ro = ctx.findRenderObject();
      if (ro is! RenderBox || !ro.hasSize) return;
      final top = ro.localToGlobal(Offset.zero).dy;
      final bottom = top + ro.size.height;

      if (top <= viewportTop + 1.0 && bottom > viewportTop + 1.0) {
        final currentChosen = chosenIndex;
        if (currentChosen == null || index < currentChosen) {
          chosenIndex = index;
          chosenTop = top;
          chosenHeight = ro.size.height;
        }
      } else if (top >= viewportTop && top < firstBelowTop) {
        firstBelowIndex = index;
        firstBelowTop = top;
        firstBelowHeight = ro.size.height;
      }
    });
    for (final k in staleKeys) {
      _mountedBlockContexts.remove(k);
    }

    final blockIdx = (chosenIndex ?? firstBelowIndex ?? _currentBlockIndex)
        .clamp(0, blocks.length - 1);
    final boxTop = chosenIndex != null ? chosenTop : firstBelowTop;
    final boxHeight = chosenIndex != null ? chosenHeight : firstBelowHeight;

    final intraFraction = (chosenIndex != null && boxHeight > 0)
        ? ((viewportTop - boxTop) / boxHeight).clamp(0.0, 0.98)
        : 0.0;

    final blockLen = blocks[blockIdx].text.length;
    final charOffset = blockLen > 0 ? (intraFraction * blockLen).round() : 0;

    var progress = ((blockIdx + intraFraction) / blocks.length).clamp(0.0, 1.0);
    final pos = _scrollController.position;
    if (pos.extentAfter < 24.0) {
      progress = 1.0;
    }

    final changed = blockIdx != _currentBlockIndex ||
        charOffset != _currentCharOffset ||
        (progress - _chapterProgress).abs() > 0.005;

    _currentBlockIndex = blockIdx;
    _currentCharOffset = charOffset;
    _chapterProgress = progress;

    if (updateState && changed && mounted) {
      setState(() {});
    }
    _persistCurrentAnchor();
  }

  void _persistCurrentAnchor() {
    final epub = _epub;
    if (epub == null) return;
    final scrollOffset =
        (_scrollController.hasClients && _scrollController.position.hasPixels)
            ? math.max(0.0, _scrollController.offset)
            : _bookSnapshot.lastScrollOffset;
    widget.bookLibraryService.updateEpubProgress(
      bookId: _bookSnapshot.id,
      chapterIndex: _chapterIndex,
      scrollOffset: scrollOffset,
      totalChapters: epub.chapters.length,
      blockIndex: _currentBlockIndex,
      charOffset: _currentCharOffset,
      chapterProgress: _chapterProgress,
    );
  }

  void _goToChapter(int index, {bool startAtLastPage = false}) {
    final epub = _epub;
    if (epub == null) return;
    final next = index.clamp(0, epub.chapters.length - 1);
    if (next == _chapterIndex && !startAtLastPage) return;

    _saveDebounceTimer?.cancel();
    _mountedBlockContexts.clear();

    setState(() {
      _chapterIndex = next;
      _anchorBlockIndex = 0;
      _currentBlockIndex = 0;
      _currentCharOffset = 0;
      _chapterProgress = 0.0;
      _currentPageIndex = 0;
      _pendingStartAtLastPage = startAtLastPage;
      _cachedPaginationKey = '';
      _scrollResetEpoch++;
    });

    if (_settings.readingMode == EpubReadingMode.scroll) {
      _persistCurrentAnchor();
    } else if (!startAtLastPage) {
      _persistCurrentAnchor();
    }
  }

  void _updateSettings(EpubReaderSettings next) {
    final prevMode = _settings.readingMode;
    if (prevMode != next.readingMode) {
      // Preserve exact anchor line before swapping layout engines.
      if (prevMode == EpubReadingMode.scroll) {
        _captureAndPersistScrollProgress(updateState: false);
      }
      _mountedBlockContexts.clear();
      _anchorBlockIndex = _currentBlockIndex;
      _scrollResetEpoch++;
      _cachedPaginationKey = '';
    }

    setState(() => _settings = next);
    widget.progressService.saveEpubReaderSettings(next);

    if (prevMode == EpubReadingMode.paginated &&
        next.readingMode == EpubReadingMode.scroll) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (!mounted || _epub == null) return;
        final chapter = _epub!.chapters[_chapterIndex];
        _applyInitialScrollOffset(
          chapter: chapter,
          restoredBlock: _currentBlockIndex,
          restoredChar: _currentCharOffset,
          legacyScrollOffset: 0.0,
        );
      });
    }
  }

  void _openSettingsSheet(EpubReaderPalette palette) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      backgroundColor: Colors.transparent,
      builder: (_) => StatefulBuilder(
        builder: (ctx, setSheetState) {
          final currentPalette = EpubReaderPalette.resolve(
            _settings.theme,
            Theme.of(context).brightness,
          );
          return EpubReaderSettingsSheet(
            settings: _settings,
            palette: currentPalette,
            onChanged: (updated) {
              _updateSettings(updated);
              setSheetState(() {});
            },
          );
        },
      ),
    );
  }

  void _toggleChrome() {
    setState(() => _chromeVisible = !_chromeVisible);
  }

  void _dismissHint() {
    _updateSettings(_settings.copyWith(hintDismissed: true));
  }

  void _turnPageBy(int delta) {
    final pages = _cachedPages;
    final ctrl = _pageController;
    if (pages.isEmpty || ctrl == null || !ctrl.hasClients) return;

    final target = _currentPageIndex + delta;
    if (target >= 0 && target < pages.length) {
      ctrl.animateToPage(
        target,
        duration: const Duration(milliseconds: 220),
        curve: Curves.easeOutCubic,
      );
    } else if (delta > 0 &&
        _epub != null &&
        _chapterIndex < _epub!.chapters.length - 1) {
      _goToChapter(_chapterIndex + 1);
    } else if (delta < 0 && _chapterIndex > 0) {
      _goToChapter(_chapterIndex - 1, startAtLastPage: true);
    }
  }

  void _lookupWord(String word, String sentence, String chapterTitle) {
    showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => WordLookupSheet(
        rawWord: word,
        contextSentence: sentence,
        sourceType: VocabSourceType.epub,
        sourceTitle: _bookSnapshot.title,
        sourceLocation: chapterTitle,
        dictionaryService: widget.dictionaryService,
        vocabService: widget.vocabService,
      ),
    );
  }

  void _saveParagraph(String paragraph, String chapterTitle) {
    showModalBottomSheet<bool>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      backgroundColor: Colors.transparent,
      builder: (_) => SaveVocabSheet(
        vocabService: widget.vocabService,
        initialTerm: paragraph,
        initialContextSentence: paragraph,
        sourceType: VocabSourceType.epub,
        sourceTitle: _bookSnapshot.title,
        sourceLocation: chapterTitle,
      ),
    );
  }

  Widget _buildBlockWidget({
    required EpubBlock block,
    required EpubBlock? prevBlock,
    required String chapterTitle,
    required EpubReaderPalette palette,
    List<EpubInlineSpan>? overrideSpans,
    double? overrideIndent,
    EdgeInsets? overridePadding,
    String? fullContextText,
    int contextCharOffset = 0,
  }) {
    final style =
        EpubPaginator.buildBlockTextStyle(block, _settings, palette.text);
    final align = EpubPaginator.blockTextAlign(block, _settings);
    final indent = overrideIndent ??
        EpubPaginator.blockIndent(block, prevBlock, _settings);
    final pad = overridePadding ??
        EpubPaginator.blockPadding(block, prevBlock, _settings);

    Widget textWidget = TappableFrenchText(
      text: overrideSpans != null
          ? overrideSpans.map((s) => s.text).join()
          : block.text,
      style: style,
      textAlign: align,
      styledSpans: overrideSpans ?? block.effectiveSpans,
      firstLineIndent: indent,
      fullContextText: fullContextText ?? block.text,
      contextCharOffset: contextCharOffset,
      onTapWord: (word, sentence) => _lookupWord(word, sentence, chapterTitle),
    );

    if (block.type == EpubBlockType.blockquote) {
      textWidget = Container(
        padding: const EdgeInsets.only(left: 14, right: 10, top: 4, bottom: 4),
        decoration: BoxDecoration(
          border: Border(
            left: BorderSide(color: palette.blockquoteBorder, width: 2.5),
          ),
        ),
        child: textWidget,
      );
    } else if (block.type == EpubBlockType.listItem) {
      textWidget = Row(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          Padding(
            padding: EdgeInsets.only(
              right: 8,
              top: style.fontSize != null ? style.fontSize! * 0.08 : 2,
            ),
            child: Text(
              '•',
              style: style.copyWith(color: palette.secondaryText),
            ),
          ),
          Expanded(child: textWidget),
        ],
      );
    }

    return Padding(
      padding: pad,
      child: GestureDetector(
        onLongPress: () => _saveParagraph(block.text, chapterTitle),
        child: textWidget,
      ),
    );
  }

  Widget _buildEndOfChapterCard(EpubChapter chapter, EpubReaderPalette palette) {
    final epub = _epub!;
    final hasNext = _chapterIndex < epub.chapters.length - 1;
    return Padding(
      padding: const EdgeInsets.fromLTRB(0, 28, 0, 48),
      child: Container(
        padding: const EdgeInsets.all(20),
        decoration: BoxDecoration(
          color: palette.chromeBg,
          borderRadius: BorderRadius.circular(16),
          border: Border.all(color: palette.divider),
        ),
        child: Column(
          children: [
            Text(
              hasNext ? 'End of Chapter ${_chapterIndex + 1}' : 'End of Book',
              style: TextStyle(
                color: palette.secondaryText,
                fontSize: 12,
                fontWeight: FontWeight.w700,
                letterSpacing: 0.6,
              ),
            ),
            const SizedBox(height: 6),
            Text(
              hasNext ? epub.chapters[_chapterIndex + 1].title : epub.title,
              textAlign: TextAlign.center,
              maxLines: 2,
              overflow: TextOverflow.ellipsis,
              style: TextStyle(
                color: palette.text,
                fontFamily: _settings.fontFamily.fontFamily,
                fontSize: 17,
                fontWeight: FontWeight.w700,
              ),
            ),
            if (hasNext) ...[
              const SizedBox(height: 14),
              FilledButton.icon(
                onPressed: () => _goToChapter(_chapterIndex + 1),
                style: FilledButton.styleFrom(
                  backgroundColor: palette.accent,
                  foregroundColor: palette.brightness == Brightness.dark
                      ? const Color(0xFF101318)
                      : Colors.white,
                ),
                icon: const Icon(Icons.arrow_forward_rounded, size: 18),
                label: const Text(
                  'Next Chapter',
                  style: TextStyle(fontWeight: FontWeight.w800),
                ),
              ),
            ],
          ],
        ),
      ),
    );
  }

  Widget _buildScrollReader(EpubChapter chapter, EpubReaderPalette palette) {
    final blocks = chapter.blocks;
    final clampedAnchor =
        blocks.isEmpty ? 0 : _anchorBlockIndex.clamp(0, blocks.length - 1);
    final hPad = _settings.horizontalMargin;

    return NotificationListener<ScrollNotification>(
      onNotification: (notification) {
        if (notification is ScrollUpdateNotification) {
          _scheduleScrollSave();
        } else if (notification is ScrollEndNotification) {
          _saveDebounceTimer?.cancel();
          _captureAndPersistScrollProgress();
        }
        return false;
      },
      child: GestureDetector(
        behavior: HitTestBehavior.translucent,
        onTap: _toggleChrome,
        child: LayoutBuilder(
          builder: (context, constraints) {
            const maxColWidth = 640.0;
            final extraSide = math.max(
              0.0,
              (constraints.maxWidth - maxColWidth) / 2,
            );
            final sidePad = extraSide + hPad;

            return CustomScrollView(
              key: ValueKey<String>(
                'scroll_${_chapterIndex}_${clampedAnchor}_$_scrollResetEpoch',
              ),
              controller: _scrollController,
              center: _centerKey,
              slivers: [
                if (clampedAnchor > 0)
                  SliverPadding(
                    padding: EdgeInsets.fromLTRB(sidePad, 12, sidePad, 0),
                    sliver: SliverList.builder(
                      itemCount: clampedAnchor,
                      itemBuilder: (context, revIdx) {
                        final blockIdx = clampedAnchor - 1 - revIdx;
                        final block = blocks[blockIdx];
                        final prev = blockIdx > 0 ? blocks[blockIdx - 1] : null;
                        return _TrackedBlock(
                          blockIndex: blockIdx,
                          registry: _mountedBlockContexts,
                          child: _buildBlockWidget(
                            block: block,
                            prevBlock: prev,
                            chapterTitle: chapter.title,
                            palette: palette,
                          ),
                        );
                      },
                    ),
                  ),
                SliverPadding(
                  key: _centerKey,
                  padding: EdgeInsets.fromLTRB(
                    sidePad,
                    clampedAnchor > 0 ? 0 : 12,
                    sidePad,
                    0,
                  ),
                  sliver: SliverList.builder(
                    itemCount: blocks.length - clampedAnchor,
                    itemBuilder: (context, relIdx) {
                      final blockIdx = clampedAnchor + relIdx;
                      final block = blocks[blockIdx];
                      final prev = blockIdx > 0 ? blocks[blockIdx - 1] : null;
                      return _TrackedBlock(
                        blockIndex: blockIdx,
                        registry: _mountedBlockContexts,
                        child: _buildBlockWidget(
                          block: block,
                          prevBlock: prev,
                          chapterTitle: chapter.title,
                          palette: palette,
                        ),
                      );
                    },
                  ),
                ),
                SliverPadding(
                  padding: EdgeInsets.symmetric(horizontal: sidePad),
                  sliver: SliverToBoxAdapter(
                    child: _buildEndOfChapterCard(chapter, palette),
                  ),
                ),
              ],
            );
          },
        ),
      ),
    );
  }

  Widget _buildPaginatedReader(EpubChapter chapter, EpubReaderPalette palette) {
    final textScale = MediaQuery.textScalerOf(context).scale(1.0);

    return LayoutBuilder(
      builder: (context, constraints) {
        final colWidth = math.min(constraints.maxWidth, 640.0);
        final contentWidth =
            (colWidth - _settings.horizontalMargin * 2).clamp(60.0, 640.0);
        const verticalPad = 12.0;
        final contentHeight =
            (constraints.maxHeight - verticalPad * 2).clamp(80.0, 4000.0);

        final pKey = [
          _chapterIndex,
          contentWidth.round(),
          contentHeight.round(),
          _settings.hashCode,
          (textScale * 100).round(),
        ].join('|');

        if (_cachedPaginationKey != pKey) {
          _cachedPages = EpubPaginator.paginateChapter(
            chapter: chapter,
            contentWidth: contentWidth,
            contentHeight: contentHeight,
            settings: _settings,
            textScaleFactor: textScale,
          );
          _cachedPaginationKey = pKey;

          final targetPage = _pendingStartAtLastPage
              ? math.max(0, _cachedPages.length - 1)
              : EpubPaginator.pageIndexForAnchor(
                  _cachedPages,
                  _currentBlockIndex,
                  _currentCharOffset,
                );
          _pendingStartAtLastPage = false;
          _currentPageIndex = targetPage;

          final oldCtrl = _pageController;
          _pageController = PageController(initialPage: targetPage);
          if (oldCtrl != null) {
            WidgetsBinding.instance.addPostFrameCallback((_) => oldCtrl.dispose());
          }

          if (_cachedPages.isNotEmpty) {
            final firstSlice = _cachedPages[targetPage].slices.firstOrNull;
            if (firstSlice != null) {
              _currentBlockIndex = firstSlice.blockIndex;
              _currentCharOffset = firstSlice.startChar;
            }
            _chapterProgress = _cachedPages.length <= 1
                ? 1.0
                : ((targetPage + 1) / _cachedPages.length).clamp(0.0, 1.0);
            WidgetsBinding.instance.addPostFrameCallback((_) {
              if (mounted) {
                _persistCurrentAnchor();
                setState(() {});
              }
            });
          }
        }

        final pages = _cachedPages;
        final sidePad = math.max(
          0.0,
          (constraints.maxWidth - colWidth) / 2,
        ) +
            _settings.horizontalMargin;
        final tapZoneWidth = (constraints.maxWidth * 0.14).clamp(32.0, 72.0);

        return Stack(
          children: [
            GestureDetector(
              behavior: HitTestBehavior.translucent,
              onTap: _toggleChrome,
              child: PageView.builder(
                key: ValueKey<String>('pages_$pKey'),
                controller: _pageController,
                itemCount: pages.length,
                onPageChanged: (pageIdx) {
                  final page = pages[pageIdx];
                  final firstSlice = page.slices.firstOrNull;
                  setState(() {
                    _currentPageIndex = pageIdx;
                    if (firstSlice != null) {
                      _currentBlockIndex = firstSlice.blockIndex;
                      _currentCharOffset = firstSlice.startChar;
                    }
                    _chapterProgress = pages.length <= 1
                        ? 1.0
                        : ((pageIdx + 1) / pages.length).clamp(0.0, 1.0);
                  });
                  _persistCurrentAnchor();
                },
                itemBuilder: (context, pageIdx) {
                  final page = pages[pageIdx];
                  return Padding(
                    padding: EdgeInsets.symmetric(
                      horizontal: sidePad,
                      vertical: verticalPad,
                    ),
                    child: Column(
                      crossAxisAlignment: CrossAxisAlignment.stretch,
                      children: [
                        for (final slice in page.slices)
                          _buildPaginatedSlice(chapter, slice, palette),
                      ],
                    ),
                  );
                },
              ),
            ),
            // Outer margin tap zones for Kobo-style page turning without blocking words
            Positioned(
              left: 0,
              top: 0,
              bottom: 0,
              width: tapZoneWidth,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => _turnPageBy(-1),
              ),
            ),
            Positioned(
              right: 0,
              top: 0,
              bottom: 0,
              width: tapZoneWidth,
              child: GestureDetector(
                behavior: HitTestBehavior.translucent,
                onTap: () => _turnPageBy(1),
              ),
            ),
          ],
        );
      },
    );
  }

  Widget _buildPaginatedSlice(
    EpubChapter chapter,
    EpubPageSlice slice,
    EpubReaderPalette palette,
  ) {
    final block = chapter.blocks[slice.blockIndex];
    final prev =
        slice.blockIndex > 0 ? chapter.blocks[slice.blockIndex - 1] : null;
    final fullPad = EpubPaginator.blockPadding(block, prev, _settings);
    final indent = slice.isContinuation
        ? 0.0
        : EpubPaginator.blockIndent(block, prev, _settings);
    final spans = EpubPaginator.sliceInlineSpans(
      block,
      slice.startChar,
      slice.endChar,
    );

    return _buildBlockWidget(
      block: block,
      prevBlock: prev,
      chapterTitle: chapter.title,
      palette: palette,
      overrideSpans: spans,
      overrideIndent: indent,
      overridePadding: EdgeInsets.only(
        top: slice.isContinuation ? 0.0 : fullPad.top,
        bottom: fullPad.bottom,
      ),
      fullContextText: block.text,
      contextCharOffset: slice.startChar,
    );
  }

  @override
  Widget build(BuildContext context) {
    final palette = EpubReaderPalette.resolve(
      _settings.theme,
      Theme.of(context).brightness,
    );
    final epub = _epub;
    final currentChapter =
        (epub != null && _chapterIndex < epub.chapters.length)
            ? epub.chapters[_chapterIndex]
            : null;
    final totalChapters = epub?.chapters.length ?? 0;
    final bookPercent = totalChapters > 0
        ? (((_chapterIndex + _chapterProgress.clamp(0.0, 1.0)) / totalChapters) *
                100)
            .round()
            .clamp(0, 100)
        : 0;

    return Scaffold(
      key: _scaffoldKey,
      backgroundColor: palette.background,
      drawer: epub == null
          ? null
          : Drawer(
              backgroundColor: palette.chromeBg,
              child: SafeArea(
                child: Column(
                  crossAxisAlignment: CrossAxisAlignment.start,
                  children: [
                    Padding(
                      padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        children: [
                          Text(
                            epub.title,
                            style: TextStyle(
                              color: palette.text,
                              fontFamily: _settings.fontFamily.fontFamily,
                              fontWeight: FontWeight.w800,
                              fontSize: 17,
                            ),
                          ),
                          if (epub.author.isNotEmpty)
                            Padding(
                              padding: const EdgeInsets.only(top: 2),
                              child: Text(
                                epub.author,
                                style: TextStyle(
                                  color: palette.secondaryText,
                                  fontSize: 12.5,
                                ),
                              ),
                            ),
                        ],
                      ),
                    ),
                    Divider(color: palette.divider, height: 1),
                    Expanded(
                      child: ListView.builder(
                        itemCount: epub.chapters.length,
                        itemBuilder: (ctx, i) {
                          final selected = i == _chapterIndex;
                          return ListTile(
                            selected: selected,
                            selectedTileColor:
                                palette.accent.withValues(alpha: 0.12),
                            leading: Text(
                              '${i + 1}',
                              style: TextStyle(
                                color: selected
                                    ? palette.accent
                                    : palette.secondaryText,
                                fontWeight: FontWeight.w700,
                              ),
                            ),
                            title: Text(
                              epub.chapters[i].title,
                              maxLines: 2,
                              overflow: TextOverflow.ellipsis,
                              style: TextStyle(
                                color: selected ? palette.accent : palette.text,
                                fontWeight: selected
                                    ? FontWeight.w800
                                    : FontWeight.w500,
                              ),
                            ),
                            onTap: () {
                              Navigator.pop(ctx);
                              _goToChapter(i);
                            },
                          );
                        },
                      ),
                    ),
                  ],
                ),
              ),
            ),
      body: _loading
          ? Center(
              child: CircularProgressIndicator(color: palette.accent),
            )
          : _error != null
              ? SafeArea(
                  child: Center(
                    child: Padding(
                      padding: const EdgeInsets.all(24),
                      child: Column(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          Text(
                            'Could not open EPUB:\n$_error',
                            textAlign: TextAlign.center,
                            style: TextStyle(color: palette.text),
                          ),
                          const SizedBox(height: 16),
                          FilledButton(
                            onPressed: () => Navigator.of(context).pop(),
                            child: const Text('Back'),
                          ),
                        ],
                      ),
                    ),
                  ),
                )
              : currentChapter == null
                  ? Center(
                      child: Text(
                        'Empty chapter',
                        style: TextStyle(color: palette.secondaryText),
                      ),
                    )
                  : Stack(
                      children: [
                        // Main Full-Viewport Reading Surface
                        SafeArea(
                          child: Column(
                            children: [
                              // Minimal Kobo Header (tap to toggle chrome)
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: _toggleChrome,
                                child: Container(
                                  width: double.infinity,
                                  height: 30,
                                  padding: const EdgeInsets.symmetric(
                                    horizontal: 20,
                                  ),
                                  alignment: Alignment.center,
                                  child: Text(
                                    currentChapter.title,
                                    maxLines: 1,
                                    overflow: TextOverflow.ellipsis,
                                    style: TextStyle(
                                      color: palette.secondaryText
                                          .withValues(alpha: 0.8),
                                      fontSize: 11.5,
                                      fontWeight: FontWeight.w600,
                                      letterSpacing: 0.2,
                                    ),
                                  ),
                                ),
                              ),

                              // Dismissible First-Time Hint Banner
                              if (!_settings.hintDismissed)
                                Container(
                                  width: double.infinity,
                                  padding: const EdgeInsets.fromLTRB(
                                    16,
                                    4,
                                    8,
                                    4,
                                  ),
                                  decoration: BoxDecoration(
                                    color: palette.chromeBg,
                                    border: Border.symmetric(
                                      horizontal: BorderSide(
                                        color: palette.divider,
                                        width: 0.6,
                                      ),
                                    ),
                                  ),
                                  child: Row(
                                    children: [
                                      Expanded(
                                        child: Text(
                                          'Tap any word for definition • Long-press to save • Tap margins for menu',
                                          style: TextStyle(
                                            color: palette.secondaryText,
                                            fontSize: 11,
                                          ),
                                        ),
                                      ),
                                      IconButton(
                                        visualDensity: VisualDensity.compact,
                                        iconSize: 16,
                                        tooltip: 'Dismiss hint',
                                        icon: Icon(
                                          Icons.close_rounded,
                                          color: palette.secondaryText,
                                        ),
                                        onPressed: _dismissHint,
                                      ),
                                    ],
                                  ),
                                ),

                              // Reading Body (Scroll or Paginated)
                              Expanded(
                                child: Container(
                                  key: _viewportKey,
                                  child: _settings.readingMode ==
                                          EpubReadingMode.scroll
                                      ? _buildScrollReader(
                                          currentChapter,
                                          palette,
                                        )
                                      : _buildPaginatedReader(
                                          currentChapter,
                                          palette,
                                        ),
                                ),
                              ),

                              // Minimal Kobo Footer (tap to toggle chrome)
                              GestureDetector(
                                behavior: HitTestBehavior.opaque,
                                onTap: _toggleChrome,
                                child: SizedBox(
                                  width: double.infinity,
                                  height: 30,
                                  child: Column(
                                    mainAxisAlignment: MainAxisAlignment.end,
                                    children: [
                                      Padding(
                                        padding: const EdgeInsets.symmetric(
                                          horizontal: 20,
                                          vertical: 4,
                                        ),
                                        child: Row(
                                          children: [
                                            Text(
                                              _settings.readingMode ==
                                                          EpubReadingMode
                                                              .paginated &&
                                                      _cachedPages.isNotEmpty
                                                  ? 'Page ${_currentPageIndex + 1} of ${_cachedPages.length}'
                                                  : 'Ch. ${_chapterIndex + 1} of $totalChapters',
                                              style: TextStyle(
                                                color: palette.secondaryText
                                                    .withValues(alpha: 0.85),
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                            const Spacer(),
                                            Text(
                                              '$bookPercent%',
                                              style: TextStyle(
                                                color: palette.secondaryText
                                                    .withValues(alpha: 0.85),
                                                fontSize: 11,
                                                fontWeight: FontWeight.w600,
                                              ),
                                            ),
                                          ],
                                        ),
                                      ),
                                      LinearProgressIndicator(
                                        value: totalChapters > 0
                                            ? ((_chapterIndex +
                                                        _chapterProgress
                                                            .clamp(0.0, 1.0)) /
                                                    totalChapters)
                                                .clamp(0.0, 1.0)
                                            : 0.0,
                                        minHeight: 2,
                                        backgroundColor: palette.divider
                                            .withValues(alpha: 0.5),
                                        valueColor: AlwaysStoppedAnimation(
                                          palette.accent.withValues(alpha: 0.85),
                                        ),
                                      ),
                                    ],
                                  ),
                                ),
                              ),
                            ],
                          ),
                        ),

                        // Overlay Top Chrome Bar
                        Positioned(
                          top: 0,
                          left: 0,
                          right: 0,
                          child: IgnorePointer(
                            ignoring: !_chromeVisible,
                            child: AnimatedOpacity(
                              duration: const Duration(milliseconds: 180),
                              opacity: _chromeVisible ? 1.0 : 0.0,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: palette.chromeBg,
                                  border: Border(
                                    bottom: BorderSide(
                                      color: palette.divider,
                                      width: 0.8,
                                    ),
                                  ),
                                ),
                                child: SafeArea(
                                  bottom: false,
                                  child: SizedBox(
                                    height: 54,
                                    child: Row(
                                      children: [
                                        IconButton(
                                          tooltip: 'Back',
                                          icon: Icon(
                                            Icons.arrow_back_rounded,
                                            color: palette.text,
                                          ),
                                          onPressed: () =>
                                              Navigator.of(context).pop(),
                                        ),
                                        IconButton(
                                          tooltip: 'Chapters',
                                          icon: Icon(
                                            Icons.format_list_bulleted_rounded,
                                            color: palette.text,
                                          ),
                                          onPressed: () => _scaffoldKey
                                              .currentState
                                              ?.openDrawer(),
                                        ),
                                        Expanded(
                                          child: Column(
                                            mainAxisAlignment:
                                                MainAxisAlignment.center,
                                            crossAxisAlignment:
                                                CrossAxisAlignment.start,
                                            children: [
                                              Text(
                                                _bookSnapshot.title,
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: palette.text,
                                                  fontSize: 14.5,
                                                  fontWeight: FontWeight.w800,
                                                ),
                                              ),
                                              Text(
                                                '${currentChapter.title} (${_chapterIndex + 1}/$totalChapters)',
                                                maxLines: 1,
                                                overflow: TextOverflow.ellipsis,
                                                style: TextStyle(
                                                  color: palette.secondaryText,
                                                  fontSize: 11.5,
                                                ),
                                              ),
                                            ],
                                          ),
                                        ),
                                        Padding(
                                          padding:
                                              const EdgeInsets.only(right: 6),
                                          child: TextButton(
                                            onPressed: () =>
                                                _openSettingsSheet(palette),
                                            child: Text(
                                              'Aa',
                                              style: TextStyle(
                                                color: palette.accent,
                                                fontFamily: _settings
                                                    .fontFamily.fontFamily,
                                                fontSize: 17,
                                                fontWeight: FontWeight.w800,
                                              ),
                                            ),
                                          ),
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),

                        // Overlay Bottom Navigation / Scrubber Bar
                        Positioned(
                          bottom: 0,
                          left: 0,
                          right: 0,
                          child: IgnorePointer(
                            ignoring: !_chromeVisible,
                            child: AnimatedOpacity(
                              duration: const Duration(milliseconds: 180),
                              opacity: _chromeVisible ? 1.0 : 0.0,
                              child: Container(
                                decoration: BoxDecoration(
                                  color: palette.chromeBg,
                                  border: Border(
                                    top: BorderSide(
                                      color: palette.divider,
                                      width: 0.8,
                                    ),
                                  ),
                                ),
                                child: SafeArea(
                                  top: false,
                                  child: Padding(
                                    padding: const EdgeInsets.symmetric(
                                      horizontal: 10,
                                      vertical: 6,
                                    ),
                                    child: Column(
                                      mainAxisSize: MainAxisSize.min,
                                      children: [
                                        if (_settings.readingMode ==
                                                EpubReadingMode.paginated &&
                                            _cachedPages.length > 1)
                                          SliderTheme(
                                            data: SliderTheme.of(context)
                                                .copyWith(
                                              activeTrackColor: palette.accent,
                                              inactiveTrackColor:
                                                  palette.divider,
                                              thumbColor: palette.accent,
                                              trackHeight: 3,
                                            ),
                                            child: Slider(
                                              min: 0,
                                              max: (_cachedPages.length - 1)
                                                  .toDouble(),
                                              value: _currentPageIndex
                                                  .clamp(
                                                    0,
                                                    _cachedPages.length - 1,
                                                  )
                                                  .toDouble(),
                                              onChanged: (v) {
                                                final idx = v.round();
                                                _pageController?.jumpToPage(idx);
                                              },
                                            ),
                                          ),
                                        Row(
                                          children: [
                                            TextButton.icon(
                                              onPressed: _chapterIndex > 0
                                                  ? () => _goToChapter(
                                                        _chapterIndex - 1,
                                                      )
                                                  : null,
                                              icon: Icon(
                                                Icons.chevron_left_rounded,
                                                color: _chapterIndex > 0
                                                    ? palette.accent
                                                    : palette.secondaryText
                                                        .withValues(alpha: 0.4),
                                              ),
                                              label: Text(
                                                'Prev',
                                                style: TextStyle(
                                                  color: _chapterIndex > 0
                                                      ? palette.accent
                                                      : palette.secondaryText
                                                          .withValues(
                                                              alpha: 0.4),
                                                ),
                                              ),
                                            ),
                                            Expanded(
                                              child: Text(
                                                _settings.readingMode ==
                                                            EpubReadingMode
                                                                .paginated &&
                                                        _cachedPages.isNotEmpty
                                                    ? 'Ch. ${_chapterIndex + 1}/$totalChapters • p.${_currentPageIndex + 1}/${_cachedPages.length}'
                                                    : 'Chapter ${_chapterIndex + 1} of $totalChapters • $bookPercent%',
                                                textAlign: TextAlign.center,
                                                style: TextStyle(
                                                  color: palette.secondaryText,
                                                  fontWeight: FontWeight.w700,
                                                  fontSize: 12,
                                                ),
                                              ),
                                            ),
                                            TextButton.icon(
                                              onPressed: _chapterIndex <
                                                      totalChapters - 1
                                                  ? () => _goToChapter(
                                                        _chapterIndex + 1,
                                                      )
                                                  : null,
                                              icon: Icon(
                                                Icons.chevron_right_rounded,
                                                color: _chapterIndex <
                                                        totalChapters - 1
                                                    ? palette.accent
                                                    : palette.secondaryText
                                                        .withValues(alpha: 0.4),
                                              ),
                                              label: Text(
                                                'Next',
                                                style: TextStyle(
                                                  color: _chapterIndex <
                                                          totalChapters - 1
                                                      ? palette.accent
                                                      : palette.secondaryText
                                                          .withValues(
                                                              alpha: 0.4),
                                                ),
                                              ),
                                            ),
                                          ],
                                        ),
                                      ],
                                    ),
                                  ),
                                ),
                              ),
                            ),
                          ),
                        ),
                      ],
                    ),
    );
  }
}

/// Registers its [BuildContext] with [registry] while mounted so the reader
/// can inspect the rendered bounds of visible blocks without maintaining
/// a `GlobalKey` for every paragraph in a long chapter.
class _TrackedBlock extends StatefulWidget {
  final int blockIndex;
  final Map<int, BuildContext> registry;
  final Widget child;

  const _TrackedBlock({
    required this.blockIndex,
    required this.registry,
    required this.child,
  });

  @override
  State<_TrackedBlock> createState() => _TrackedBlockState();
}

class _TrackedBlockState extends State<_TrackedBlock> {
  @override
  void initState() {
    super.initState();
    widget.registry[widget.blockIndex] = context;
  }

  @override
  void didUpdateWidget(covariant _TrackedBlock oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.blockIndex != widget.blockIndex) {
      if (oldWidget.registry[oldWidget.blockIndex] == context) {
        oldWidget.registry.remove(oldWidget.blockIndex);
      }
      widget.registry[widget.blockIndex] = context;
    }
  }

  @override
  void dispose() {
    if (widget.registry[widget.blockIndex] == context) {
      widget.registry.remove(widget.blockIndex);
    }
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return widget.child;
  }
}
