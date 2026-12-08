import 'package:device_mesh/ocr_layout.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('formats separate columns, indents, and paragraph breaks', () {
    expect(
      formatRecognizedText('unordered', [
        ['12', 60, 12, 12, 10],
        ['Total', 12, 54, 30, 10],
        ['Item', 0, 0, 24, 10],
        ['Pens', 0, 12, 24, 10],
        ['Qty', 60, 0, 18, 10],
      ]),
      'Item      Qty\nPens      12\n\n  Total',
    );
  });

  test('retains the transcript if OCR provides no usable line positions', () {
    const original = 'First line\nSecond line';
    expect(formatRecognizedText(original, null), original);
    expect(
      formatRecognizedText(original, [
        ['bad', 0, 1, -1, 0],
      ]),
      original,
    );
  });
}
