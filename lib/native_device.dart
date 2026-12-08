import 'dart:convert';

import 'package:flutter/services.dart';

import 'ocr_layout.dart';

class NativeDevice {
  static const _methods = MethodChannel('devicemesh/device');
  static const _events = EventChannel('devicemesh/events');

  Stream<Map<Object?, Object?>> get events =>
      _events.receiveBroadcastStream().cast<Map<Object?, Object?>>();

  Future<void> host(bool advertise, {int maxPeers = 1}) => _methods
      .invokeMethod(advertise ? 'host' : 'join', {'maxPeers': maxPeers});
  Future<void> connect(String peer) =>
      _methods.invokeMethod('connect', {'peer': peer});
  Future<void> confirm(String peer, bool accept) =>
      _methods.invokeMethod('confirm', {'peer': peer, 'accept': accept});
  Future<void> end() => _methods.invokeMethod('end');
  Future<bool> hasTorch() async =>
      await _methods.invokeMethod<bool>('hasTorch') ?? false;
  Future<void> torch(bool enabled) =>
      _methods.invokeMethod('torch', {'on': enabled});
  Future<void> send(String peer, Map<String, Object> message) {
    final bytes = Uint8List.fromList(utf8.encode(jsonEncode(message)));
    if (bytes.length > 30 * 1024) {
      throw const FormatException('Control message is too large');
    }
    return _methods.invokeMethod('send', {'peer': peer, 'bytes': bytes});
  }

  Future<void> sendFile(String peer, String path) =>
      _methods.invokeMethod('file', {'peer': peer, 'path': path});

  Future<String> readText(String path) async {
    final result = await _methods.invokeMethod<Object>('ocr', {'path': path});
    if (result is Map) {
      return formatRecognizedText(
        result['text'] as String? ?? '',
        result['lines'],
      );
    }
    return result is String ? result : '';
  }

  Future<void> exportPdf(String path) =>
      _methods.invokeMethod('export', {'path': path});
}
