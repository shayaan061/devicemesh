import 'dart:typed_data';

import 'package:device_mesh/wire.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('packet matches the native Android demo format', () {
    const id = '00112233-4455-6677-8899-aabbccddeeff';
    final packet = WireImage(
      ImageKind.ocr,
      id,
      Uint8List.fromList([0xaa, 0xbb]),
    );
    expect(packet.encode(), [
      0x44,
      0x4d,
      0x32,
      0x01,
      2,
      0x00,
      0x11,
      0x22,
      0x33,
      0x44,
      0x55,
      0x66,
      0x77,
      0x88,
      0x99,
      0xaa,
      0xbb,
      0xcc,
      0xdd,
      0xee,
      0xff,
      0,
      0,
      0,
      2,
      0xaa,
      0xbb,
    ]);
    final decoded = WireImage.decode(packet.encode());
    expect(decoded.id, id);
    expect(decoded.kind, ImageKind.ocr);
    expect(decoded.image, [0xaa, 0xbb]);
    expect(
      () => WireImage.decode(packet.encode().sublist(0, 26)),
      throwsFormatException,
    );
  });

  test('host-only pages never acquire a remote assignment', () {
    final page = ScanRoute(hostOnly: true);
    expect(page.offerTo('worker'), isFalse);
    expect(page.fallback(), isTrue);
    expect(page.offerTo('worker'), isFalse);
    expect(page.accept('worker', page.id), isFalse);
  });

  test('local fallback rejects a late result', () {
    final page = ScanRoute(hostOnly: false);
    expect(page.offerTo('worker'), isTrue);
    expect(page.accept('imposter', page.id), isFalse);
    expect(page.fallback(), isTrue);
    expect(page.accept('worker', page.id), isFalse);
    page.finishLocal();
    expect(page.state, ScanState.done);
  });

  test(
    'a scan can move to a second worker without accepting stale results',
    () {
      final page = ScanRoute(hostOnly: false);
      expect(page.offerTo('first'), isTrue);
      final first = page.id;
      expect(page.retry('unexpected', first), isFalse);
      expect(page.retry('first', first), isTrue);
      expect(page.offerTo('first'), isFalse);
      expect(page.offerTo('second'), isTrue);
      final second = page.id;
      expect(second, isNot(first));
      expect(page.accept('second', first), isFalse);
      expect(page.accept('first', first), isFalse);
      expect(page.accept('second', second), isTrue);
    },
  );
}
