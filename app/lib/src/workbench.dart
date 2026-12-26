import 'dart:io';

import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'files.dart';
import 'panels.dart';
import 'reader.dart';
import 'scan.dart';

class DocumentHeader extends StatelessWidget {
  const DocumentHeader({
    super.key,
    required this.reader,
    required this.subtitle,
    this.mobileMenu,
  });
  final Reader reader;
  final String subtitle;
  final Widget? mobileMenu;

  @override
  Widget build(BuildContext context) {
    final touch = mobileMenu != null;
    final size = touch ? 38.0 : 42.0;
    return Row(
      children: [
        Padding(
          padding: EdgeInsets.all(touch ? 1 : 5),
          child: Image.asset(
            'assets/book/InkLeaf.png',
            width: size,
            height: size,
          ),
        ),
        SizedBox(width: touch ? 7 : 11),
        Expanded(
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            mainAxisSize: MainAxisSize.min,
            children: [
              Text(
                '墨叶',
                style: TextStyle(
                  fontFamily: 'Songti SC',
                  fontFamilyFallback: const [
                    'SimSun',
                    'Noto Serif CJK SC',
                    'serif',
                  ],
                  color: pine,
                  fontSize: touch ? 21 : 25,
                  height: 1.2,
                  fontWeight: FontWeight.w600,
                ),
              ),
              if (touch ||
                  mobile ||
                  MediaQuery.textScalerOf(context).scale(13) <= 16) ...[
                const SizedBox(height: 3),
                Text(
                  subtitle,
                  style: detail,
                  maxLines: 1,
                  overflow: TextOverflow.ellipsis,
                ),
              ],
            ],
          ),
        ),
        OutlinedButton.icon(
          style: outlineButton(touch: touch),
          onPressed: reader.busy ? null : reader.openFile,
          icon: const Icon(Icons.add, size: 18),
          label: const Text('添加文档'),
        ),
        ?mobileMenu,
      ],
    );
  }
}

class DocumentQueue extends StatefulWidget {
  const DocumentQueue({super.key, required this.reader, this.inSheet = false});
  final Reader reader;
  final bool inSheet;

  @override
  State<DocumentQueue> createState() => _DocumentQueueState();

  static Future<void> confirmRemoval(
    BuildContext context,
    Reader reader, {
    QueueEntry? entry,
    bool inSheet = false,
  }) async {
    if (reader.busy) return;
    final approved = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(entry == null ? '清空转换队列？' : '移除《${entry.title}》？'),
        content: const Text('未导出的编辑将丢失。原件和已生成的文件不会删除。'),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: Text(entry == null ? '确认清空' : '确认移除'),
          ),
        ],
      ),
    );
    if (approved != true || !context.mounted || reader.busy) return;
    if (entry == null) {
      await reader.resetToExample();
    } else {
      await reader.closeEntry(entry);
    }
    if (inSheet &&
        context.mounted &&
        (reader.showingExample || reader.failed)) {
      Navigator.pop(context);
    }
  }
}

class _DocumentQueueState extends State<DocumentQueue> {
  Reader get reader => widget.reader;
  bool get inSheet => widget.inSheet;
  final _scroll = ScrollController();
  QueueEntry? _following;
  double? _queueHeight;
  double get _extent => inSheet ? 68 : 61;

  @override
  void dispose() {
    _scroll.dispose();
    super.dispose();
  }

  void _follow(QueueEntry? entry, double height) {
    if (entry == _following && height == _queueHeight) return;
    _following = entry;
    _queueHeight = height;
    if (entry == null) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (!mounted || !_scroll.hasClients || entry != _following) return;
      final top = reader.queue.indexOf(entry) * _extent;
      final position = _scroll.position;
      final end = top + _extent + 10 - position.viewportDimension;
      if (top < position.pixels || end > position.pixels) {
        _scroll.jumpTo(
          (top < position.pixels ? top : end).clamp(
            0.0,
            position.maxScrollExtent,
          ),
        );
      }
    });
  }

  Future<void> _close([QueueEntry? entry]) => DocumentQueue.confirmRemoval(
    context,
    reader,
    entry: entry,
    inSheet: inSheet,
  );

  Widget _row(BuildContext context, QueueEntry entry) {
    final active = reader.selected == entry;
    final path = entry.path;
    final author = entry.book?.author ?? '';
    final subtitle = author.isNotEmpty
        ? author
        : path == null
        ? '手编文稿'
        : mobile
        ? '本地文档'
        : p.basename(p.dirname(path));
    final running = reader.running == entry;
    final error = running ? null : entry.error;
    final saved = entry.lastSaved;
    final history = entry.generated == null;
    final (status, color) = switch (entry.generated) {
      _ when running => (
        reader.exportProgress?.stage.label ?? '生成中',
        progressColor,
      ),
      _ when error != null => ('失败', seal),
      _ when entry.viaShare => ('已调起分享', noticeColor),
      final format? => ('已生成 ${format.label}', savedColor),
      _ when entry.canRestore => ('已编辑', muted),
      _ => ('待生成', muted),
    };
    final statusText = Text(status, style: detail.copyWith(color: color));
    final actions = !mobile && !reader.busy;
    return MenuAnchor(
      menuChildren: [
        if (path != null)
          MenuItemButton(
            onPressed: () => reader.openLocation(path, folder: true),
            child: const Text('定位原件'),
          ),
        if (saved != null) ...[
          MenuItemButton(
            onPressed: () => reader.openLocation(saved.result.path),
            child: Text('打开${history ? '上次生成的' : ''} ${saved.format.label}'),
          ),
          MenuItemButton(
            onPressed: () =>
                reader.openLocation(saved.result.path, folder: true),
            child: Text(history ? '定位上次成品' : '定位成品'),
          ),
        ],
        MenuItemButton(
          onPressed: () => _close(entry),
          child: const Text('从队列移除'),
        ),
      ],
      builder: (context, menu, _) => Material(
        borderRadius: BorderRadius.circular(7),
        color: active ? pine.withValues(alpha: .09) : surface,
        child: InkWell(
          borderRadius: BorderRadius.circular(7),
          onTap: reader.busy
              ? null
              : () {
                  reader.select(entry);
                  if (inSheet) Navigator.pop(context);
                },
          onSecondaryTapUp: actions
              ? (e) => menu.open(position: e.localPosition)
              : null,
          onDoubleTap: actions && !inSheet && entry.outputPath != null
              ? () => reader.openLocation(entry.outputPath!)
              : null,
          child: Semantics(
            selected: active,
            child: SizedBox(
              height: _extent - 4,
              child: Row(
                children: [
                  const SizedBox(width: 12),
                  Container(
                    width: 43,
                    height: 31,
                    alignment: Alignment.center,
                    decoration: BoxDecoration(
                      color: pine.withValues(alpha: .08),
                      borderRadius: BorderRadius.circular(6),
                    ),
                    child: Text(
                      entry.isEdition
                          ? '保版'
                          : path == null
                          ? '手编'
                          : p
                                .extension(path)
                                .replaceFirst('.', '')
                                .toUpperCase(),
                      style: const TextStyle(
                        color: pine,
                        fontWeight: FontWeight.bold,
                        fontSize: 10,
                      ),
                    ),
                  ),
                  const SizedBox(width: 10),
                  Expanded(
                    child: Tooltip(
                      message: [path ?? entry.name, ?error].join('\n'),
                      child: Column(
                        crossAxisAlignment: CrossAxisAlignment.start,
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          Text(
                            entry.name,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: const TextStyle(
                              fontSize: 14,
                              fontWeight: FontWeight.w500,
                            ),
                          ),
                          Text(
                            error ?? subtitle,
                            maxLines: 1,
                            overflow: TextOverflow.ellipsis,
                            style: TextStyle(
                              fontSize: 11,
                              color: error == null ? muted : seal,
                            ),
                          ),
                        ],
                      ),
                    ),
                  ),
                  const SizedBox(width: 4),
                  if (actions)
                    TextButton(
                      style: compactButton(color: color, touch: inSheet),
                      onPressed: menu.open,
                      child: Row(
                        mainAxisSize: MainAxisSize.min,
                        children: [
                          statusText,
                          const Icon(Icons.expand_more, size: 14),
                        ],
                      ),
                    )
                  else
                    statusText,
                  IconButton(
                    tooltip: '从队列移除',
                    onPressed: reader.busy ? null : () => _close(entry),
                    icon: const Icon(Icons.close, size: 15, color: muted),
                    padding: EdgeInsets.zero,
                    constraints: BoxConstraints.tightFor(
                      width: inSheet ? 44 : 32,
                      height: 44,
                    ),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) => LayoutBuilder(builder: _queuePanel);

  Widget _queuePanel(BuildContext context, BoxConstraints box) {
    final queue = reader.queue;
    final compactFolder =
        !inSheet && MediaQuery.textScalerOf(context).scale(13) > 16;
    void addFolder() {
      if (inSheet) Navigator.pop(context);
      reader.openFolder();
    }

    if (!reader.exporting || reader.running != null) {
      _follow(reader.running ?? reader.selected, box.maxHeight);
    }
    return Column(
      children: [
        Row(
          children: [
            const Text('转换队列', style: fieldLabel),
            const SizedBox(width: 9),
            Container(
              padding: const EdgeInsets.symmetric(horizontal: 7, vertical: 1),
              decoration: BoxDecoration(
                color: const Color(0xfff2f2f2),
                borderRadius: BorderRadius.circular(12),
              ),
              child: Text('${queue.length}', style: detail),
            ),
            const Spacer(),
            if (Platform.isMacOS && !inSheet)
              TextButton.icon(
                style: compactButton(),
                onPressed: reader.busy ? null : () => openScan(context, reader),
                icon: const Icon(Icons.document_scanner_outlined, size: 16),
                label: const Text('古籍 OCR'),
              ),
            if (!mobile)
              if (compactFolder)
                Tooltip(
                  message: '添加文件夹',
                  child: TextButton(
                    style: compactButton(),
                    onPressed: reader.busy ? null : addFolder,
                    child: const Icon(
                      Icons.create_new_folder_outlined,
                      size: 18,
                    ),
                  ),
                )
              else
                TextButton.icon(
                  style: compactButton(touch: inSheet),
                  onPressed: reader.busy ? null : addFolder,
                  icon: const Icon(Icons.create_new_folder_outlined, size: 16),
                  label: const Text('添加文件夹'),
                ),
            const SizedBox(width: 8),
            TextButton(
              style: compactButton(color: muted, touch: inSheet),
              onPressed: reader.busy || queue.isEmpty ? null : _close,
              child: const Text('清空'),
            ),
          ],
        ),
        const SizedBox(height: 5),
        Expanded(
          child: queue.isEmpty
              ? _EmptyQueue(
                  onAdd: reader.busy
                      ? null
                      : () {
                          if (inSheet) Navigator.pop(context);
                          reader.openFile();
                        },
                )
              : DecoratedBox(
                  decoration: BoxDecoration(
                    borderRadius: BorderRadius.circular(10),
                    border: Border.all(color: border),
                  ),
                  child: ListView.builder(
                    controller: _scroll,
                    itemExtent: _extent,
                    padding: const EdgeInsets.all(5),
                    itemCount: queue.length,
                    itemBuilder: (context, i) => Padding(
                      padding: const EdgeInsets.only(bottom: 4),
                      child: _row(context, queue[i]),
                    ),
                  ),
                ),
        ),
      ],
    );
  }
}

class _EmptyQueue extends StatelessWidget {
  const _EmptyQueue({required this.onAdd});
  final VoidCallback? onAdd;

  @override
  Widget build(BuildContext context) => Material(
    color: const Color(0xfffbfaf6),
    borderRadius: BorderRadius.circular(12),
    child: InkWell(
      onTap: onAdd,
      borderRadius: BorderRadius.circular(12),
      child: CustomPaint(
        painter: const _QueueBorder(),
        child: Center(
          child: FittedBox(
            fit: BoxFit.scaleDown,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: [
                const CustomPaint(size: Size.square(40), painter: _Tray()),
                const SizedBox(height: 10),
                const Text(
                  '点击添加文档',
                  style: TextStyle(fontSize: 16, fontWeight: FontWeight.w500),
                ),
                const SizedBox(height: 10),
                const Text(
                  'EPUB / TXT / DOCX / 文字或墨叶成书 PDF / 无 DRM Kindle',
                  style: detail,
                ),
                const SizedBox(height: 3),
                Text(
                  mobile ? '仅在本地处理，不修改原件' : '支持拖入文件和文件夹 · 不修改原件',
                  style: detail,
                ),
              ],
            ),
          ),
        ),
      ),
    ),
  );
}

class _Tray extends CustomPainter {
  const _Tray();

  @override
  void paint(Canvas canvas, Size size) {
    final path = Path()
      ..moveTo(20, 2)
      ..lineTo(20, 21)
      ..moveTo(14, 15)
      ..lineTo(20, 21)
      ..lineTo(26, 15)
      ..moveTo(16, 11)
      ..lineTo(11, 11)
      ..quadraticBezierTo(10, 11, 9, 12)
      ..lineTo(2, 22)
      ..lineTo(2, 33)
      ..quadraticBezierTo(2, 36, 5, 36)
      ..lineTo(35, 36)
      ..quadraticBezierTo(38, 36, 38, 33)
      ..lineTo(38, 22)
      ..lineTo(31, 12)
      ..quadraticBezierTo(30, 11, 29, 11)
      ..lineTo(24, 11)
      ..moveTo(2, 23)
      ..lineTo(15, 23)
      ..cubicTo(15, 30, 25, 30, 25, 23)
      ..lineTo(38, 23);
    canvas.drawPath(
      path,
      Paint()
        ..color = pine
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1.9
        ..strokeCap = StrokeCap.round
        ..strokeJoin = StrokeJoin.round,
    );
  }

  @override
  bool shouldRepaint(_Tray oldDelegate) => false;
}

class _QueueBorder extends CustomPainter {
  const _QueueBorder();

  @override
  void paint(Canvas canvas, Size size) {
    final box = RRect.fromRectAndRadius(
      (Offset.zero & size).deflate(.5),
      const Radius.circular(12),
    );
    final edge = (Path()..addRRect(box)).computeMetrics().single;
    final dashes = Path();
    for (double i = 0; i < edge.length; i += 9) {
      dashes.addPath(edge.extractPath(i, i + 5), Offset.zero);
    }
    canvas.drawPath(
      dashes,
      Paint()
        ..color = pine.withValues(alpha: .28)
        ..style = PaintingStyle.stroke
        ..strokeWidth = 1,
    );
  }

  @override
  bool shouldRepaint(_QueueBorder oldDelegate) => false;
}

class OutputDestination extends StatelessWidget {
  const OutputDestination({
    super.key,
    required this.reader,
    this.touch = false,
    this.dismiss = false,
  });

  final Reader reader;
  final bool touch;
  final bool dismiss;

  @override
  Widget build(BuildContext context) {
    final folder = mobile ? null : reader.outputDirectory?.path;
    final destination = mobile
        ? (Platform.isIOS ? '系统分享面板' : '系统保存或分享')
        : folder == null
        ? reader.outputLabel
        : p.basename(folder);
    void open() {
      if (dismiss) Navigator.pop(context);
      reader.openOutputFolder();
    }

    void choose() {
      if (dismiss) Navigator.pop(context);
      reader.chooseOutput();
    }

    final showButton = folder != null && !touch;
    final name = Text(
      destination,
      maxLines: 1,
      overflow: TextOverflow.ellipsis,
      semanticsLabel: showButton ? '打开保存文件夹：$destination' : null,
      style: showButton ? null : const TextStyle(color: pine, fontSize: 13),
    );
    final location = Tooltip(
      message: folder ?? destination,
      child: showButton
          ? TextButton.icon(
              style: compactButton().copyWith(alignment: Alignment.centerLeft),
              onPressed: reader.busy ? null : open,
              icon: const Icon(Icons.folder_open_outlined, size: 16),
              label: name,
            )
          : name,
    );
    final remember = Tooltip(
      message: '仅记住所选保存文件夹。取消勾选会清除记录，不影响本次使用。',
      child: Semantics(
        checked: reader.rememberOutput,
        child: TextButton.icon(
          style: compactButton(touch: touch),
          onPressed: reader.busy
              ? null
              : () {
                  if (dismiss) Navigator.pop(context);
                  reader.setRememberOutput(!reader.rememberOutput);
                },
          icon: Icon(
            reader.rememberOutput
                ? Icons.check_box
                : Icons.check_box_outline_blank,
            size: touch ? 20 : 16,
          ),
          label: const Text('下次沿用'),
        ),
      ),
    );
    if (touch) {
      return Column(
        children: [
          if (folder != null)
            ListTile(
              contentPadding: EdgeInsets.zero,
              leading: const Icon(Icons.folder_open_outlined),
              title: const Text('打开保存文件夹'),
              subtitle: location,
              enabled: !reader.busy,
              onTap: reader.busy ? null : open,
            ),
          ListTile(
            contentPadding: EdgeInsets.zero,
            leading: Icon(
              folder == null ? Icons.folder_outlined : Icons.edit_outlined,
            ),
            title: const Text('更改保存位置'),
            subtitle: folder == null ? location : null,
            trailing: remember,
            onTap: reader.busy ? null : choose,
          ),
        ],
      );
    }
    return SizedBox(
      height: 32,
      child: Row(
        children: [
          if (mobile)
            const SizedBox(width: 50, child: Text('保存到', style: fieldLabel))
          else
            ConstrainedBox(
              constraints: const BoxConstraints(minWidth: 50),
              child: const Padding(
                padding: EdgeInsets.only(right: 8),
                child: Text('保存到', style: fieldLabel),
              ),
            ),
          if (folder == null) ...[
            const Icon(Icons.folder_outlined, size: 16, color: pine),
            const SizedBox(width: 8),
          ],
          Expanded(child: location),
          if (!mobile) ...[
            remember,
            const SizedBox(width: 8),
            OutlinedButton(
              style: outlineButton(),
              onPressed: reader.busy ? null : choose,
              child: const Text('更改…'),
            ),
          ],
        ],
      ),
    );
  }
}

class OutputPanel extends StatelessWidget {
  const OutputPanel({
    super.key,
    required this.reader,
    required this.onGenerate,
    required this.onSelected,
    required this.onDetails,
  });

  final Reader reader;
  final VoidCallback onGenerate;
  final VoidCallback onSelected;
  final VoidCallback onDetails;

  @override
  Widget build(BuildContext context) {
    final batch = !mobile && reader.queue.length > 1;
    final unavailable = reader.format.unavailableReason(reader.edition) != null;
    final stopping = !mobile && reader.exporting;
    final feedback = !reader.busy && reader.message != null;
    return Column(
      spacing: 10,
      children: [
        const Divider(),
        OutputDestination(reader: reader),
        ConstrainedBox(
          constraints: mobile
              ? const BoxConstraints.tightFor(height: 42)
              : const BoxConstraints(minHeight: 42),
          child: Row(
            children: [
              Expanded(
                child: InkWell(
                  onTap: feedback ? onDetails : null,
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    mainAxisAlignment: MainAxisAlignment.center,
                    children: [
                      if (feedback)
                        feedbackText(reader, style: detail)
                      else
                        Text(
                          reader.activity ??
                              (batch
                                  ? '待生成 ${reader.remaining} 份 · 重名自动编号'
                                  : '重名自动编号，不覆盖原件'),
                          maxLines: 2,
                          overflow: TextOverflow.ellipsis,
                          style: reader.busy
                              ? detail.copyWith(color: progressColor)
                              : detail,
                        ),
                      if (reader.busy)
                        LinearProgressIndicator(
                          semanticsLabel: reader.activity,
                          color: progressColor,
                          minHeight: 2,
                          value: reader.batchProgress,
                        ),
                    ],
                  ),
                ),
              ),
              if (batch && !reader.busy)
                TextButton(
                  style: compactButton(),
                  onPressed: unavailable ? null : onSelected,
                  child: const Text('仅生成选中稿'),
                ),
              const SizedBox(width: 8),
              FilledButton(
                style: FilledButton.styleFrom(
                  backgroundColor: stopping ? progressColor : pine,
                  foregroundColor: Colors.white,
                  disabledBackgroundColor: stopping
                      ? muted
                      : pine.withValues(alpha: .38),
                  disabledForegroundColor: stopping
                      ? Colors.white
                      : Colors.white70,
                  minimumSize: const Size(99, 40),
                  padding: const EdgeInsets.symmetric(horizontal: 14),
                  tapTargetSize: MaterialTapTargetSize.shrinkWrap,
                ),
                onPressed: stopping
                    ? reader.stopping
                          ? null
                          : reader.stop
                    : reader.busy ||
                          reader.selected == null ||
                          unavailable && !batch
                    ? null
                    : onGenerate,
                child: Text(
                  stopping
                      ? reader.stopping
                            ? '正在停止…'
                            : '停止'
                      : reader.generateLabel,
                ),
              ),
            ],
          ),
        ),
      ],
    );
  }
}
