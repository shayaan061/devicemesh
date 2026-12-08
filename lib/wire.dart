import 'dart:math';
import 'dart:typed_data';

enum ImageKind { camera, ocr }

class WireImage {
  const WireImage(this.kind, this.id, this.image);

  static const _magic = 0x444d3201;
  static const headerSize = 25;
  static const imageLimit = 20 * 1024 * 1024;

  final ImageKind kind;
  final String id;
  final Uint8List image;

  static String requestId() {
    final random = Random.secure();
    final bytes = List.generate(16, (_) => random.nextInt(256));
    bytes[6] = (bytes[6] & 0x0f) | 0x40;
    bytes[8] = (bytes[8] & 0x3f) | 0x80;
    return _formatId(bytes);
  }

  Uint8List encode() {
    final hex = id.replaceAll('-', '');
    if (hex.length != 32 || image.isEmpty || image.length > imageLimit) {
      throw const FormatException('Invalid image packet');
    }
    final result = Uint8List(headerSize + image.length);
    final header = ByteData.sublistView(result);
    header.setUint32(0, _magic);
    header.setUint8(4, kind.index + 1);
    for (var i = 0; i < 16; i++) {
      result[5 + i] = int.parse(hex.substring(i * 2, i * 2 + 2), radix: 16);
    }
    header.setUint32(21, image.length);
    result.setRange(headerSize, result.length, image);
    return result;
  }

  factory WireImage.decode(Uint8List bytes) {
    if (bytes.length <= headerSize) throw const FormatException('Short packet');
    final header = ByteData.sublistView(bytes);
    final kind = header.getUint8(4) - 1;
    final length = header.getUint32(21);
    if (header.getUint32(0) != _magic ||
        kind < 0 ||
        kind >= ImageKind.values.length ||
        length > imageLimit ||
        bytes.length != headerSize + length) {
      throw const FormatException('Invalid packet');
    }
    return WireImage(
      ImageKind.values[kind],
      _formatId(bytes.sublist(5, 21)),
      Uint8List.sublistView(bytes, headerSize),
    );
  }

  static String _formatId(List<int> bytes) {
    final hex = bytes.map((e) => e.toRadixString(16).padLeft(2, '0')).join();
    return [
      hex.substring(0, 8),
      hex.substring(8, 12),
      hex.substring(12, 16),
      hex.substring(16, 20),
      hex.substring(20),
    ].join('-');
  }
}

enum ScanState { ready, peer, local, done }

class ScanRoute {
  ScanRoute({required this.hostOnly});

  final bool hostOnly;
  String _id = WireImage.requestId();
  String get id => _id;
  ScanState _state = ScanState.ready;
  String? _peer;
  final _attempted = <String>{};

  ScanState get state => _state;
  String? get worker => _peer;
  bool tried(String peer) => _attempted.contains(peer);

  bool offerTo(String? peer) {
    if (hostOnly ||
        peer == null ||
        _state != ScanState.ready ||
        !_attempted.add(peer)) {
      return false;
    }
    _id = WireImage.requestId();
    _peer = peer;
    _state = ScanState.peer;
    return true;
  }

  bool awaits(String peer, String id) =>
      _state == ScanState.peer && _peer == peer && this.id == id;

  bool accept(String peer, String id) {
    if (!awaits(peer, id)) return false;
    _state = ScanState.done;
    return true;
  }

  bool retry(String peer, String id) {
    if (!awaits(peer, id)) return false;
    _peer = null;
    _state = ScanState.ready;
    return true;
  }

  bool fallback() {
    if (_state != ScanState.ready && _state != ScanState.peer) return false;
    _peer = null;
    _state = ScanState.local;
    return true;
  }

  void finishLocal() {
    if (_state == ScanState.local) _state = ScanState.done;
  }
}
