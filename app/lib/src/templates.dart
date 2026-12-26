import 'package:flutter/foundation.dart' show mapEquals;

import 'book.dart';

/// Body styling only. Text processing, the slip and the output format belong
/// to the receiving manuscript, not to a reusable template.
class BodyTemplate {
  const BodyTemplate(this.layout, this.face, this.paper);

  final LayoutOptions layout;
  final BodyFace face;
  final BodyPaper paper;

  LayoutOptions applyTo(LayoutOptions current) => layout.copyWith(
    traditional: current.traditional,
    omitCopyright: current.omitCopyright,
  );

  bool matches(BodyTemplate other) =>
      face == other.face &&
      paper == other.paper &&
      mapEquals(applyTo(other.layout).toJson(), other.layout.toJson());

  Json toJson() => {
    'layout': layout.toJson()
      ..remove('traditional')
      ..remove('omit_copyright'),
    'face': face.name,
    'paper': paper.name,
  };
}

const bodyTemplates = {
  '宋刻疏朗': BodyTemplate(
    LayoutOptions(columns: 9, fontSize: 32, topMargin: 90, bottomMargin: 70),
    BodyFace.serif,
    BodyPaper.xuan,
  ),
  '明刻密行': BodyTemplate(
    LayoutOptions(columns: 14, fontSize: 25, topMargin: 60, bottomMargin: 55),
    BodyFace.ming,
    BodyPaper.bamboo,
  ),
  '诗词别集': BodyTemplate(
    LayoutOptions(
      columns: 8,
      fontSize: 30,
      halfRail: false,
      topMargin: 95,
      bottomMargin: 75,
      singleFrame: true,
    ),
    BodyFace.wenkai,
    BodyPaper.qingshan,
  ),
};

const templateSamples = {
  '默认排版': BodyTemplate(LayoutOptions(), BodyFace.kai, BodyPaper.none),
  ...bodyTemplates,
};

extension ColumnCapacity on LayoutOptions {
  // A type-size shortcut for full-width body cells, not a second line breaker.
  double get _units => (778 - topMargin - bottomMargin) / 1.035;
  int get fullCells => gridRows == 0 ? (_units / fontSize).floor() : gridRows;

  LayoutOptions? fitColumns(int count) {
    if (count < 1 || count > 16) return null;
    if (count * fontSize <= 451) return copyWith(columns: count);
    if (gridRows == 0) return null;
    return copyWith(columns: count, fontSize: (4510 / count).floor() / 10);
  }

  LayoutOptions? fitCells(int count) {
    if (gridRows != 0) {
      return count >= 10 && count <= 46 ? copyWith(gridRows: count) : null;
    }
    final size = (_units * 10 / count).floor() / 10;
    if (size < 12 || size > 36 || size * columns > 451) return null;
    return copyWith(fontSize: size);
  }
}
