import 'dart:async';
import 'dart:io';
import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:desktop_drop/desktop_drop.dart';
import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';
import 'package:path/path.dart' as p;

import 'book.dart';
import 'collation_dialog.dart';
import 'example.dart';
import 'files.dart';
import 'fonts.dart';
import 'glyph_audit.dart';
import 'page_image.dart';
import 'panels.dart';
import 'proof_surface.dart';
import 'reader.dart';
import 'scan.dart';
import 'sheet.dart';
import 'thread_bound.dart';
import 'workbench.dart';

enum _Command {
  create,
  scan,
  edit,
  glyphAudit,
  collate,
  notes,
  example,
  select,
  copy,
  savePage,
  copyImage,
  longImage,
  threadBound,
  delete,
  deletePages,
  undo,
  restore,
  help,
  licenses,
}

typedef _Selection = ({
  OpenBook book,
  LayoutOptions options,
  BookOptions publication,
  ColumnRange? columns,
  bool complete,
});

class Workspace extends StatefulWidget {
  const Workspace({super.key, required this.reader, required this.fonts});

  final Reader reader;
  final BookFonts fonts;

  static Future<void> showHelp(BuildContext context) => showDialog<void>(
    context: context,
    builder: (context) => AlertDialog(
      title: const Text('墨叶使用说明'),
      scrollable: true,
      content: SizedBox(
        width: 420,
        child: Text(
          [
            '添加本地 $documentTypes。可从“更多操作”新建手编稿，用 # 加空格标记标题。空队列中的示例不参与生成。',
            '用“正文字体”和“输出格式”下拉菜单选字面和整书格式：PDF、EPUB 固定版或 HTML 仿真翻页书。翻页书是一个 .html 文件，用浏览器打开，不作为原稿导入。',
            '桌面点左栏的“更多配置”，一次展开一组，再点组名即可收起。点当前封面或纸样可直达“封面与纸张”。窄屏点底栏的“排版设置”。“书页背景”默认无背景，可从七款纸样中点选预览。普通文稿的印刷目录与正文共用同一纸样，不影响封面、保版原页或导航菜单。关闭“自动封面”仍可选纸。',
            '打开文稿后，右键点预览书页或打开“更多操作”，可保存当前封面、目录或正文页的高清 PNG。图片不含选区或高亮，目录会补齐页码。仅 macOS 可直接复制当前页图片。',
            '点“选页合成长图”输入正文页码（例如 1,3-4），不计封面和目录。按页码顺序去重，最多 ${PageImage.maxPages} 页，只生成一张 PNG。保存图片不改变整书的生成状态或输出格式。',
            '普通文稿可从“更多操作”选“分册与线装打印”，按卷或每册最大叶数另存 PDF。按书签分册，横向单面原大打印，左半向背后折，字面朝外，右侧装订。',
            '初次使用时开启智能排版、简转繁、移除版权页、自动封面，选用朱色句读、半边版心和玄金封面。以后沿用已保存的设置。“恢复默认排版”不改手填题签、校改或输出格式。',
            if (!mobile)
              Platform.isMacOS ? '按 ⌘? 或 F1 查看本说明，也可从“墨叶”菜单打开。' : '按 F1 查看本说明。',
            '点预览下方的“提示 N 项”查看导入、用字和缺字详情。提示不代表失败。队列用蓝色显示生成进度，绿色表示已生成，红色表示失败。',
            '普通 PDF 按文字层和书签重排。图片扫描件需先做 OCR，加密或禁止复制的文件不导入。',
            if (Platform.isMacOS) '“古籍 OCR”仅在本机识别竖排繁体扫描 PDF 或单张 JPG、PNG。选物理页后逐页核对，双页先右后左。点图文互查，“版面分区”可调整正文和双行夹注。校稿自动保存到本机，可从同一入口续校或删除；加入队列后作为独立手编稿排印，默认保留原字。',
            '用“添加文档”重新打开本版生成的整书 PDF，有无封面均可。核验通过的本版和旧版墨叶成书在队列中标为“保版”。墨叶的纯正文输出和缺少分部标记的早期开发版 PDF 不能换签或重排。',
            '开启“自动封面”可换色或编辑题签，关闭则另存无封面版，仍保留目录。重新添加成书时按原书名和作者拟签，不沿用上次手填的题签。',
            '保版不改变书目、目录和正文。若要重排、简转繁、移除版权页或校改，请添加原始文稿。原页预览或图版导出不可用时，仍可换签并另存 PDF。',
            '保版导出的图版 EPUB 保留原书书签和跳转，目录和正文是图片，不可选字。含新封面最多 32,764 页，图片总量须小于 4 GiB。保版 HTML 要求本机能渲染原页，不受图版 EPUB 页数限制。',
            '保版预览按原书书签、目录栏、版心和注号跳页。总目标题通往分目，下方页码直达正文。点“详情”或“提示 N 项”可查看当前原件页码，它不随封面增删改变。',
            'Kindle 支持无压缩、PalmDOC 和 HUFF/CDIC 压缩的 MOBI7 或 KF8 文字书，合订本只取 KF8。任一版本受保护或限制复制时不导入整本。不支持字典类电子书、复刻版或 KFX。',
            '“简转繁”使用本地词典。开启后预览、复制和生成都使用繁体，手填题签照录。请核对专名与多义字。关闭后恢复当前校改稿的原字，不改写源文件。',
            '重开带有效转换标记的墨叶文字 EPUB 时，沿用成书用字，关闭“简转繁”也不能还原转换前的原稿。已转过的早期无标记文字书，请关闭“简转繁”（保留原字），或从原稿重新生成。',
            '“移除版权页”仅在预览和导出时跳过明确识别的独立版权页或章节，不删混排正文或手编稿，不修改原件。原位置被隐藏时转到下一段，书末回到上一段。若整稿被跳过，在“更多配置 → 文稿处理”（窄屏为“排版设置”）中关闭此项，桌面会重试选中的失败稿；移动端请重新添加。',
            '正文字体只替换正文、目录和版心的汉字，封面题签保持全字齊楷。“更多操作 → 缺字与异体字清单”可定位原文方框、核对字形，并用其他内置字体按原码点补排。仍无字形时，预览和成书都用方框标示。',
            '“两种底本对勘”以选中稿为甲本，另开乙本或从队列选择。逐处取舍后排印新副本。校记可附在书末，或在副本的“更多操作”中查阅、复制。',
            '桌面悬停小样可看名称，收起“更多配置”后左上角仍显示当前组合。触控面板可点小样或下方名称。开启“自动封面”后，在“封面配色”中点“＋”或“自定义”，拖动色相、浓淡和明暗看本书白签效果，也可点选常用色或输入色码。点“应用底色”才会保存。',
            '“编辑题签”只改本书封面，清空标题恢复自动书名，清空署名可隐藏。可保存排版偏好和自定义模板，退出后不恢复排印队列。',
            '桌面在“文字排版”点版式小样直接套用，“默认排版”只恢复正文版式。在“标点”选“白文”只隐去标点，不换版式或删除原文。点“古籍版式模板”可调版框、鱼尾并保存组合。“篇题与标记”可开关篇题波浪线，转到正文后可用“专名直线”标记本段文字。窄屏在“排版设置”中操作。重新打开或替换原稿后不保留可编辑的标记，请先导出。',
            if (!mobile) 'Ctrl / ⌘ + O 多选文档，加 Shift 选择文件夹。也可拖入文件和文件夹，子文件夹会一起扫描。Delete 移除选中的文稿。',
            '点击题签进入印刷目录。智能排版可为分卷长稿生成总目和分目。在总目点卷名进入分目，点下方朱色页码或“待排”直达正文；没有分目的卷和普通篇目点整栏均可进入正文。',
            '“待排”篇目点击后才定位，回目录可见已排页码，生成时会补齐全部页码。点正文版心上部回目录首页，下部回对应目录页；点分目版心回总目。点配对注号往返原文和注释。封面和目录不计入正文页码。',
            '智能排版识别到题序、注释或集评等小节时，可点页顶的“校本书签”跳转。朱印不计入正文，校本小节不印入目录。',
            '点预览下方的“样页”查看注释、夹注或诗词，点“返回原页”回到原来的位置。只查开篇前 8 页和已排正文，各取首处，跳过当前正文页。没有入口不代表整本书都没有。样页是正文原页，不额外印入成书。',
            '点页码跳页，点正文两侧或横滑翻页。触屏双击或捏合缩放。长按选列，可复制或单删；再点末列可跨页、反选，包含首尾和夹注。',
            '在已入队的可重排正文点“校改”，点字或沿竖栏拖选同一段中的字，可改字、加减专名线或复制。夹注逐行选，避开注号与隐藏符号。输入框修改原字，组词后回车或点“确认”，按 Esc 取消。可逐次“撤销”或在输入框外按 ⌘Z / Ctrl+Z。“完成校改”恢复阅读，退出前请另行生成。',
            '用“删页”或“更多操作”输入正文页码，例如 1,3,5-8。可撤销最近一批删除或恢复全部正文。',
            if (!mobile) ...[
              '宽窗口点书页中央进入放大预览，封面单独显示，目录和正文从右向左对开。点一页选中它，右键只保存所点页。点最左外缘翻下一对、最右外缘翻上一对，点“完成”退出。',
              '主窗口和放大预览中，把鼠标指向书页，滚轮向上放大、向下缩小到整页；放大后可拖动查看。触控板可捏合缩放。',
              '方向键或 Page Up / Down 翻页。Ctrl / ⌘ 配合 G 跳页、= 放大、- 缩小、0 复位。Esc 退出选列或放大。',
              'Ctrl / ⌘ + Enter（含小键盘）按队列生成，Ctrl / ⌘ + E 只生成选中稿。进度显示本批第几份、当前步骤和已写页数（含封面、目录）。总页数确定后才显示，页数写齐还要等保存完成。',
              '点“停止”或再按 Ctrl / ⌘ + Enter 可中途停下本书，处理当前页或嵌入字体时可能需要稍等。已进入保存的文件会按实际结果计入。继续生成从头写未完成的书，不重复已完成项。失败稿可修复原件后重试。切换格式或文件夹会开始新批次。',
              '扫描文档或生成时，关闭窗口会先等待扫描结束或请求停止生成。扫描中的新稿不会加入队列。看到提示后再次关闭即可退出。',
              '选好保存位置后，点“保存到”旁的文件夹图标或名称即可打开文件夹，无需先生成。窄窗口可在“排版设置”或“导出”中分别打开或更改保存位置。',
              '勾选“下次沿用”只记住所选的保存文件夹。取消勾选立即清除记录，本次仍可使用。文件夹不可用或授权失效时，请点“更改…”重新选择。',
              '“统一队列样式”将选中稿的排版、书页背景和封面样式应用到整批；题签文字和正文校改仍按书保留。保版成书只接收“自动封面”和“封面配色”，以保版成书为准时也只统一这两项。',
              '双击已生成的行打开成品，右键或点行尾状态定位文件。旧文件不会被覆盖。',
            ] else
              '在底栏切换文稿或打开设置。导出时在系统面板保存或分享选中的一份。',
            '校改不修改原件。移除、清空或退出前，请先导出需要保留的修改。',
          ].join('\n\n'),
        ),
      ),
      actions: [
        TextButton(
          onPressed: () => Navigator.pop(context),
          child: const Text('好'),
        ),
      ],
    ),
  );

  @override
  State<Workspace> createState() => _WorkspaceState();
}

class _WorkspaceState extends State<Workspace> {
  Reader get reader => widget.reader;
  final _transform = TransformationController();
  final _viewport = GlobalKey();
  final _proofSurface = GlobalKey<ProofSurfaceState>();
  int? _proofSession;
  bool get _proofing =>
      _proofSession != null && _proofSession == reader.book?.session;
  BookPage? _previousPage;
  OpenBook? _previousBook;
  Future<void>? _loadingPage;
  int _previewRevision = 0;
  ui.Image? _originalImage;
  ReadingSpread? _spread;
  ui.Image? _partnerImage;
  List<String> _partnerWarnings = const [];
  int _spreadRevision = 0;
  bool _loadingSpread = false;
  String? _spreadError;
  bool _wide = false;
  bool _focused = false;
  bool _expanded = false;
  bool _dragging = false;
  _Selection? _selection;
  List<String> _previewWarnings = const [];

  bool get _body => reader.part == BookPart.body && reader.page != null;
  bool get _textBody => _body && reader.edition == null;
  _Selection? get _activeSelection =>
      _textBody &&
          _selection?.book == reader.book &&
          _selection?.publication == reader.publication &&
          _selection?.options == reader.options
      ? _selection
      : null;
  List<String> get _warnings => [
    ...?reader.selected?.warnings ?? reader.book?.warnings,
    ?reader.sampleWarning,
    ..._previewWarnings,
    ..._partnerWarnings,
  ];
  bool get _outline => reader.part == BookPart.contents;
  BookPage? get _visiblePage => reader.visiblePage;
  Progress get _bodyProgress => _spread?.body ?? reader.progress;
  Progress get _visibleProgress => _outline
      ? _spread?.contents ?? reader.outlinePreview!.progress
      : _bodyProgress;
  bool get _paged => reader.part != BookPart.cover && _visiblePage != null;
  bool get _reading => _wide && _focused;
  bool get _canEdit => !reader.showingExample && _textBody;
  double get _scale => _transform.value.getMaxScaleOnAxis();
  String get _progress {
    if (reader.edition case final edition?) {
      return '目录 ${edition.contentsPages} 页  ·  正文 ${edition.bodyPages} 页  ·  ${edition.outline.length} 个原书书签';
    }
    final (ready: ready, total: total) = _bodyProgress;
    final headings = reader.outline.length;
    return '正文${total == null ? '已排 $ready 页' : ' $total 页'}  ·  '
        '${headings == 0 ? '无章节，目录仅列书名' : '$headings 项目录'}';
  }

  @override
  void initState() {
    super.initState();
    _resetView();
    reader.addListener(_changed);
    _scheduleSamples();
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    final size = MediaQuery.paddingOf(context)
        .deflateSize(MediaQuery.sizeOf(context));
    final wide = size.width >= 900 && size.height >= 610;
    if (_wide == wide) return;
    _wide = wide;
    if (_focused) {
      _transform.value = Matrix4.identity();
      _updateSpread();
    }
  }

  @override
  void dispose() {
    reader.removeListener(_changed);
    _originalImage?.dispose();
    _partnerImage?.dispose();
    _transform.dispose();
    if (mobile && _focused) {
      unawaited(SystemChrome.setEnabledSystemUIMode(SystemUiMode.edgeToEdge));
    }
    super.dispose();
  }

  // Share the current decoded leaf between the desk and enlarged view.
  // A late frame must not appear under another page's hit targets.
  Future<void> _decodeOriginal(OriginalPage original, int revision) async {
    final image = await decodeOriginal(original);
    if (!mounted || revision != _previewRevision) {
      image.dispose();
    } else {
      _originalImage = image;
    }
  }

  void _releaseSpread() {
    _spreadRevision++;
    _partnerImage?.dispose();
    _partnerImage = null;
    _partnerWarnings = const [];
    _spread = null;
    _loadingSpread = false;
    _spreadError = null;
  }

  void _updateSpread() {
    if (!_reading || !_paged || reader.busy && _loadingSpread) {
      _releaseSpread();
    } else if (_spread == null &&
        !_loadingSpread &&
        _spreadError == null &&
        !reader.busy) {
      _loadingSpread = true;
      unawaited(_loadSpread(_visiblePage!, ++_spreadRevision));
    }
  }

  Future<void> _loadSpread(BookPage page, int revision) async {
    bool valid() =>
        mounted && revision == _spreadRevision && page == _visiblePage;
    ui.Image? image;
    var warnings = const <String>[];
    try {
      final spread = await reader.readSpread();
      if (!valid()) return;
      final other = spread?.partner(page);
      if (other?.original case final original?) {
        image = await decodeOriginal(original);
      } else if (other != null) {
        final preview = widget.fonts.preparePreview(other);
        warnings = preview.warnings;
        await preview.loading;
      }
      if (!valid()) {
        image?.dispose();
        return;
      }
      setState(() {
        _spread = spread;
        _partnerImage = image;
        _partnerWarnings = warnings;
        _loadingSpread = false;
      });
    } on Exception catch (error) {
      if (!valid()) return;
      setState(() {
        _spreadError = '对页载入失败：$error';
        _loadingSpread = false;
      });
    }
  }

  void _resetView() {
    // A selection belongs to a particular document revision and layout, not
    // just to a page number. Only body navigation may keep its endpoints.
    _selection = _canEdit ? _activeSelection : null;
    final page = _visiblePage;
    if (page != null &&
        _spread?.partner(page) == _previousPage &&
        _previousPage != null) {
      final image = _originalImage;
      final warnings = _previewWarnings;
      _originalImage = _partnerImage;
      _previewWarnings = _partnerWarnings;
      _partnerImage = image;
      _partnerWarnings = warnings;
      _previousPage = page;
      _loadingPage = null;
      return;
    }
    _releaseSpread();
    _previewRevision++;
    _originalImage?.dispose();
    _originalImage = null;
    if (page?.original case final original?) {
      _previewWarnings = const [];
      _loadingPage = _decodeOriginal(original, _previewRevision);
    } else {
      final preview = page == null ? null : widget.fonts.preparePreview(page);
      _previewWarnings = preview?.warnings ?? const [];
      _loadingPage = preview?.loading;
    }
    final sameLeafNewStyle =
        reader.book == _previousBook &&
        page != null &&
        page.part == _previousPage?.part &&
        page.index == _previousPage?.index &&
        (page.face != _previousPage?.face ||
            page.paper != _previousPage?.paper);
    if (!sameLeafNewStyle) _transform.value = Matrix4.identity();
    _previousPage = page;
    _previousBook = reader.book;
  }

  void _changed() {
    if (!_proofing || reader.part != BookPart.body || reader.edition != null) {
      _proofSession = null;
    }
    if (!mobile && (reader.writingBooks || reader.scanning)) _focused = false;
    if (_previousPage != _visiblePage) _resetView();
    _updateSpread();
    _scheduleSamples();
    setState(() {});
  }

  void _scheduleSamples() {
    if (reader.busy ||
        reader.page == null ||
        reader.edition != null ||
        reader.samples != null ||
        reader.sampleWarning != null) {
      return;
    }
    WidgetsBinding.instance.addPostFrameCallback((_) {
      if (mounted) unawaited(reader.checkSamples());
    });
  }

  void _focus(bool value) {
    _transform.value = Matrix4.identity();
    setState(() {
      _focused = value;
      _updateSpread();
    });
    if (mobile) {
      unawaited(
        SystemChrome.setEnabledSystemUIMode(
          value ? SystemUiMode.immersiveSticky : SystemUiMode.edgeToEdge,
        ),
      );
    }
  }

  void _escape() {
    if (_proofing) {
      if (_proofSurface.currentState?.escape() != true) _toggleProof();
    } else if (_activeSelection != null) {
      setState(() => _selection = null);
    } else if (_focused) {
      _focus(false);
    } else {
      _zoom(1);
    }
  }

  void _toggleProof() {
    if (reader.busy || !_canEdit) return;
    setState(() {
      _selection = null;
      _proofSession = _proofing ? null : reader.book!.session;
    });
  }

  void _undo() {
    if (_workspaceShortcut && _canEdit && !reader.busy && reader.canUndo) {
      unawaited(reader.undo());
    }
  }

  void _select([int? column]) {
    _proofSession = null;
    final page = reader.page;
    if (page == null || !_textBody || reader.busy) return;
    final pending = _activeSelection;
    final first = pending?.complete == false ? pending?.columns?.start : null;
    final point = column == null ? null : (index: page.index, column: column);
    setState(
      () => _selection = (
        book: reader.book!,
        options: reader.options,
        publication: reader.publication,
        columns: point == null ? null : ColumnRange(first ?? point, point),
        complete: !_canEdit || first != null && point != null,
      ),
    );
  }

  void _zoom(double scale) {
    final size = _viewport.currentContext?.size;
    if (size != null) zoomAt(_transform, size, scale);
  }

  bool _canTurn(bool back) {
    if (!_paged || reader.busy) return false;
    if (_reading) return _adjacent(back) != null;
    final index = _visiblePage!.index;
    final total = _visibleProgress.total;
    return back ? index > 0 : total == null || index + 1 < total;
  }

  Future<void> _goTo(int index) =>
      _outline ? reader.loadOutline(index) : reader.goTo(index);

  PageAddress? _adjacent(bool back) =>
      _spread?.turn(back, cover: reader.publication.style.cover);

  void _turn(int delta) {
    if (reader.busy || reader.edition?.canRender == false) return;
    if (reader.part == BookPart.cover && delta > 0) {
      unawaited(
        _reading ? reader.loadOutline(0) : reader.view(BookPart.contents),
      );
    } else if (_reading) {
      final target = _adjacent(delta < 0);
      if (target == null) return;
      unawaited(switch (target.part) {
        BookPart.cover => reader.view(BookPart.cover),
        BookPart.contents => reader.loadOutline(target.index),
        BookPart.body => reader.goTo(target.index),
      });
    } else if (_canTurn(delta < 0)) {
      unawaited(_goTo(_visiblePage!.index + delta));
    }
  }

  Source? get _selectionAnchor {
    final range = _activeSelection?.columns;
    if (range == null) return null;
    final anchor = reader.page?.glyphs
        .where(
          (g) => range.contains((index: reader.page!.index, column: g.column)),
        )
        .firstOrNull;
    return anchor?.source;
  }

  void _configure(LayoutOptions options) {
    unawaited(reader.configure(options, at: _selectionAnchor));
  }

  Future<void> _jumpToPage() async {
    if (reader.busy ||
        _visiblePage == null ||
        reader.edition?.canRender == false) {
      return;
    }
    final progress = _visibleProgress;
    final form = GlobalKey<FormState>();
    int? target;
    final number = await showDialog<int>(
      context: context,
      builder: (context) {
        void submit() {
          if (form.currentState!.validate()) Navigator.pop(context, target);
        }

        return AlertDialog(
          title: Text(_outline ? '跳转到目录页' : '跳转到正文页'),
          content: Form(
            key: form,
            child: TextFormField(
              autofocus: true,
              decoration: InputDecoration(
                labelText: '页码',
                helperText: progress.total == null
                    ? '已排 ${progress.ready} 页，可继续向后跳转'
                    : '共 ${progress.total} 页',
              ),
              keyboardType: TextInputType.number,
              inputFormatters: [FilteringTextInputFormatter.digitsOnly],
              validator: (value) {
                final n = target = int.tryParse(value ?? '');
                if (n == null || n < 1) return '请输入正整数页码';
                if (progress.total != null && n > progress.total!) {
                  return '不能超过末页';
                }
                return null;
              },
              onFieldSubmitted: (_) => submit(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(onPressed: submit, child: const Text('跳转')),
          ],
        );
      },
    );
    if (!mounted || number == null) return;
    await _goTo(number - 1);
  }

  Future<void> _edit([Manuscript? initial]) async {
    final draft = await showDialog<Manuscript>(
      context: context,
      barrierDismissible: false,
      builder: (_) => EditorDialog(initial: initial),
    );
    if (mounted && draft != null) {
      await reader.openDraft(draft, replace: initial != null);
    }
  }

  Future<void> _bookmarks() async {
    final book = reader.book!;
    final selected = await showDialog<int>(
      context: context,
      builder: (_) =>
          BookmarkDialog(book: book, current: reader.currentBookmark),
    );
    if (!mounted || selected == null || reader.busy || reader.book != book) {
      return;
    }
    setState(() => _selection = null);
    if (book.edition case final edition?) {
      return reader.goTo(edition.outline[selected].index);
    }
    await reader.jump(book.outline[selected]);
  }

  Future<void> _confirmEdit(
    String title,
    Future<void> Function() apply, {
    String? detail,
    bool restore = false,
  }) async {
    final page = reader.page;
    final book = reader.book;
    final selection = _activeSelection;
    if (reader.busy || (restore ? !reader.canRestore : !_canEdit)) return;
    final confirmed = await showDialog<bool>(
      context: context,
      builder: (context) => AlertDialog(
        title: Text(title),
        scrollable: true,
        content: Text(
          restore
              ? '恢复本次打开时的正文，清除全部删除、改字和专名线记录。当前排版、原件和已生成的文件不变。'
              : '${detail ?? ''}原文和夹注会一起移除，后文自动接排。本次可整批撤销，不改原件和已生成的文件。',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('取消'),
          ),
          FilledButton(
            style: restore
                ? null
                : FilledButton.styleFrom(backgroundColor: seal),
            onPressed: () => Navigator.pop(context, true),
            child: Text(restore ? '确认恢复' : '确认删除'),
          ),
        ],
      ),
    );
    if (mounted &&
        confirmed == true &&
        reader.book == book &&
        reader.page == page &&
        _activeSelection == selection &&
        (restore || _canEdit) &&
        !reader.busy) {
      await apply();
    }
  }

  Future<void> _removePages() async {
    final page = reader.page;
    if (page == null || !_canEdit || reader.busy) return;
    final form = GlobalKey<FormState>();
    PageRanges? ranges;
    final result = await showDialog<PageRanges>(
      context: context,
      builder: (context) {
        void submit() {
          if (form.currentState!.validate()) Navigator.pop(context, ranges);
        }

        return AlertDialog(
          title: const Text('删除指定正文页'),
          scrollable: true,
          content: Form(
            key: form,
            child: TextFormField(
              initialValue: '${page.index + 1}',
              autofocus: true,
              selectAllOnFocus: true,
              autovalidateMode: AutovalidateMode.onUserInteractionIfError,
              autocorrect: false,
              decoration: const InputDecoration(
                labelText: '页码或范围',
                helperText: '例如 1,3,5-8。只按当前正文页码，不含封面或目录。',
                helperMaxLines: 3,
                errorMaxLines: 3,
              ),
              validator: (value) {
                try {
                  ranges = PageRanges.parse(
                    value ?? '',
                    total: _bodyProgress.total,
                  );
                  return null;
                } on FormatException catch (error) {
                  return error.message;
                }
              },
              onFieldSubmitted: (_) => submit(),
            ),
          ),
          actions: [
            TextButton(
              onPressed: () => Navigator.pop(context),
              child: const Text('取消'),
            ),
            FilledButton(onPressed: submit, child: const Text('下一步')),
          ],
        );
      },
    );
    if (mounted && result != null && reader.page == page) {
      await _confirmEdit(
        '删除正文第 ${result.label} 页？',
        () => reader.removePages(result),
        detail: '共 ${result.count} 页，按删除前的页码一次处理。',
      );
    }
  }

  Future<void> _copy({int? column}) async {
    if (!_textBody) return;
    final page = reader.page!;
    final kind = reader.options.traditional ? '排印文字' : '原文';
    final text = column == null
        ? page.sourceText
        : page.glyphs
              .where((g) => g.column == column)
              .map((g) => g.text)
              .join();
    String status;
    try {
      await Clipboard.setData(ClipboardData(text: text));
      status = column == null ? '已复制本页$kind' : '已复制所选栏$kind';
    } on PlatformException catch (error) {
      status = '无法复制：${error.message ?? error.code}';
    }
    if (mounted) {
      ScaffoldMessenger.of(context)
          .showSnackBar(SnackBar(content: Text(status)));
    }
  }

  Rect get _shareOrigin => Rect.fromCenter(
    center: MediaQuery.sizeOf(context).center(Offset.zero),
    width: 1,
    height: 1,
  );

  Future<void> _pageImage(_Command command) async {
    final page = _visiblePage;
    if (page == null || reader.busy || reader.showingExample) return;
    if (command == _Command.copyImage) {
      await reader.exportImage(
        widget.fonts,
        PageImage(page),
        _shareOrigin,
        copy: true,
      );
      return;
    }
    final long = command == _Command.longImage;
    final total = _bodyProgress.total;
    final first = (reader.page?.index ?? 0) + 1;
    var input = total == first ? '$first' : '$first-${first + 1}';
    final folder = reader.outputDirectory;
    final action = await showDialog<(PageImage, bool)>(
      context: context,
      builder: (context) => StatefulBuilder(
        builder: (context, update) {
          PageImage? image;
          String? error;
          try {
            image = PageImage(
              page,
              pages: long ? PageRanges.parse(input, total: total) : null,
            );
          } on FormatException catch (e) {
            error = e.message;
          }
          VoidCallback? save(bool share) => image == null
              ? null
              : () => Navigator.pop(context, (image!, share));
          return AlertDialog(
            title: Text(long ? '选页合成长图' : '保存当前页 PNG'),
            scrollable: true,
            content: SizedBox(
              width: 340,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                mainAxisSize: MainAxisSize.min,
                spacing: 12,
                children: [
                  if (long) ...[
                    const Text(
                      '只用正文页码，不含封面和目录。按页码从小到大竖向拼接，最多 ${PageImage.maxPages} 页。',
                    ),
                    TextFormField(
                      autofocus: true,
                      selectAllOnFocus: true,
                      autocorrect: false,
                      initialValue: input,
                      decoration: InputDecoration(
                        labelText: total == null ? '正文页码' : '正文页码（共 $total 页）',
                        hintText: '例如 1,3-4',
                        errorText: error,
                        errorMaxLines: 3,
                      ),
                      onChanged: (value) => update(() => input = value),
                      onFieldSubmitted: (_) => save(false)?.call(),
                    ),
                  ] else if (error != null)
                    Text(error, style: const TextStyle(color: seal))
                  else
                    Text(image!.label),
                  if (image != null)
                    Semantics(
                      liveRegion: true,
                      child: Text(
                        '${image.count} 页 → 1 张 PNG · ${image.width} × ${image.height} 像素',
                        style: const TextStyle(
                          color: pine,
                          fontWeight: FontWeight.w600,
                        ),
                      ),
                    ),
                  if (!mobile)
                    if (folder == null)
                      const Text('另选本次保存位置，不改变整书设置。', style: detail)
                    else
                      Tooltip(
                        message: folder.path,
                        child: Text(
                          '保存到「${p.basename(folder.path)}」，重名自动编号。',
                          style: detail,
                        ),
                      ),
                ],
              ),
            ),
            actions: [
              TextButton(
                onPressed: () => Navigator.pop(context),
                child: const Text('取消'),
              ),
              if (Platform.isAndroid)
                TextButton(onPressed: save(true), child: const Text('分享…')),
              FilledButton(
                onPressed: save(false),
                child: Text(
                  Platform.isIOS
                      ? '保存或分享…'
                      : !mobile && folder == null
                      ? '选择文件夹…'
                      : '保存 PNG',
                ),
              ),
            ],
          );
        },
      ),
    );
    if (!mounted || action == null || _visiblePage != page || reader.busy) {
      return;
    }
    await reader.exportImage(
      widget.fonts,
      action.$1,
      _shareOrigin,
      share: action.$2,
    );
  }

  List<PopupMenuEntry<_Command>> _imageActions() => [
    const PopupMenuItem(value: _Command.savePage, child: Text('保存当前页 PNG…')),
    if (Platform.isMacOS)
      const PopupMenuItem(value: _Command.copyImage, child: Text('复制当前页图片')),
    PopupMenuItem(
      enabled: reader.edition?.canRender != false,
      value: _Command.longImage,
      child: const Text('选页合成长图…'),
    ),
    if (!reader.showingExample && reader.edition == null)
      const PopupMenuItem(value: _Command.threadBound, child: Text('分册与线装打印…')),
  ];

  PopupMenuItem<_Command> _copyItem() => PopupMenuItem(
    value: _Command.copy,
    child: Text(reader.options.traditional ? '复制本页排印文字' : '复制本页原文'),
  );

  Future<void> _pageMenu(TapUpDetails details) async {
    final page = _visiblePage;
    if (page == null || reader.busy) return;
    final overlay =
        Overlay.of(context).context.findRenderObject()! as RenderBox;
    final position = overlay.globalToLocal(details.globalPosition);
    final command = await showMenu<_Command>(
      context: context,
      position: RelativeRect.fromSize(position & Size.zero, overlay.size),
      items: [..._imageActions(), if (_reading && _textBody) _copyItem()],
    );
    if (mounted && _visiblePage == page && command != null) {
      await _menuAction(command);
    }
  }

  Future<void> _menuAction(_Command command) async {
    switch (command) {
      case _Command.create:
        await _edit();
      case _Command.scan:
        await openScan(context, reader);
      case _Command.edit:
        await _edit(reader.draft);
      case _Command.glyphAudit:
        await openGlyphAudit(context, reader, widget.fonts);
      case _Command.collate:
        await openCollation(context, reader);
      case _Command.notes:
        await showNotes(context, reader.collationNotes!);
      case _Command.example:
        await reader.openDraft(example);
      case _Command.select:
        _select();
      case _Command.copy:
        await _copy();
      case _Command.copyImage || _Command.savePage || _Command.longImage:
        await _pageImage(command);
      case _Command.threadBound:
        final source = reader.selected?.book;
        final action = await showDialog<(PrintBinding, bool)>(
          context: context,
          builder: (_) => ThreadBoundDialog(folder: reader.outputDirectory),
        );
        if (mounted &&
            action != null &&
            !reader.busy &&
            source == reader.selected?.book) {
          await reader.exportThreadBound(
            widget.fonts,
            action.$1,
            _shareOrigin,
            share: action.$2,
          );
        }
      case _Command.delete:
        if (_canEdit) {
          await _confirmEdit(
            '删除第 ${reader.page!.index + 1} 页？',
            () => reader.remove(null),
          );
        }
      case _Command.deletePages:
        await _removePages();
      case _Command.undo:
        await reader.undo();
      case _Command.restore:
        await _confirmEdit('恢复全部正文？', reader.restore, restore: true);
      case _Command.help:
        await _help();
      case _Command.licenses:
        showLicensePage(
          context: context,
          applicationName: '墨叶',
          applicationVersion: appBuildNumber == null
              ? appBuildName
              : '$appBuildName（构建 $appBuildNumber）',
        );
    }
  }

  Future<void> _help() => Workspace.showHelp(context);

  List<PopupMenuEntry<_Command>> _edits() => [
    if (_canEdit) ...[
      const PopupMenuItem(value: _Command.delete, child: Text('删除本页')),
      const PopupMenuItem(value: _Command.deletePages, child: Text('删除指定页…')),
    ],
    if (_canEdit && reader.canUndo)
      PopupMenuItem(value: _Command.undo, child: Text(reader.undoLabel)),
    if (_canEdit && reader.canRestore)
      const PopupMenuItem(value: _Command.restore, child: Text('恢复全部正文')),
  ];

  Widget _menu({bool touch = false}) => PopupMenuButton<_Command>(
    tooltip: '更多操作',
    enabled: !reader.busy,
    onSelected: _menuAction,
    itemBuilder: (context) => [
      const PopupMenuItem(value: _Command.create, child: Text('新建文稿')),
      if (Platform.isMacOS)
        const PopupMenuItem(value: _Command.scan, child: Text('古籍 OCR…')),
      if (reader.draft != null)
        PopupMenuItem(
          value: _Command.edit,
          child: Text(reader.showingExample ? '编辑示例' : '编辑文稿'),
        ),
      if (reader.selected?.book != null && reader.edition == null) ...[
        const PopupMenuItem(
          value: _Command.glyphAudit,
          child: Text('缺字与异体字清单…'),
        ),
        const PopupMenuItem(value: _Command.collate, child: Text('两种底本对勘…')),
        if (reader.collationNotes != null)
          const PopupMenuItem(value: _Command.notes, child: Text('查看校记…')),
      ],
      if (_textBody) ...[
        const PopupMenuDivider(),
        PopupMenuItem(
          value: _Command.select,
          child: Text(_canEdit ? '选列删除' : '选取一栏'),
        ),
        _copyItem(),
        ..._edits(),
      ],
      if (!reader.showingExample && _visiblePage != null) ...[
        const PopupMenuDivider(),
        ..._imageActions(),
      ],
      const PopupMenuDivider(),
      const PopupMenuItem(value: _Command.example, child: Text('用示例新建')),
      const PopupMenuItem(value: _Command.help, child: Text('使用说明')),
      const PopupMenuItem(value: _Command.licenses, child: Text('字体及开源许可')),
    ],
    child: SizedBox(
      width: touch ? 44 : 28,
      height: touch ? 44 : 28,
      child: const Icon(Icons.more_horiz, color: pine),
    ),
  );

  Future<void> _export({bool choose = false, bool all = false}) async {
    if (reader.busy || reader.selected == null) return;
    bool share = false;
    var selectedFormat = reader.format;
    if (choose || mobile) {
      final batch = !mobile && reader.queue.length > 1;
      final edition = reader.edition;
      String saveHint(BookFormat format) {
        if (format.unavailableReason(edition) case final reason?) return reason;
        if (edition != null && format == BookFormat.epub) {
          return '图版 EPUB，正文为图片，不能选取文字';
        }
        if (format == BookFormat.html) return '单个翻页书文件，保存后用浏览器打开';
        return Platform.isIOS ? '在分享面板中选择“存储到文件”' : '保存到本地';
      }

      final action = await showModalBottomSheet<(BookFormat, bool, bool)>(
        context: context,
        showDragHandle: true,
        useSafeArea: true,
        builder: (context) => SafeArea(
          child: ListenableBuilder(
            listenable: reader,
            builder: (context, _) {
              final format = reader.format;
              final available = format.unavailableReason(edition) == null;
              return ListView(
                shrinkWrap: true,
                children: [
                  Padding(
                    padding: const EdgeInsets.symmetric(horizontal: 16),
                    child: Row(
                      spacing: 16,
                      children: [
                        const Text('输出格式', style: fieldLabel),
                        Expanded(
                          child: FormatPicker(reader: reader, touch: true),
                        ),
                      ],
                    ),
                  ),
                  if (batch)
                    ListTile(
                      leading: const Icon(Icons.library_books_outlined),
                      title: Text('批量生成 ${format.label}'),
                      subtitle: Text(
                        reader.remaining == reader.queue.length
                            ? '全部 ${reader.queue.length} 份'
                            : reader.remaining > 0
                            ? '继续生成剩余 ${reader.remaining} 份'
                            : '全部重新生成，重名自动编号',
                      ),
                      onTap: () =>
                          Navigator.pop(context, (format, false, true)),
                    ),
                  ListTile(
                    leading: const Icon(Icons.file_download_outlined),
                    title: Text('${batch ? '仅导出选中稿' : '导出'} ${format.label}'),
                    enabled: available,
                    subtitle: Text(saveHint(format)),
                    onTap: () => Navigator.pop(context, (format, false, false)),
                  ),
                  if (Platform.isAndroid && available)
                    ListTile(
                      leading: const Icon(Icons.share_outlined),
                      title: Text('分享 ${format.label}'),
                      onTap: () =>
                          Navigator.pop(context, (format, true, false)),
                    ),
                  if (!mobile)
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 16),
                      child: OutputDestination(
                        reader: reader,
                        touch: true,
                        dismiss: true,
                      ),
                    ),
                ],
              );
            },
          ),
        ),
      );
      if (action == null || !mounted) return;
      (selectedFormat, share, all) = action;
    }
    await reader.export(
      widget.fonts,
      selectedFormat,
      _shareOrigin,
      share: share,
      all: all,
    );
  }

  void _details() {
    final book = reader.book;
    final entry = reader.selected;
    final message = reader.message;
    final text = [
      if (book != null) ...[
        [book.title, if (book.author.isNotEmpty) book.author].join('  ·  '),
        _progress,
        if (reader.samples case final result?)
          '样页仅查开篇与已排正文，已检查前 ${result.checkedPages} 页，不列当前正文页。',
        if (_visiblePage?.original case final original?)
          '当前为原件第 ${original.index + 1} 页。原件页码不随封面增删改变。',
        if (book.outline.length > book.printedOutline.length)
          '另有 ${book.outline.length - book.printedOutline.length} 个校本小节，可从页顶书签跳转。',
        if ((reader.page?.notePairs ?? 0) > 0)
          '${reader.page!.notePairs} 对注号，可在正文与注释之间往返。',
        if (entry?.lastSaved case final receipt? when entry?.generated != null)
          '本次成书 ${receipt.result.pages} 页，其中正文 ${receipt.result.bodyPages} 页。',
      ],
      for (final warning in _warnings)
        if (message?.contains(warning) != true) warning,
      if (!mobile) ?entry?.path,
      ?entry?.outputPath,
      if (entry?.generated == null && entry?.lastSaved != null)
        '上次生成（不计入本批）：${entry!.lastSaved!.result.path}',
      ?message,
      for (final item in reader.queue)
        if (item.error != null && item.error != message)
          '${item.name}：${item.error}',
    ].join('\n\n');
    showDialog<void>(
      context: context,
      builder: (context) => AlertDialog(
        title: const Text('排版详情'),
        scrollable: true,
        content: SelectableText(text),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context),
            child: const Text('好'),
          ),
        ],
      ),
    );
  }

  Future<void> _openPanel({bool queue = false}) => showModalBottomSheet<void>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    showDragHandle: true,
    constraints: const BoxConstraints(maxWidth: 520),
    builder: (context) => SafeArea(
      child: SizedBox(
        height: math.min(540, MediaQuery.sizeOf(context).height * .76),
        child: ListenableBuilder(
          listenable: reader,
          builder: (context, _) => queue
              ? Padding(
                  padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                  child: DocumentQueue(reader: reader, inSheet: true),
                )
              : Column(
                  children: [
                    Padding(
                      padding: const EdgeInsets.symmetric(horizontal: 18),
                      child: Row(
                        children: [
                          const Expanded(
                            child: Text(
                              '更多配置',
                              style: TextStyle(
                                fontSize: 18,
                                fontWeight: FontWeight.w600,
                              ),
                            ),
                          ),
                          TextButton(
                            onPressed: () => Navigator.pop(context),
                            child: const Text('完成'),
                          ),
                        ],
                      ),
                    ),
                    if (reader.busy)
                      const LinearProgressIndicator(
                        color: progressColor,
                        minHeight: 2,
                      ),
                    if (reader.failed && reader.message != null) _feedback(),
                    Expanded(
                      child: SingleChildScrollView(
                        padding: const EdgeInsets.all(18),
                        child: Column(
                          children: [
                            LayoutPanel(
                              selectionAnchor: _selectionAnchor,
                              reader: reader,
                              fonts: widget.fonts,
                              onChange: _configure,
                            ),
                            if (!mobile)
                              OutputDestination(reader: reader, touch: true),
                          ],
                        ),
                      ),
                    ),
                  ],
                ),
        ),
      ),
    ),
  );

  Widget _sidebar(double width) => SizedBox(
    width: width,
    child: Material(
      color: surface,
      child: Padding(
        padding: EdgeInsets.symmetric(
          horizontal: 24,
          vertical: MediaQuery.sizeOf(context).height < (mobile ? 700 : 780)
              ? 10
              : 20,
        ),
        child: Column(
          children: [
            Row(
              spacing: 6,
              children: [
                Expanded(
                  child: DocumentHeader(
                    reader: reader,
                    subtitle: '古籍竖排  ·  本地生成',
                  ),
                ),
                if (!mobile && MediaQuery.textScalerOf(context).scale(13) > 18)
                  IconButton(
                    tooltip: reader.selected?.draft == null ? '新建文稿' : '编辑文稿',
                    icon: const Icon(Icons.edit_outlined),
                    onPressed: reader.busy
                        ? null
                        : () => _edit(reader.selected?.draft),
                  )
                else
                  TextButton.icon(
                    style: compactButton(),
                    icon: const Icon(Icons.edit_outlined, size: 15),
                    label: Text(
                      reader.selected?.draft == null ? '新建文稿' : '编辑文稿',
                    ),
                    onPressed: reader.busy
                        ? null
                        : () => _edit(reader.selected?.draft),
                  ),
                _menu(),
              ],
            ),
            const SizedBox(height: 10),
            Expanded(
              child: LayoutBuilder(
                builder: (context, box) => Column(
                  children: [
                    Expanded(child: DocumentQueue(reader: reader)),
                    const SizedBox(height: 14),
                    // Keep the queue header and at least one row in view.
                    ConstrainedBox(
                      constraints: BoxConstraints(
                        maxHeight: box.maxHeight - 114,
                      ),
                      child: LayoutPanel(
                        selectionAnchor: _selectionAnchor,
                        reader: reader,
                        fonts: widget.fonts,
                        onChange: _configure,
                        expanded: _expanded,
                        onToggle: () => setState(() => _expanded = !_expanded),
                      ),
                    ),
                  ],
                ),
              ),
            ),
            const SizedBox(height: 12),
            OutputPanel(
              reader: reader,
              onGenerate: () => _export(all: true),
              onSelected: _export,
              onDetails: _details,
            ),
          ],
        ),
      ),
    ),
  );

  Widget _tabs(bool touch) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (reader.book case final book?
          when book.outline.length > book.printedOutline.length ||
              book.edition?.canRender == true &&
                  book.edition!.outline.isNotEmpty)
        Tooltip(
          message: reader.edition == null ? '校本书签' : '原书书签',
          child: TextButton(
            style: compactButton(touch: touch),
            onPressed: reader.busy ? null : _bookmarks,
            child: Icon(Icons.bookmarks_outlined, size: touch ? 20 : 17),
          ),
        ),
      _partTabs(touch),
    ],
  );

  Widget _partTabs(bool touch) => Container(
    decoration: BoxDecoration(
      color: const Color(0xffe9e8e5),
      borderRadius: BorderRadius.circular(7),
    ),
    child: Row(
      mainAxisSize: MainAxisSize.min,
      children: [
        for (final tab in BookPart.values)
          if (tab != BookPart.cover || reader.publication.style.cover)
            Semantics(
              selected: reader.part == tab,
              child: TextButton(
                style:
                    compactButton(
                      color: reader.part == tab ? Colors.white : ink,
                      touch: touch,
                    ).copyWith(
                      minimumSize: WidgetStatePropertyAll(
                        Size(touch ? 49 : 47, touch ? 44 : 24),
                      ),
                      backgroundColor: WidgetStatePropertyAll(
                        reader.part == tab ? pine : Colors.transparent,
                      ),
                    ),
                onPressed:
                    reader.busy ||
                        tab != BookPart.cover &&
                            reader.edition?.canRender == false
                    ? null
                    : () => reader.view(tab),
                child: Text(tab.label),
              ),
            ),
      ],
    ),
  );

  Widget _previewHeader(bool touch) => SizedBox(
    height: touch ? 46 : 32,
    child: Row(
      children: [
        if (_proofing && touch)
          Expanded(child: _proofTools(touch))
        else
          Expanded(
            child: Text(
              reader.showingExample
                  ? '排版示例'
                  : reader.edition == null
                  ? '版面预览'
                  : '保版预览',
              style: const TextStyle(fontSize: 16, fontWeight: FontWeight.w600),
              maxLines: 1,
              overflow: TextOverflow.ellipsis,
            ),
          ),
        if (_visiblePage != null) ...[
          if (_canEdit && touch && !_proofing)
            TextButton(
              style: compactButton(touch: true),
              onPressed: reader.busy ? null : _toggleProof,
              child: const Text('校改'),
            ),
          if (!touch || !_proofing) _tabs(touch),
          Tooltip(
            message: touch ? '全屏阅读' : '放大预览',
            child: TextButton(
              style: compactButton(color: ink, touch: touch),
              onPressed: () => _focus(true),
              child: RotatedBox(
                quarterTurns: 1,
                child: Icon(Icons.open_in_full, size: touch ? 19 : 16),
              ),
            ),
          ),
        ],
      ],
    ),
  );

  Widget _enlargedHeader() {
    final options = reader.options;
    final buttonStyle = compactButton(color: ink).copyWith(
      backgroundColor: const WidgetStatePropertyAll(Color(0xffe8e8e7)),
      padding: const WidgetStatePropertyAll(
        EdgeInsets.symmetric(horizontal: 12),
      ),
    );
    Widget picker<T extends Object>(
      Map<T, String> names,
      T selected,
      ValueChanged<T> select,
    ) => PopupMenuButton<T>(
      enabled: !reader.busy,
      initialValue: selected,
      onSelected: select,
      itemBuilder: (_) => [
        for (final entry in names.entries)
          PopupMenuItem(value: entry.key, child: Text(entry.value)),
      ],
      child: Container(
        height: 25,
        padding: const EdgeInsets.symmetric(horizontal: 6),
        decoration: BoxDecoration(
          color: border,
          borderRadius: BorderRadius.circular(6),
        ),
        child: Row(
          spacing: 4,
          children: [
            Text(names[selected]!, style: const TextStyle(fontSize: 13)),
            const Icon(Icons.unfold_more, size: 15),
          ],
        ),
      ),
    );
    return Row(
      spacing: 6,
      mainAxisAlignment: MainAxisAlignment.spaceBetween,
      children: [
        _tabs(false),
        if (reader.edition != null)
          const Expanded(
            child: Text(
              '墨叶成书 · 原版只读',
              textAlign: TextAlign.center,
              style: fieldLabel,
            ),
          )
        else if (!_body)
          const Spacer(),
        if (_textBody) ...[
          picker(
            Punctuation.labels,
            options.punctuation,
            (v) => _configure(options.copyWith(punctuation: v)),
          ),
          picker(
            const {false: '完整版心', true: '半边版心'},
            options.halfRail,
            (v) => _configure(options.copyWith(halfRail: v)),
          ),
        ],
        if (reader.edition == null && reader.page != null) ...[
          picker(
            const {false: '保留原字', true: '简转繁'},
            options.traditional,
            (v) => _configure(options.copyWith(traditional: v)),
          ),
          picker(
            const {false: '保留版权页', true: '移除版权页'},
            options.omitCopyright,
            (v) => _configure(options.copyWith(omitCopyright: v)),
          ),
          if (!_body) const Text('正文字体', style: fieldLabel),
          Flexible(
            child: FacePicker(reader: reader, fonts: widget.fonts),
          ),
        ],
        TextButton(
          style: buttonStyle,
          onPressed: () => _focus(false),
          child: const Text('完成'),
        ),
      ],
    );
  }

  Widget _paper({bool background = false}) {
    final page = _visiblePage;
    if (page == null) {
      if (reader.edition?.canRender == false) {
        return const Center(
          child: Padding(
            padding: EdgeInsets.all(24),
            child: Text(Edition.noPreview, textAlign: TextAlign.center),
          ),
        );
      }
      return Center(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(24),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            spacing: 12,
            children: [
              if (reader.selected?.error case final error?)
                Text(error, style: const TextStyle(color: seal)),
              if (reader.outlineFailure case final error?)
                Text(error, style: const TextStyle(color: seal)),
              OutlinedButton(
                onPressed: reader.busy
                    ? null
                    : reader.showingExample
                    ? reader.resetToExample
                    : reader.reloadPreview,
                child: Text(reader.activity ?? '重新加载'),
              ),
            ],
          ),
        ),
      );
    }
    if (_loadingPage case final loading?) {
      final resource = page.original == null ? '字库' : '原页图像';
      return FutureBuilder<void>(
        key: ObjectKey(loading),
        future: loading,
        builder: (context, snapshot) {
          if (snapshot.hasError) {
            return Center(
              child: SingleChildScrollView(
                child: Column(
                  children: [
                    Text(
                      '$resource载入失败：${snapshot.error}',
                      style: const TextStyle(color: seal),
                    ),
                    OutlinedButton(
                      onPressed: () => setState(() {
                        _resetView();
                        _updateSpread();
                      }),
                      child: const Text('重试'),
                    ),
                  ],
                ),
              ),
            );
          }
          if (snapshot.connectionState != ConnectionState.done) {
            return Center(
              child: CircularProgressIndicator(semanticsLabel: '正在载入$resource'),
            );
          }
          return _sheet(page, background);
        },
      );
    }
    return _sheet(page, background);
  }

  Widget _sheet(BookPage page, bool background) {
    SheetPainter painter(BookPage leaf) => SheetPainter(
      leaf,
      reader.options,
      widget.fonts,
      originalImage: leaf == page ? _originalImage : _partnerImage,
      selection: _activeSelection?.columns,
      noteTarget: leaf == page && _body ? reader.noteTarget : null,
      sampleTarget: leaf == page
          ? reader.sample?.source ?? reader.proofTarget
          : null,
    );
    if (background) {
      return PreviewPaper(
        page: page,
        child: CustomPaint(painter: painter(page)),
      );
    }
    if (_loadingSpread) {
      return const Center(
        child: CircularProgressIndicator(semanticsLabel: '正在载入对页'),
      );
    }
    if (_spreadError case final error?) {
      return Center(
        child: TextButton(
          onPressed: () => setState(() {
            _spreadError = null;
            _updateSpread();
          }),
          child: Text('$error · 重试', style: const TextStyle(color: seal)),
        ),
      );
    }
    final spread = _spread;
    final partner = spread?.partner(page);
    bool activate(BookPage leaf) =>
        !reader.busy &&
        (leaf == _visiblePage ||
            spread != null &&
                spread == _spread &&
                reader.activateLeaf(spread, leaf));
    final paper = PreviewPaper(
      page: page,
      partner: partner,
      child: BookViewport(
        key: _viewport,
        painter: painter(page),
        partner: partner == null ? null : painter(partner),
        onLeft: spread?.left == page,
        expanded: _reading,
        transform: _transform,
        onTurn: _turn,
        onFocus: () => _focus(!_focused),
        activate: activate,
        onMenu: reader.showingExample || reader.busy ? null : _pageMenu,
        onSelect: _select,
        selecting: _activeSelection != null,
        links: (leaf) =>
            PageLinks(reader: reader, page: leaf, activate: activate),
      ),
    );
    if (!_proofing || !_canEdit) return paper;
    return ProofSurface(
      key: _proofSurface,
      reader: reader,
      leaves: spread == null ? [page] : [spread.right, ?spread.left],
      transform: _transform,
      activate: activate,
      child: paper,
    );
  }

  Widget _selectionBar(bool touch, _Selection selection) {
    final range = selection.columns;
    final single =
        range != null &&
        range.start == range.end &&
        range.start.index == reader.page?.index;
    final label = range == null
        ? _canEdit
              ? '点选起始列，可翻页选择结束列'
              : '请点选正文一列'
        : selection.complete
        ? range.label
        : '${range.label} 起 · 可翻页选末列';
    return Row(
      mainAxisAlignment: MainAxisAlignment.center,
      spacing: touch ? 0 : 6,
      children: [
        Flexible(
          child: Text(
            label,
            style: fieldLabel.copyWith(color: pine, fontSize: touch ? 14 : 12),
          ),
        ),
        if (single)
          TextButton(
            style: compactButton(touch: touch),
            onPressed: reader.busy
                ? null
                : () => _copy(column: range.start.column),
            child: const Text('复制'),
          ),
        if (_canEdit && range != null && (selection.complete || single))
          TextButton(
            style: compactButton(color: seal, touch: touch),
            onPressed: reader.busy
                ? null
                : () => _confirmEdit(
                    '删除正文${range.label}？',
                    () => selection.complete
                        ? reader.removeColumns(range)
                        : reader.remove(range.start.column),
                    detail: range.start == range.end ? '仅删除这一列。' : '包含首尾两列。',
                  ),
            child: Text(touch ? '删除' : '确认删除…'),
          ),
        if (touch)
          IconButton(
            tooltip: '退出选栏',
            onPressed: _escape,
            icon: const Icon(Icons.close),
          ),
      ],
    );
  }

  Widget _proofTools(bool touch) => Row(
    mainAxisSize: MainAxisSize.min,
    children: [
      if (_proofing)
        Tooltip(
          message: reader.canUndo
              ? '${reader.undoLabel}（⌘Z / Ctrl+Z）'
              : '没有可撤销的操作',
          child: TextButton.icon(
            style: compactButton(touch: touch),
            onPressed: reader.canUndo && !reader.busy ? reader.undo : null,
            icon: const Icon(Icons.undo, size: 16),
            label: const Text('撤销'),
          ),
        ),
      Tooltip(
        message: _proofing ? '结束选字，恢复翻页与注号跳转' : '在正文点字或沿竖栏拖选，可改字、加专名线或复制',
        child: TextButton.icon(
          style:
              compactButton(
                touch: touch,
                color: _proofing ? Colors.white : pine,
              ).copyWith(
                backgroundColor: WidgetStatePropertyAll(
                  _proofing ? pine : null,
                ),
              ),
          onPressed: reader.busy ? null : _toggleProof,
          icon: Icon(_proofing ? Icons.check : Icons.edit_outlined, size: 16),
          label: Text(_proofing ? '完成校改' : '校改'),
        ),
      ),
    ],
  );

  Widget _pager(bool touch, {bool enlarged = false}) {
    final side = _spread?.left == _visiblePage ? '左' : '右';
    final prefix = enlarged && _spread?.left != null
        ? '$side页 · ${reader.part.label} '
        : '';
    Widget turn(bool back) {
      final label = enlarged ? (back ? '上一对' : '下一对') : (back ? '上一页' : '下一页');
      final icon = Icon(
        back != enlarged ? Icons.chevron_left : Icons.chevron_right,
        size: touch ? 24 : 18,
      );
      final enabled = _canTurn(back);
      void action() => _turn(back ? -1 : 1);
      return touch
          ? IconButton(
              tooltip: label,
              icon: icon,
              onPressed: enabled ? action : null,
            )
          : TextButton.icon(
              style: compactButton(),
              iconAlignment: back != enlarged
                  ? IconAlignment.start
                  : IconAlignment.end,
              label: Text(label),
              icon: icon,
              onPressed: enabled ? action : null,
            );
    }

    return FittedBox(
      fit: BoxFit.scaleDown,
      child: Row(
        mainAxisSize: MainAxisSize.min,
        children: [
          turn(!enlarged),
          Tooltip(
            message: _outline ? '跳转目录页码' : '跳转页码',
            child: TextButton(
              style: compactButton(color: muted, touch: touch),
              onPressed: reader.busy ? null : _jumpToPage,
              child: Text(
                '$prefix${_visiblePage!.index + 1} / ${_visibleProgress.total ?? '…'}',
              ),
            ),
          ),
          turn(enlarged),
          if (!touch && _activeSelection != null)
            TextButton(
              style: compactButton(),
              onPressed: _escape,
              child: const Text('取消选列'),
            )
          else if (!touch && _canEdit)
            _proofTools(touch),
          if (!touch && _canEdit && !_proofing && _activeSelection == null) ...[
            TextButton(
              style: compactButton(),
              onPressed: reader.busy ? null : _select,
              child: const Text('选列删除'),
            ),
            PopupMenuButton<_Command>(
              enabled: !reader.busy,
              tooltip: '删除与撤销',
              onSelected: _menuAction,
              itemBuilder: (_) => _edits(),
              child: const SizedBox(
                height: 24,
                child: Row(
                  children: [
                    SizedBox(width: 6),
                    Text(
                      '删页',
                      style: TextStyle(
                        color: pine,
                        fontSize: 13,
                        fontWeight: FontWeight.w500,
                      ),
                    ),
                    Icon(Icons.expand_more, size: 15, color: pine),
                  ],
                ),
              ),
            ),
          ],
        ],
      ),
    );
  }

  Widget _feedback() {
    final color = messageColor(reader.messageKind);
    return Material(
      color: color.withValues(alpha: .08),
      child: InkWell(
        onTap: _details,
        child: Padding(
          padding: const EdgeInsets.only(left: 14),
          child: Row(
            children: [
              Icon(switch (reader.messageKind) {
                MessageKind.failure => Icons.error_outline,
                MessageKind.saved => Icons.check_circle_outline,
                _ => Icons.info_outline,
              }, color: color),
              const SizedBox(width: 9),
              Expanded(child: feedbackText(reader)),
              IconButton(
                tooltip: '关闭提示',
                onPressed: reader.dismissMessage,
                icon: const Icon(Icons.close, size: 18),
              ),
            ],
          ),
        ),
      ),
    );
  }

  Widget _sampleMenu(SamplePages result, bool touch) =>
      PopupMenuButton<SamplePage>(
        tooltip: '查看样页',
        enabled: !reader.busy,
        onSelected: (target) {
          setState(() => _selection = null);
          unawaited(reader.showSample(target));
        },
        itemBuilder: (_) => [
          for (final hit in result.samples)
            PopupMenuItem(
              value: hit,
              child: Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                spacing: 16,
                children: [
                  Text(hit.kind.label),
                  Text('正文第 ${hit.index + 1} 页', style: detail),
                ],
              ),
            ),
          const PopupMenuDivider(),
          PopupMenuItem(
            enabled: false,
            child: Text(
              '仅查开篇与已排正文 · 前 ${result.checkedPages} 页',
              style: detail,
            ),
          ),
        ],
        child: SizedBox(
          height: touch ? 44 : 24,
          child: Row(
            mainAxisSize: MainAxisSize.min,
            children: [
              SizedBox(width: touch ? 10 : 6),
              Text('样页', style: fieldLabel.copyWith(color: pine)),
              const Icon(Icons.expand_more, size: 16, color: pine),
            ],
          ),
        ),
      );

  Widget _status(bool touch) {
    final count = _warnings.length;
    final example = reader.showingExample;
    final hint = example
        ? reader.part == BookPart.cover
              ? '添加文档后显示实际排版，示例封面不导出'
              : '添加文档后，这里会显示实际排版'
        : _visiblePage == null
        ? reader.selected?.name ?? '排版示例'
        : _progress;
    return Row(
      children: [
        Expanded(
          child: Text(
            _proofing ? '点字或沿竖栏拖选 · 只改本稿' : reader.sample?.kind.label ?? hint,
            style: detail,
            textAlign: example ? TextAlign.center : TextAlign.start,
            maxLines: 1,
            overflow: TextOverflow.ellipsis,
          ),
        ),
        if (reader.canReturnFromSample)
          TextButton.icon(
            style: compactButton(touch: touch),
            onPressed: reader.busy
                ? null
                : () {
                    setState(() => _selection = null);
                    unawaited(reader.returnFromSample());
                  },
            icon: const Icon(Icons.undo, size: 16),
            label: const Text('返回原页'),
          ),
        if (reader.samples case final result? when result.samples.isNotEmpty)
          _sampleMenu(result, touch),
        if (!example || count > 0)
          TextButton(
            style: compactButton(
              color: count == 0 ? pine : noticeColor,
              touch: touch,
            ),
            onPressed: _details,
            child: Text(count == 0 ? '详情' : '提示 $count 项'),
          ),
      ],
    );
  }

  Widget _preview({bool touch = false, bool enlarged = false}) => Padding(
    padding: enlarged
        ? const EdgeInsets.symmetric(horizontal: 18, vertical: 12)
        : touch
        ? const EdgeInsets.fromLTRB(10, 8, 10, 6)
        : const EdgeInsets.symmetric(horizontal: 20, vertical: 14),
    child: Column(
      children: [
        enlarged ? _enlargedHeader() : _previewHeader(touch),
        if (touch && reader.edition == null && !_proofing)
          LayoutSummary(reader: reader, narrow: true),
        SizedBox(height: enlarged ? 8 : 9),
        if ((touch || enlarged) && reader.busy)
          LinearProgressIndicator(
            semanticsLabel: reader.activity,
            color: progressColor,
            value: reader.batchProgress,
            minHeight: 2,
          ),
        if (touch && (reader.exporting || reader.scanning))
          Text(
            reader.activity!,
            style: detail.copyWith(color: progressColor),
            maxLines: !mobile && reader.exporting ? 2 : 1,
            overflow: TextOverflow.ellipsis,
          ),
        if ((touch || enlarged) &&
            !reader.busy &&
            reader.message != null &&
            !_proofing)
          _feedback(),
        Expanded(child: _paper(background: _focused && !touch && !enlarged)),
        if (!touch && _paged && !(_focused && !enlarged)) ...[
          const SizedBox(height: 3),
          _pager(false, enlarged: enlarged),
        ],
        if (_activeSelection case final selection?)
          _selectionBar(touch, selection),
        if (!enlarged ||
            _warnings.isNotEmpty ||
            reader.canReturnFromSample ||
            reader.samples?.samples.isNotEmpty == true) ...[
          const SizedBox(height: 7),
          SizedBox(
            height: touch ? 44 : 22,
            child: Center(child: _status(touch)),
          ),
        ],
      ],
    ),
  );

  Widget _desktop(Size size) => Stack(
    children: [
      ExcludeFocus(
        excluding: _focused,
        child: Row(
          children: [
            _sidebar((size.width * .48).clamp(455, 480)),
            const VerticalDivider(width: 1),
            Expanded(child: _preview()),
          ],
        ),
      ),
      if (_focused) ...[
        ModalBarrier(
          color: const Color(0x29000000),
          onDismiss: () => _focus(false),
          semanticsLabel: '关闭放大预览',
        ),
        Padding(
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
          child: Center(
            child: ConstrainedBox(
              constraints: BoxConstraints(
                maxWidth: math.max(850, size.height * 1.42),
              ),
              child: Material(
                color: const Color(0xfff7f7f7),
                elevation: 12,
                borderRadius: BorderRadius.circular(14),
                child: Focus(autofocus: true, child: _preview(enlarged: true)),
              ),
            ),
          ),
        ),
      ],
    ],
  );

  Widget _compact() {
    if (_focused) {
      return Padding(
        padding: const EdgeInsets.all(4),
        child: Column(
          children: [
            if (_canEdit)
              Row(
                children: [
                  _proofTools(true),
                  const Spacer(),
                  IconButton(
                    tooltip: '退出全屏',
                    onPressed: () => _focus(false),
                    icon: const Icon(Icons.close),
                  ),
                ],
              )
            else if (!_body)
              Row(
                children: [
                  _tabs(true),
                  const Spacer(),
                  IconButton(
                    tooltip: '退出全屏',
                    onPressed: () => _focus(false),
                    icon: const Icon(Icons.close),
                  ),
                ],
              ),
            if (reader.busy)
              LinearProgressIndicator(
                semanticsLabel: reader.activity,
                color: progressColor,
                minHeight: 2,
              ),
            if (reader.failed && reader.message != null) _feedback(),
            Expanded(child: _paper()),
            if (_activeSelection case final selection?)
              _selectionBar(true, selection),
          ],
        ),
      );
    }
    final entering = _proofing && MediaQuery.viewInsetsOf(context).bottom > 0;
    return Column(
      children: [
        if (!entering)
          Material(
            color: surface,
            child: Padding(
              padding: const EdgeInsets.fromLTRB(12, 9, 6, 9),
              child: DocumentHeader(
                reader: reader,
                subtitle: reader.selected?.title ?? '古籍竖排',
                mobileMenu: _menu(touch: true),
              ),
            ),
          ),
        const Divider(),
        Expanded(
          key: const ValueKey('compact-preview'),
          child: _preview(touch: true),
        ),
        const Divider(),
        if (!entering)
          Material(
            color: surface,
            child: Row(
              mainAxisAlignment: MainAxisAlignment.spaceEvenly,
              children: [
                IconButton(
                  tooltip: '转换队列',
                  onPressed: () => _openPanel(queue: true),
                  icon: const Icon(Icons.folder_open_outlined),
                ),
                Flexible(
                  child: _paged
                      ? _pager(true)
                      : TextButton(
                          onPressed:
                              _visiblePage == null ||
                                  reader.edition?.canRender == false
                              ? null
                              : () => reader.view(BookPart.body),
                          child: const Text('查看正文'),
                        ),
                ),
                IconButton(
                  tooltip: '排版设置',
                  onPressed: _openPanel,
                  icon: const Icon(Icons.tune),
                ),
                if (!mobile && reader.exporting)
                  IconButton(
                    tooltip: reader.stopping ? '正在停止…' : '停止',
                    onPressed: reader.stopping ? null : reader.stop,
                    color: progressColor,
                    disabledColor: muted,
                    icon: const Icon(Icons.stop_circle_outlined),
                  )
                else
                  IconButton(
                    tooltip: '导出',
                    onPressed: reader.busy || reader.selected == null
                        ? null
                        : () => _export(choose: true),
                    icon: const Icon(Icons.file_download_outlined),
                  ),
              ],
            ),
          ),
      ],
    );
  }

  bool get _workspaceShortcut {
    final focus = FocusManager.instance.primaryFocus?.context;
    return ModalRoute.isCurrentOf(context) == true &&
        focus?.findAncestorWidgetOfExactType<EditableText>() == null;
  }

  void _startOrStop() {
    if (!_workspaceShortcut) return;
    if (reader.exporting) {
      reader.stop();
    } else if (!reader.busy) {
      unawaited(_export(all: true));
    }
  }

  void _removeSelected() {
    final selected = reader.selected;
    if (selected == null || reader.busy || _focused || !_workspaceShortcut) {
      return;
    }
    unawaited(DocumentQueue.confirmRemoval(context, reader, entry: selected));
  }

  Widget _dropSurface(Widget child) {
    if (mobile) return child;
    final enabled =
        !reader.busy && !_focused && ModalRoute.isCurrentOf(context) == true;
    return DropTarget(
      enable: enabled,
      onDragEntered: (_) => setState(() => _dragging = true),
      onDragExited: (_) {
        // Disabling a target during a drag also sends an exit from didUpdateWidget.
        if (enabled) {
          setState(() => _dragging = false);
        } else {
          _dragging = false;
        }
      },
      onDragDone: (details) {
        unawaited(
          reader.openPaths(
            [for (final file in details.files) file.path],
            bookmarks: {
              for (final file in details.files)
                file.path: ?file.extraAppleBookmark,
            },
          ),
        );
      },
      child: Stack(
        fit: StackFit.expand,
        children: [
          child,
          if (_dragging && enabled)
            IgnorePointer(
              child: DecoratedBox(
                decoration: BoxDecoration(
                  color: pine.withValues(alpha: .1),
                  border: Border.all(color: pine, width: 3),
                ),
                child: Center(
                  child: Material(
                    elevation: 4,
                    color: pine,
                    borderRadius: BorderRadius.circular(9),
                    child: const Padding(
                      padding: EdgeInsets.all(18),
                      child: Text(
                        '松开以添加文档或文件夹',
                        style: TextStyle(color: Colors.white),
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

  @override
  Widget build(BuildContext context) => CallbackShortcuts(
    bindings: {
      const SingleActivator(LogicalKeyboardKey.arrowLeft): () =>
          _turn(_reading ? 1 : -1),
      const SingleActivator(LogicalKeyboardKey.arrowRight): () =>
          _turn(_reading ? -1 : 1),
      const SingleActivator(LogicalKeyboardKey.pageUp): () => _turn(-1),
      const SingleActivator(LogicalKeyboardKey.pageDown): () => _turn(1),
      const SingleActivator(LogicalKeyboardKey.escape): _escape,
      if (!mobile) ...{
        const SingleActivator(LogicalKeyboardKey.f1, includeRepeats: false):
            _help,
        if (Platform.isMacOS)
          const CharacterActivator('?', meta: true, includeRepeats: false):
              _help,
        const SingleActivator(LogicalKeyboardKey.delete): _removeSelected,
      },
      for (final meta in [false, true]) ...{
        SingleActivator(
          LogicalKeyboardKey.keyZ,
          control: !meta,
          meta: meta,
          includeRepeats: false,
        ): _undo,
        SingleActivator(
          LogicalKeyboardKey.keyO,
          control: !meta,
          meta: meta,
        ): () {
          if (!reader.busy) unawaited(reader.openFile());
        },
        if (!mobile) ...{
          SingleActivator(
            LogicalKeyboardKey.keyO,
            control: !meta,
            meta: meta,
            shift: true,
          ): () {
            if (!reader.busy) unawaited(reader.openFolder());
          },
          for (final key in [
            LogicalKeyboardKey.enter,
            LogicalKeyboardKey.numpadEnter,
          ])
            SingleActivator(
              key,
              control: !meta,
              meta: meta,
              includeRepeats: false,
            ): _startOrStop,
        },
        SingleActivator(LogicalKeyboardKey.keyE, control: !meta, meta: meta):
            _export,
        SingleActivator(LogicalKeyboardKey.keyG, control: !meta, meta: meta):
            _jumpToPage,
        SingleActivator(
          LogicalKeyboardKey.equal,
          control: !meta,
          meta: meta,
        ): () =>
            _zoom(_scale + .25),
        SingleActivator(
          LogicalKeyboardKey.minus,
          control: !meta,
          meta: meta,
        ): () =>
            _zoom(_scale - .25),
        SingleActivator(
          LogicalKeyboardKey.digit0,
          control: !meta,
          meta: meta,
        ): () =>
            _zoom(1),
      },
    },
    child: Focus(
      autofocus: true,
      child: PopScope(
        canPop: !_focused && _activeSelection == null && !_proofing,
        onPopInvokedWithResult: (didPop, _) {
          if (!didPop) _escape();
        },
        child: _dropSurface(
          Scaffold(
            body: SafeArea(
              child: LayoutBuilder(
                builder: (context, box) =>
                    _wide ? _desktop(box.biggest) : _compact(),
              ),
            ),
          ),
        ),
      ),
    ),
  );
}
