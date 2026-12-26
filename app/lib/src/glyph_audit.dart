import 'dart:math' as math;

import 'package:material_ui/material_ui.dart';

import 'book.dart';
import 'fonts.dart';
import 'panels.dart';
import 'reader.dart';

enum FindingKind {
  blank('原文方框'),
  missing('缺字'),
  fallback('字体回退'),
  variant('异体与复合字'),
  ocr('OCR 存疑栏');

  const FindingKind(this.label);
  final String label;
}

typedef Hit = ({Source source, int page, String context});

class Finding {
  Finding(this.kind, this.text, this.original, this.note, this.extra);

  final FindingKind kind;
  final String text;
  final String original;
  final String note;
  final String? extra;
  final hits = <Hit>[];
  int count = 0;
}

// Reference forms, not replacement rules. A shared reading does not imply
// that the two forms are interchangeable in this particular manuscript.
const _references = {
  '朙': '明',
  '羣': '群',
  '爲': '為',
  '峯': '峰',
  '髙': '高',
  '衆': '眾',
  '裏': '裡',
  '祕': '秘',
  '册': '冊',
  '竝': '並',
};

String? _variant(String text) {
  final cp = text.runes.first;
  if (text.runes.any(
    (v) => v >= 0xe0100 && v <= 0xe01ef || v >= 0xfe00 && v <= 0xfe0f,
  )) {
    return '含变体选择符，不能确认指定字形';
  }
  if (cp >= 0xf900 && cp <= 0xfaff || cp >= 0x2f800 && cp <= 0x2fa1f) {
    return '兼容汉字，按原码点核对';
  }
  final reference = _references[text];
  return reference == null ? null : '参看「$reference」，不自动归一';
}

class GlyphAudit {
  GlyphAudit(this.fonts, List<SourceSpan>? columns)
    : _columns = columns?.toList() {
    _columns?.sort(
      (a, b) => a.start.before(b.start)
          ? -1
          : a.start == b.start
          ? 0
          : 1,
    );
  }

  final BookFonts fonts;
  final List<SourceSpan>? _columns;
  int _nextColumn = 0;
  final _entries = <(FindingKind, String, String, String), Finding>{};
  Iterable<Finding> get findings => _entries.values;
  final counts = <FindingKind, int>{};
  int pages = 0;
  int omitted = 0;
  int fillable = 0;

  void add(BookPage page) {
    final glyphs = page.glyphs;
    for (final (index, glyph) in glyphs.indexed) {
      if (glyph.hidden || glyph.text.trim().isEmpty) continue;
      final text = glyph.text;
      final original = page.originalAt(index);
      final display = page.displayText(text);
      final face = page.face;
      final family = fonts.faceFor(display, face: face, wood: glyph.wood);
      void record(FindingKind kind, String note, {String? extra}) {
        counts[kind] = (counts[kind] ?? 0) + 1;
        final key = (kind, text, original, note);
        if (_entries.length >= 4096 && !_entries.containsKey(key)) {
          omitted++;
          return;
        }
        final entry = _entries.putIfAbsent(
          key,
          () => Finding(kind, text, original, note, extra),
        );
        entry.count++;
        if (entry.hits.length >= 32) return;
        String nearby(int from, int to) => glyphs
            .getRange(math.max(0, from), math.min(glyphs.length, to))
            .where((g) => g.source.block == glyph.source.block)
            .map((g) => g.text)
            .join();
        entry.hits.add((
          source: glyph.source,
          page: page.index,
          context: kind == FindingKind.ocr
              ? nearby(index, index + 17)
              : '${nearby(index - 8, index)}〔$text〕${nearby(index + 1, index + 9)}',
        ));
      }

      if (_columns case final columns?) {
        while (_nextColumn < columns.length &&
            columns[_nextColumn].start.before((
              block: glyph.source.block,
              byte: glyph.endByte,
            ))) {
          final span = columns[_nextColumn++];
          if (glyph.source.before(span.end)) {
            record(FindingKind.ocr, '第 $_nextColumn 处存疑栏，仅定位栏首，非单字判错');
          }
        }
      }
      if (original == '□') {
        record(FindingKind.blank, '原稿已有 □，请对照底本，不猜补文字');
        continue;
      }
      final variant = _variant(original) ?? _variant(text);
      if (variant != null || page.uncertainForm(text)) {
        record(FindingKind.variant, variant ?? '复合字素，仅能核对基础字形');
      }
      if (family == null) {
        final extra = fonts.faceFor(
          display,
          face: face,
          wood: glyph.wood,
          supplement: true,
        );
        final label = BodyFace.values
            .where((f) => f.family == extra)
            .firstOrNull
            ?.label;
        if (label != null) fillable++;
        record(
          FindingKind.missing,
          label == null ? '无内置字形，方框占位' : '可用$label补排',
          extra: label,
        );
      } else if (family == extendedKai ||
          (glyph.wood && family != woodFamily) ||
          (!glyph.wood &&
              family != face.family &&
              BookFonts.han(display.runes.first))) {
        record(
          FindingKind.fallback,
          family == extendedKai ? '已用全字齊楷扩展' : '已用全字齊楷',
        );
      }
    }
    pages++;
  }
}

Future<void> openGlyphAudit(
  BuildContext context,
  Reader reader,
  BookFonts fonts,
) async {
  final opened = reader.book!;
  final target = await showDialog<Source>(
    context: context,
    builder: (_) => _AuditDialog(reader, fonts, opened),
  );
  if (target != null && reader.book == opened) await reader.locateProof(target);
}

class _AuditDialog extends StatefulWidget {
  const _AuditDialog(this.reader, this.fonts, this.opened);
  final Reader reader;
  final BookFonts fonts;
  final OpenBook opened;

  @override
  State<_AuditDialog> createState() => _AuditDialogState();
}

class _AuditDialogState extends State<_AuditDialog> {
  late final audit = GlyphAudit(widget.fonts, widget.reader.suspectColumns);
  final positions = <Finding, int>{};
  FindingKind? filter;
  String? error;
  bool scanning = false;
  bool pausing = false;
  bool complete = false;
  bool applying = false;
  bool get supplement => widget.reader.publication.supplement;

  @override
  void initState() {
    super.initState();
    _scan();
  }

  Future<void> _scan() async {
    setState(() {
      scanning = true;
      error = null;
    });
    try {
      while (mounted && !pausing) {
        final result = await widget.reader.proofPage(
          widget.opened,
          audit.pages,
        );
        if (!mounted) return;
        if (result.page case final page?) audit.add(page);
        if (result.page == null || result.progress.total == audit.pages) {
          complete = true;
          break;
        }
        if (audit.pages % 12 == 1) setState(() {});
      }
    } on Exception catch (e) {
      error = '核查中断：$e';
    } finally {
      if (mounted) {
        setState(() {
          scanning = false;
          pausing = false;
        });
      }
    }
  }

  Future<void> _toggle(bool enabled) async {
    setState(() => applying = true);
    await widget.reader.setSupplement(enabled);
    if (mounted) setState(() => applying = false);
  }

  String _summary(FindingKind kind) {
    final count = audit.counts[kind]!;
    if (kind != FindingKind.missing || audit.fillable == 0) {
      return '${kind.label} $count';
    }
    return supplement
        ? '已补 ${audit.fillable} · 仍缺 ${count - audit.fillable}'
        : '缺字 $count · 可补 ${audit.fillable}';
  }

  Widget _row(Finding entry) {
    final position = positions[entry] ?? 0;
    final hit = entry.hits[position];
    final filled = supplement && entry.extra != null;
    final note = filled ? '已用${entry.extra}按原码点补排' : entry.note;
    final unresolved = entry.kind == FindingKind.missing && !filled;
    final different = entry.original != entry.text;
    final ocr = entry.kind == FindingKind.ocr;
    return InkWell(
      onTap: applying ? null : () => Navigator.pop(context, hit.source),
      child: Padding(
        padding: const EdgeInsets.symmetric(vertical: 12),
        child: Row(
          children: [
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  Wrap(
                    spacing: 10,
                    runSpacing: 3,
                    crossAxisAlignment: WrapCrossAlignment.center,
                    children: [
                      Text(
                        filled ? '已补排' : entry.kind.label,
                        style: fieldLabel.copyWith(
                          color: unresolved || entry.kind == FindingKind.blank
                              ? seal
                              : pine,
                        ),
                      ),
                      if (!ocr)
                        Text(
                          '${entry.original}  ${codePoints(entry.original)}',
                          style: fieldLabel,
                        ),
                      if (!ocr && different)
                        Text(
                          '排印为 ${entry.text}  ${codePoints(entry.text)}',
                          style: detail,
                        ),
                      Text(note, style: const TextStyle(fontSize: 13)),
                    ],
                  ),
                  const SizedBox(height: 5),
                  Text(
                    hit.context,
                    style: const TextStyle(fontSize: 16, color: ink),
                  ),
                  Text(
                    '正文第 ${hit.page + 1} 页 · 第 ${hit.source.block + 1} 段'
                    '${entry.count > 1 ? ' · 第 ${position + 1} / ${entry.count} 处' : ''}'
                    '${entry.count > entry.hits.length ? '（只列前 32 处）' : ''}',
                    style: detail,
                  ),
                ],
              ),
            ),
            if (entry.hits.length > 1)
              IconButton(
                tooltip: '下一处',
                icon: const Icon(Icons.skip_next_outlined),
                onPressed: () => setState(
                  () => positions[entry] = (position + 1) % entry.hits.length,
                ),
              ),
            const Tooltip(
              message: '定位原文',
              child: Icon(Icons.my_location, color: pine, size: 20),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final rows = audit.findings
        .where((e) => filter == null || filter == e.kind)
        .toList();
    return Dialog(
      insetPadding: const EdgeInsets.all(12),
      child: ConstrainedBox(
        constraints: const BoxConstraints(maxWidth: 780, maxHeight: 710),
        child: Padding(
          padding: const EdgeInsets.symmetric(horizontal: 18, vertical: 10),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  const Expanded(
                    child: Text(
                      '缺字与异体字清单',
                      style: TextStyle(fontSize: 19, color: pine),
                    ),
                  ),
                  if (!complete)
                    TextButton(
                      onPressed: pausing
                          ? null
                          : scanning
                          ? () => setState(() => pausing = true)
                          : _scan,
                      child: Text(scanning ? '暂停' : '继续核查'),
                    ),
                  CloseButton(onPressed: () => Navigator.pop(context)),
                ],
              ),
              Text(
                '${widget.opened.title} · ${widget.reader.publication.style.face.label} · '
                '${complete ? '已查完正文' : '已查正文'} ${audit.pages} 页',
                maxLines: 1,
                overflow: TextOverflow.ellipsis,
                style: fieldLabel,
              ),
              if (scanning) const LinearProgressIndicator(),
              Expanded(
                child: ListView.separated(
                  key: ValueKey(filter),
                  itemCount: rows.length + 1,
                  separatorBuilder: (_, _) => const Divider(height: 1),
                  itemBuilder: (_, i) {
                    if (i != 0) return _row(rows[i - 1]);
                    return Column(
                      crossAxisAlignment: CrossAxisAlignment.start,
                      children: [
                        SwitchListTile(
                          contentPadding: EdgeInsets.zero,
                          title: const Text('用其他内置字体补字', style: fieldLabel),
                          subtitle: const Text(
                            '仅本稿。当前字体、全字齊楷及扩展都缺字时，按相同码点补排汉字，不改原文。',
                            style: detail,
                          ),
                          value: supplement,
                          onChanged: applying ? null : _toggle,
                        ),
                        Text(
                          '点条目定位。异体仅列兼容汉字、变体序列与部分常见写法。'
                          '${widget.reader.suspectColumns == null ? '本稿无可靠 OCR 栏标记，不推测疑字。' : ''}',
                          style: detail,
                        ),
                        if (widget.reader.options.traditional)
                          const Text(
                            '简转繁已开启，按当前排印稿核查；要保留原字请先关闭简转繁。',
                            style: TextStyle(color: seal),
                          ),
                        if (error != null || widget.reader.failed)
                          Text(
                            error ?? widget.reader.message!,
                            style: const TextStyle(color: seal),
                          ),
                        if (audit.omitted > 0)
                          Text(
                            '清单已达 4096 组，另 ${audit.omitted} 处仅计数。',
                            style: detail,
                          ),
                        Wrap(
                          spacing: 8,
                          children: [
                            for (final kind in FindingKind.values)
                              if (audit.counts.containsKey(kind))
                                FilterChip(
                                  selected: filter == kind,
                                  onSelected: (on) =>
                                      setState(() => filter = on ? kind : null),
                                  label: Text(_summary(kind)),
                                ),
                          ],
                        ),
                        if (complete && rows.isEmpty)
                          const Padding(
                            padding: EdgeInsets.symmetric(vertical: 24),
                            child: Text('核查范围内没有待列条目。'),
                          ),
                      ],
                    );
                  },
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}
