typedef _Line = ({
  String text,
  double left,
  double center,
  double width,
  double height,
});

// Position OCR lines on a monospaced grid so separate columns remain readable.
String formatRecognizedText(String plain, Object? geometry) {
  if (geometry is! List) return plain;
  final lines = <_Line>[];
  for (final entry in geometry) {
    if (entry case [String text, num left, num top, num width, num height]) {
      final content = text.trim();
      if (content.isNotEmpty &&
          left.isFinite &&
          top.isFinite &&
          width.isFinite &&
          width > 0 &&
          height.isFinite &&
          height > 0) {
        lines.add((
          text: content,
          left: left.toDouble(),
          center: top.toDouble() + height / 2,
          width: width.toDouble(),
          height: height.toDouble(),
        ));
      }
    }
  }
  if (lines.isEmpty) return plain;

  final heights = lines.map((line) => line.height).toList()..sort();
  final characterWidths =
      lines.map((line) => line.width / line.text.runes.length).toList()..sort();
  final lineHeight = heights[heights.length ~/ 2];
  final characterWidth = characterWidths[characterWidths.length ~/ 2];
  final leftEdge = lines.fold(
    lines.first.left,
    (left, line) => line.left < left ? line.left : left,
  );
  lines.sort((a, b) => a.center.compareTo(b.center));

  final rows = <List<_Line>>[];
  for (final line in lines) {
    if (rows.isEmpty ||
        line.center - rows.last.first.center > lineHeight * 0.5) {
      rows.add([line]);
    } else {
      rows.last.add(line);
    }
  }

  final result = <String>[];
  for (var index = 0; index < rows.length; index++) {
    final row = rows[index];
    if (index > 0 &&
        row.first.center - rows[index - 1].first.center > lineHeight * 1.9) {
      result.add('');
    }
    row.sort((a, b) => a.left.compareTo(b.left));
    final content = StringBuffer();
    var column = 0;
    for (final line in row) {
      final target = ((line.left - leftEdge) / characterWidth)
          .clamp(0, 120)
          .round();
      final gap = target > column ? target - column : (column == 0 ? 0 : 1);
      content.write(' ' * gap);
      content.write(line.text);
      column += gap + line.text.runes.length;
    }
    result.add(content.toString());
  }
  return result.join('\n');
}
