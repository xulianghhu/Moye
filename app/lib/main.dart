import 'dart:async';
import 'dart:io';
import 'dart:ui' show AppExitResponse;

import 'package:flutter/services.dart';
import 'package:material_ui/material_ui.dart';

import 'src/engine.dart';
import 'src/files.dart';
import 'src/fonts.dart';
import 'src/panels.dart';
import 'src/reader.dart';
import 'src/workspace.dart';

void main(List<String> arguments) =>
    runApp(MoyeApp(home: _Launch(paths: arguments)));

class MoyeApp extends StatelessWidget {
  const MoyeApp({super.key, this.home = const _Launch()});

  final Widget home;

  @override
  Widget build(BuildContext context) {
    const shape = RoundedRectangleBorder(
      borderRadius: BorderRadius.all(Radius.circular(9)),
    );
    return MaterialApp(
      debugShowCheckedModeBanner: false,
      title: '墨叶',
      locale: const Locale('zh', 'CN'),
      supportedLocales: const [Locale('zh', 'CN')],
      localizationsDelegates: GlobalMaterialLocalizations.delegates,
      theme: ThemeData(
        visualDensity: VisualDensity.standard,
        colorScheme: ColorScheme.fromSeed(seedColor: pine).copyWith(
          primary: pine,
          secondary: pine,
          onSurface: ink,
          surface: surface,
          error: seal,
          outline: border,
        ),
        scaffoldBackgroundColor: desk,
        dividerColor: border,
        dividerTheme: const DividerThemeData(color: border, space: 1),
        iconTheme: const IconThemeData(color: pine, size: 20),
        bottomSheetTheme: const BottomSheetThemeData(
          backgroundColor: surface,
          modalBackgroundColor: surface,
        ),
        filledButtonTheme: FilledButtonThemeData(
          style: FilledButton.styleFrom(
            shape: shape,
            minimumSize: const Size(44, 44),
          ),
        ),
        outlinedButtonTheme: OutlinedButtonThemeData(
          style: OutlinedButton.styleFrom(
            shape: shape,
            minimumSize: const Size(44, 44),
          ),
        ),
        inputDecorationTheme: const InputDecorationTheme(
          border: OutlineInputBorder(
            borderRadius: BorderRadius.all(Radius.circular(8)),
          ),
        ),
      ),
      home: home,
    );
  }
}

class _Launch extends StatefulWidget {
  const _Launch({this.paths = const []});
  final List<String> paths;

  @override
  State<_Launch> createState() => _LaunchState();
}

class _LaunchState extends State<_Launch> {
  late Future<BookFonts> _loading = _load();
  Reader? _reader;
  late final AppLifecycleListener _lifecycle;
  final _incoming = <String>[];
  bool _visible = false;

  @override
  void initState() {
    super.initState();
    if (!mobile) {
      _incoming.addAll(widget.paths.where((arg) => !arg.startsWith('-')));
    }
    _lifecycle = AppLifecycleListener(
      onExitRequested: () async {
        if (await _reader?.saveScan?.call() == false) {
          return AppExitResponse.cancel;
        }
        if (_reader?.deferClose() == true) {
          return AppExitResponse.cancel;
        }
        await _reader?.shutdown();
        return AppExitResponse.exit;
      },
      onDetach: () => unawaited(_reader?.shutdown()),
    );
  }

  @override
  void didChangeDependencies() {
    super.didChangeDependencies();
    _visible = ModalRoute.isCurrentOf(context) == true;
    if (_visible) scheduleMicrotask(_openIncoming);
  }

  void _openIncoming() {
    final reader = _reader;
    if (!mounted ||
        !_visible ||
        reader == null ||
        reader.busy ||
        _incoming.isEmpty) {
      return;
    }
    final paths = _incoming.toList();
    _incoming.clear();
    unawaited(reader.openPaths(paths));
  }

  Future<BookFonts> _load() async {
    final fonts = await BookFonts.load();
    if (Platform.isMacOS && mounted) {
      macDocuments.setMethodCallHandler((call) async {
        if (call.method == 'help') {
          if (mounted && _visible && _reader != null) {
            await Workspace.showHelp(context);
          }
          return;
        }
        if (call.method != 'open') throw MissingPluginException(call.method);
        _incoming.addAll((call.arguments as List).cast<String>());
        _openIncoming();
      });
      _incoming.addAll(
        await macDocuments.invokeListMethod<String>('ready') ?? const [],
      );
    }
    final engine = await Engine.start();
    if (!mounted) {
      await engine.shutdown();
      return fonts;
    }
    final reader = _reader = Reader(engine);
    await reader.initialize();
    if (mounted) {
      reader.addListener(_openIncoming);
      _openIncoming();
    }
    return fonts;
  }

  @override
  void dispose() {
    if (Platform.isMacOS) macDocuments.setMethodCallHandler(null);
    _lifecycle.dispose();
    _reader?.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => FutureBuilder(
    future: _loading,
    builder: (context, snapshot) {
      if (snapshot.hasError) {
        return Scaffold(
          body: Center(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(28),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.error_outline, color: seal, size: 40),
                  const SizedBox(height: 16),
                  const Text('无法启动墨叶，请检查排版库和内置字库'),
                  Padding(
                    padding: const EdgeInsets.all(16),
                    child: SelectableText('${snapshot.error}'),
                  ),
                  FilledButton(
                    onPressed: () => setState(() => _loading = _load()),
                    child: const Text('重试'),
                  ),
                ],
              ),
            ),
          ),
        );
      }
      if (!snapshot.hasData) {
        return const Scaffold(
          body: Center(
            child: CircularProgressIndicator(semanticsLabel: '正在准备字库和排版引擎'),
          ),
        );
      }
      return Workspace(reader: _reader!, fonts: snapshot.requireData);
    },
  );
}
