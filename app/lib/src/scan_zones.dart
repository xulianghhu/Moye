import 'package:flutter/gestures.dart' show DragStartBehavior;
import 'package:material_ui/material_ui.dart';

import 'scan_draft.dart';
import 'panels.dart';

class ZoneDialog extends StatefulWidget {
  const ZoneDialog({
    super.key,
    required this.page,
    required this.image,
    required this.size,
    required this.read,
    this.template,
  });
  final ScanPage page;
  final MemoryImage image;
  final Size size;
  final List<ScanZone>? template;
  final Future<ScanPage> Function(ScanPlan plan) read;

  @override
  State<ZoneDialog> createState() => _ZoneDialogState();
}

class _ZoneDialogState extends State<ZoneDialog> {
  late List<ScanZone> _zones = widget.page.plan;
  ScanZone? _active;
  ZoneKind? _drawing;
  Offset? _start;
  Rect? _outline;
  bool _redraw = false;
  bool _busy = false;
  String? _error;
  ScanPage? _candidate;
  final _scroll = ScrollController();

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _select(ScanZone? zone) {
    setState(() {
      _active = zone;
      _drawing = null;
      _redraw = false;
      _error = null;
    });
    if (zone != null) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        if (mounted && _scroll.hasClients) {
          _scroll.jumpTo(
            (_zones.indexOf(zone) * 42.0).clamp(
              0.0,
              _scroll.position.maxScrollExtent,
            ),
          );
        }
      });
    }
  }

  void _drawEnd() {
    final box = _outline;
    final kind = _drawing;
    _start = null;
    setState(() => _outline = null);
    if (box == null || kind == null) return;
    if (box.width * widget.size.width < (kind == ZoneKind.gloss ? 20 : 10) ||
        box.height * widget.size.height < 10) {
      setState(() => _error = '选区太小，请重新拖框。');
      return;
    }
    if (_redraw) {
      _active!.box = box;
      _select(_active);
      return;
    }
    final id = _zones.fold<int>(0, (n, z) => n > z.id ? n : z.id + 1);
    final zone = ScanZone(id, box, kind);
    _zones.add(zone);
    _select(zone);
  }

  Future<void> _preview() async {
    setState(() {
      _busy = true;
      _error = null;
      _drawing = null;
    });
    try {
      final plan = ScanPlan(_zones);
      plan.validate();
      final result = await widget.read(plan);
      if (mounted) setState(() => _candidate = result);
    } on Exception catch (error) {
      if (mounted) {
        setState(
          () => _error = error is FormatException
              ? error.message
              : error.toString(),
        );
      }
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Color _color(ZoneKind kind) => switch (kind) {
    ZoneKind.body => pine,
    ZoneKind.gloss => seal,
    ZoneKind.rail => noticeColor,
    ZoneKind.figure => muted,
  };

  Widget _canvas() => ColoredBox(
    color: desk,
    child: Center(
      child: AspectRatio(
        aspectRatio: widget.size.aspectRatio,
        child: InteractiveViewer(
          maxScale: 7,
          panEnabled: _drawing == null,
          scaleEnabled: _drawing == null,
          child: LayoutBuilder(
            builder: (context, box) {
              final s = box.biggest;
              Offset point(Offset p) => Offset(
                (p.dx / s.width).clamp(0, 1),
                (p.dy / s.height).clamp(0, 1),
              );
              Rect pixels(Rect b) => Rect.fromLTWH(
                b.left * s.width,
                b.top * s.height,
                b.width * s.width,
                b.height * s.height,
              );
              return GestureDetector(
                dragStartBehavior: DragStartBehavior.down,
                onTapUp: _drawing != null || _candidate != null
                    ? null
                    : (event) {
                        final p = point(event.localPosition);
                        _select(
                          _zones.reversed
                              .where((z) => z.box.contains(p))
                              .firstOrNull,
                        );
                      },
                onPanStart: _drawing == null
                    ? null
                    : (event) => _start = point(event.localPosition),
                onPanUpdate: _drawing == null
                    ? null
                    : (event) {
                        if (_start != null) {
                          setState(
                            () => _outline = Rect.fromPoints(
                              _start!,
                              point(event.localPosition),
                            ),
                          );
                        }
                      },
                onPanEnd: _drawing == null ? null : (_) => _drawEnd(),
                onPanCancel: () {
                  _start = null;
                  setState(() => _outline = null);
                },
                child: Stack(
                  fit: StackFit.expand,
                  children: [
                    Image(image: widget.image, fit: BoxFit.fill),
                    for (final (i, z) in _zones.indexed)
                      Positioned.fromRect(
                        rect: pixels(z.box),
                        child: IgnorePointer(
                          child: Container(
                            decoration: BoxDecoration(
                              color: _color(z.kind).withValues(
                                alpha: z == _active
                                    ? .22
                                    : z.kind.excluded
                                    ? .32
                                    : .045,
                              ),
                              border: Border.all(
                                color: _color(z.kind),
                                width: z == _active ? 2 : .65,
                              ),
                            ),
                            child: Stack(
                              children: [
                                if (z.kind == ZoneKind.gloss)
                                  Align(
                                    alignment: Alignment(z.split * 2 - 1, 0),
                                    child: Container(width: 1, color: seal),
                                  ),
                                Align(
                                  alignment: Alignment.topCenter,
                                  child: ColoredBox(
                                    color: _color(z.kind),
                                    child: FittedBox(
                                      child: Text(
                                        ' ${i + 1} ',
                                        style: const TextStyle(
                                          color: surface,
                                          fontSize: 11,
                                        ),
                                      ),
                                    ),
                                  ),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                    if (_outline != null)
                      Positioned.fromRect(
                        rect: pixels(_outline!),
                        child: DecoratedBox(
                          decoration: BoxDecoration(
                            border: Border.all(color: seal, width: 2),
                          ),
                        ),
                      ),
                  ],
                ),
              );
            },
          ),
        ),
      ),
    ),
  );

  Widget _controls(ScanZone active) {
    final index = _zones.indexOf(active);
    final bodies = _zones.where((z) => z.kind == ZoneKind.body);
    void unbind() {
      for (final zone in _zones.where((z) => z.parentId == active.id)) {
        zone.parentId = null;
      }
    }

    void move(int i) {
      _zones.removeAt(index);
      _zones.insert(i, active);
      _select(active);
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Row(
          children: [
            DropdownButton<ZoneKind>(
              value: active.kind,
              items: [
                for (final kind in ZoneKind.values)
                  DropdownMenuItem(value: kind, child: Text(kind.label)),
              ],
              onChanged: (kind) => setState(() {
                if (kind != null && kind != active.kind) {
                  unbind();
                  active.kind = kind;
                  active.parentId = null;
                }
              }),
            ),
            const Spacer(),
            TextButton(
              onPressed: () => setState(() {
                _drawing = active.kind;
                _redraw = true;
              }),
              style: compactButton(),
              child: const Text('重画'),
            ),
            IconButton(
              onPressed: index == 0 ? null : () => move(index - 1),
              tooltip: '提前',
              icon: const Icon(Icons.arrow_upward),
            ),
            IconButton(
              onPressed: index + 1 == _zones.length
                  ? null
                  : () => move(index + 1),
              tooltip: '延后',
              icon: const Icon(Icons.arrow_downward),
            ),
            IconButton(
              onPressed: () {
                unbind();
                _zones.remove(active);
                _select(null);
              },
              tooltip: '移除区域',
              icon: const Icon(Icons.delete_outline),
            ),
          ],
        ),
        if (active.kind == ZoneKind.gloss) ...[
          DropdownButton<int>(
            isExpanded: true,
            value: bodies.any((b) => b.id == active.parentId)
                ? active.parentId
                : null,
            hint: const Text('请选择夹注所附正文栏'),
            items: [
              for (final b in bodies)
                DropdownMenuItem(
                  value: b.id,
                  child: Text('附在第 ${_zones.indexOf(b) + 1} 区正文之后'),
                ),
            ],
            onChanged: (id) => setState(() => active.parentId = id),
          ),
          Row(
            children: [
              const Text('左右分界', style: detail),
              Expanded(
                child: Slider(
                  value: active.split,
                  min: .25,
                  max: .75,
                  onChanged: (v) => setState(() => active.split = v),
                ),
              ),
            ],
          ),
        ],
      ],
    );
  }

  Widget _side() => Column(
    crossAxisAlignment: CrossAxisAlignment.stretch,
    children: [
      Row(
        children: [
          const Text('阅读顺序', style: fieldLabel),
          const Spacer(),
          if (widget.template != null)
            TextButton(
              onPressed: () {
                _zones = widget.template!.map((z) => z.copy()).toList();
                _select(null);
              },
              style: compactButton(),
              child: const Text('套用上一页'),
            ),
          const SizedBox(width: 8),
          TextButton(
            onPressed: () {
              _zones.clear();
              _select(null);
            },
            style: compactButton(color: seal),
            child: const Text('清空分区'),
          ),
        ],
      ),
      const Text('按列表顺序排正文。夹注先右后左，附在指定栏末；版心、插图仅遮除。', style: detail),
      const SizedBox(height: 6),
      Expanded(
        child: ListView.builder(
          controller: _scroll,
          itemExtent: 42,
          itemCount: _zones.length,
          itemBuilder: (context, i) {
            final z = _zones[i];
            final owner = _zones.indexWhere(
              (item) => item.id == z.parentId && item.kind == ZoneKind.body,
            );
            return Material(
              color: z == _active ? pine.withValues(alpha: .09) : surface,
              child: InkWell(
                onTap: () => setState(() {
                  _active = z;
                  _drawing = null;
                  _redraw = false;
                }),
                child: Row(
                  children: [
                    SizedBox(
                      width: 36,
                      child: Text(
                        '${i + 1}',
                        textAlign: TextAlign.center,
                        style: detail,
                      ),
                    ),
                    Text(
                      z.kind.label,
                      style: fieldLabel.copyWith(color: _color(z.kind)),
                    ),
                    const Spacer(),
                    Text(
                      z.kind.excluded
                          ? '不排印'
                          : z.kind == ZoneKind.gloss
                          ? (owner < 0 ? '待指定归属' : '附第 ${owner + 1} 区')
                          : '',
                      style: detail,
                    ),
                    const SizedBox(width: 12),
                  ],
                ),
              ),
            );
          },
        ),
      ),
      const Divider(),
      if (_active != null) _controls(_active!),
    ],
  );

  @override
  Widget build(BuildContext context) {
    final candidate = _candidate;
    return PopScope(
      canPop: !_busy,
      child: Dialog(
        insetPadding: const EdgeInsets.all(20),
        backgroundColor: surface,
        child: Padding(
          padding: const EdgeInsets.all(18),
          child: Column(
            children: [
              Row(
                children: [
                  Text('分区 · 第 ${widget.page.index + 1} 页', style: fieldLabel),
                  const Spacer(),
                  if (candidate == null && !_busy) ...[
                    for (final kind in ZoneKind.values)
                      TextButton(
                        onPressed: () => setState(() {
                          _drawing = kind;
                          _redraw = false;
                        }),
                        style: compactButton(color: _color(kind)),
                        child: Text('＋${kind.label}'),
                      ),
                    if (_drawing != null)
                      TextButton(
                        onPressed: () => _select(null),
                        child: const Text('取消画框'),
                      ),
                  ],
                  IconButton(
                    onPressed: _busy ? null : () => Navigator.pop(context),
                    tooltip: '取消分区',
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
              Expanded(
                child: Row(
                  crossAxisAlignment: CrossAxisAlignment.stretch,
                  children: [
                    Expanded(child: _canvas()),
                    const SizedBox(width: 16),
                    SizedBox(
                      width: 320,
                      child: AbsorbPointer(
                        absorbing: _busy,
                        child: candidate == null
                            ? _side()
                            : Column(
                                crossAxisAlignment: CrossAxisAlignment.stretch,
                                children: [
                                  Text(
                                    '待替换文字 · ${candidate.unread} 栏未读出',
                                    style: fieldLabel,
                                  ),
                                  const SizedBox(height: 8),
                                  Expanded(
                                    child: SingleChildScrollView(
                                      child: SelectableText(candidate.text),
                                    ),
                                  ),
                                  const Text(
                                    '应用将替换本页全文及人工修改；保留一份上次校稿，可在校对页还原。',
                                    style: TextStyle(color: seal),
                                  ),
                                ],
                              ),
                      ),
                    ),
                  ],
                ),
              ),
              if (_error != null)
                Text(_error!, style: const TextStyle(color: seal)),
              const SizedBox(height: 10),
              Row(
                children: [
                  Expanded(
                    child: Text(
                      _drawing == null
                          ? '点区域调整类别和顺序。请勿重叠正文和夹注，未框区域不识别。'
                          : '请拖框圈出${_drawing!.label}，一框一栏或一对夹注。',
                      style: detail,
                    ),
                  ),
                  if (candidate != null)
                    TextButton(
                      onPressed: () => setState(() => _candidate = null),
                      child: const Text('返回调整'),
                    ),
                  FilledButton(
                    onPressed: _busy
                        ? null
                        : candidate == null
                        ? _preview
                        : () => Navigator.pop(context, candidate),
                    child: Text(
                      _busy
                          ? '正在分区识别…'
                          : candidate == null
                          ? '预览识别'
                          : '替换本页并保留旧稿',
                    ),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }
}
