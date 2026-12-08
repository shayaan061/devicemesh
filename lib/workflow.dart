import 'dart:async';
import 'dart:convert';
import 'dart:io';
import 'dart:ui' as ui;

import 'package:camera/camera.dart';
import 'package:file_selector/file_selector.dart';
import 'package:flutter/foundation.dart';
import 'package:path_provider/path_provider.dart';
import 'package:pdf/pdf.dart';
import 'package:pdf/widgets.dart' as pdf;

import 'meeting_notes.dart';
import 'native_device.dart';
import 'wire.dart';

enum LinkState { idle, hosting, joining, pairing, connected }

enum CameraMode { off, remote, scan }

typedef PairRequest = ({String peer, String code, String name});
typedef WorkerPage = ({String peer, String id, Uint8List bytes});

class Workflow extends ChangeNotifier {
  Workflow(this.device);

  static const maxPhones = 5;
  late final meeting = MeetingNotes(_post, _update, _memberName);

  final NativeDevice device;
  final peers = <String, String>{};
  final activity = <String>[];
  final members = <String, String>{};
  final _peerTools = <String, Set<String>>{};
  int _nextMemberNumber = 2;
  bool _isHost = false;
  String? _pairingPeer;
  String? selectedPeer;
  LinkState link = LinkState.idle;
  CameraMode cameraMode = CameraMode.off;
  PairRequest? pairing;
  CameraController? camera;
  bool torchAvailable = false;
  bool shareTorch = false;
  bool shareOcr = false;
  bool hostOnly = true;
  bool working = false;
  bool exporting = false;
  final _scanClock = Stopwatch();
  final _recoveryClock = Stopwatch();
  String? scanStage;
  String? scanHandoff;
  String? scanTiming;
  bool cameraOpening = false;
  bool localLightOn = false;
  Uint8List? preview;
  String? transcript;
  WorkerPage? offered;
  WorkerPage? _readingOffer;
  final _cancelledOffers = <({String peer, String id})>{};
  String status = 'Host a session or join a nearby phone.';
  ({String peer, String id})? _photo;
  ({String peer, String id})? _torch;
  String? _scanLight;
  String? _torchOwner;
  ScanRoute? _scan;
  Uint8List? _original;
  Timer? _localTorchTimer;
  Timer? _scanTimeout;
  StreamSubscription<Map<Object?, Object?>>? _subscription;
  Future<Directory>? _workspace;
  bool _closed = false;

  bool get connected => members.isNotEmpty;
  bool get hosting => _isHost;
  bool get scanBusy => working || offered != null;
  bool get canFinishOnHost => _scan?.state == ScanState.peer;
  bool get scanStaysOnHost => scanStage != null && _scan?.hostOnly == true;

  Set<String> toolsFor(String peer) => _peerTools[peer] ?? const {};

  String? peerFor(String tool, {bool Function(String)? eligible}) {
    final selected = selectedPeer;
    bool offers(String peer) =>
        toolsFor(peer).contains(tool) && (eligible?.call(peer) ?? true);
    if (selected != null && offers(selected)) return selected;
    for (final peer in members.keys) {
      if (offers(peer)) return peer;
    }
    return null;
  }

  void selectPeer(String? peer) {
    if (peer == null || !members.containsKey(peer)) return;
    selectedPeer = peer;
    _update();
  }

  String _memberName(String peer) => members[peer] ?? 'nearby phone';

  String get scanReader {
    final worker = hostOnly ? null : peerFor('Text recognition');
    return worker == null ? 'This phone' : _memberName(worker);
  }

  String? get scanTorchPeer {
    final worker = hostOnly ? null : peerFor('Text recognition');
    return peerFor('Torch', eligible: (peer) => peer != worker) ??
        peerFor('Torch');
  }

  String get scanLight => switch (scanTorchPeer) {
    final peer? => _memberName(peer),
    null => 'Available light',
  };

  void _hostingStatus() {
    link = connected ? LinkState.connected : LinkState.hosting;
    final reserved = _pairingPeer == null ? 0 : 1;
    final available = maxPhones - 1 - members.length - reserved;
    final slots = switch (available) {
      0 => 'Session full',
      1 => '1 spot open',
      _ => '$available spots open',
    };
    status = connected
        ? '${members.length + 1}/$maxPhones phones connected · $slots'
        : 'Waiting for nearby phones · $slots';
  }

  void start() {
    _subscription = device.events.listen(
      (event) => unawaited(_event(event)),
      onError: (Object _) => event('Couldn’t receive nearby events.'),
    );
    unawaited(_loadTorch());
  }

  Future<void> _loadTorch() async {
    try {
      torchAvailable = await device.hasTorch();
      _update();
    } catch (_) {
      event('Torch information is unavailable on this device.');
    }
  }

  void _update() {
    if (!_closed) notifyListeners();
  }

  void event(String message) {
    activity.add(message);
    if (activity.length > 5) activity.removeAt(0);
    _update();
  }

  Future<void> hostOrJoin(bool host) async {
    if (link != LinkState.idle) return;
    _isHost = host;
    _nextMemberNumber = 2;
    if (host) {
      _hostingStatus();
    } else {
      link = LinkState.joining;
      status = 'Looking for a host…';
    }
    _update();
    try {
      await device.host(host, maxPeers: host ? maxPhones - 1 : 1);
    } catch (error) {
      if (link != LinkState.idle) {
        await end(
          'Couldn’t start Nearby. Check Wi-Fi, Bluetooth, and permissions.',
        );
      }
    }
  }

  Future<void> connect(String id) async {
    if (link != LinkState.joining) return;
    link = LinkState.pairing;
    _pairingPeer = id;
    status = 'Requesting a connection…';
    _update();
    try {
      await device.connect(id);
    } catch (_) {
      await end('Connection request failed. Try joining again.');
    }
  }

  Future<void> confirm(bool accept) async {
    final request = pairing;
    if (request == null) return;
    pairing = null;
    _update();
    try {
      await device.confirm(request.peer, accept);
    } catch (_) {
      await _pairingFailed(request.peer, 'Pairing could not be confirmed.');
    }
    if (!accept) await _pairingFailed(request.peer, 'Pairing declined.');
  }

  Future<void> _pairingFailed(String peer, String reason) async {
    if (_pairingPeer != peer) return;
    _pairingPeer = null;
    pairing = null;
    if (_isHost) {
      _hostingStatus();
      event(reason);
    } else {
      await end(reason);
    }
  }

  Future<void> end([String reason = 'Session ended.']) async {
    await _clearLink(reason);
    try {
      await device.end();
    } catch (_) {
      event('Nearby could not close the connection.');
    }
  }

  Future<void> _clearLink(String reason) async {
    meeting.stop(members.keys);
    members.clear();
    selectedPeer = null;
    _pairingPeer = null;
    _isHost = false;
    pairing = null;
    _photo = null;
    _torch = null;
    offered = null;
    _readingOffer = null;
    _cancelledOffers.clear();
    peers.clear();
    _peerTools.clear();
    link = LinkState.idle;
    status = reason;
    _update();
    if (cameraMode == CameraMode.remote) unawaited(closeCamera());
    _scanLight = null;
    _torchOwner = null;
    unawaited(_setTorch(false));
    if (_scan?.state == ScanState.peer) {
      unawaited(_readOnHost('Worker disconnected'));
    }
  }

  Future<void> _event(Map<Object?, Object?> value) async {
    if (_closed) return;
    try {
      final id = value['peer'] as String?;
      switch (value['type']) {
        case 'found' when id != null && link == LinkState.joining:
          peers[id] = value['name'] as String? ?? 'Nearby phone';
          status = 'Choose a nearby host.';
          _update();
        case 'lost':
          peers.remove(id);
          _update();
        case 'pair' when id != null:
          if (link == LinkState.idle ||
              members.length >= (_isHost ? maxPhones - 1 : 1) ||
              (_pairingPeer != null && _pairingPeer != id) ||
              pairing != null) {
            await device.confirm(id, false);
            return;
          }
          _pairingPeer = id;
          pairing = (
            peer: id,
            code: value['code']! as String,
            name: value['name'] as String? ?? peers[id] ?? 'Nearby phone',
          );
          if (!_isHost) link = LinkState.pairing;
          _update();
        case 'connected' when id != null && _pairingPeer == id:
          final name = value['name'] as String? ?? peers[id] ?? 'Nearby phone';
          final model = name.replaceFirst('DeviceMesh · ', '');
          members[id] = _isHost
              ? 'Phone ${_nextMemberNumber++} · $model'
              : name;
          selectedPeer ??= id;
          _pairingPeer = null;
          pairing = null;
          if (_isHost) {
            _hostingStatus();
          } else {
            link = LinkState.connected;
            status = 'Connected to ${_memberName(id)}';
          }
          _update();
          await _publish();
          if (_isHost) meeting.announce(id);
        case 'rejected' when id != null:
          await _pairingFailed(id, 'Pairing did not complete. Try again.');
        case 'disconnected' when id != null && members.containsKey(id):
          await _removeMember(id);
        case 'data' when id != null && members.containsKey(id):
          final bytes = value['bytes']! as Uint8List;
          final body = jsonDecode(utf8.decode(bytes)) as Map<String, dynamic>;
          await _message(id, body);
        case 'file' when value['path'] is String:
          final file = File(value['path']! as String);
          try {
            if (id == null || !members.containsKey(id)) return;
            if (await file.length() >
                WireImage.imageLimit + WireImage.headerSize) {
              return;
            }
            final packet = WireImage.decode(await file.readAsBytes());
            if (members.containsKey(id)) await _image(id, packet);
          } finally {
            await _delete(file);
          }
      }
    } catch (_) {
      event('A nearby request couldn’t be opened.');
    }
  }

  Future<void> _removeMember(String peer) async {
    if (!_isHost) {
      await _clearLink('The host disconnected.');
      return;
    }
    final name = _memberName(peer);
    members.remove(peer);
    meeting.remove(peer);
    _peerTools.remove(peer);
    if (selectedPeer == peer) selectedPeer = members.keys.firstOrNull;
    if (_photo?.peer == peer) _photo = null;
    if (_torch?.peer == peer) _torch = null;
    if (_scanLight == peer) _scanLight = null;
    if (_torchOwner == peer) {
      _torchOwner = null;
      unawaited(_setTorch(false));
    }
    if (offered?.peer == peer) offered = null;
    if (_readingOffer?.peer == peer) _readingOffer = null;
    _cancelledOffers.removeWhere((offer) => offer.peer == peer);
    _hostingStatus();
    event('$name disconnected.');
    final route = _scan;
    if (route != null && route.awaits(peer, route.id)) {
      await _retryScan(route, peer, route.id, 'Worker disconnected');
    }
  }

  void setHostOnly(bool value) {
    if (working) return;
    hostOnly = value;
    _update();
  }

  Future<void> setTorchSharing(bool value) async {
    shareTorch = value && torchAvailable;
    if (!shareTorch) {
      _torchOwner = null;
      await _setTorch(false);
    }
    _update();
    await _publish();
  }

  Future<void> setOcrSharing(bool value) async {
    shareOcr = value;
    if (!value) {
      if (offered != null) unawaited(review(false));
      if (_readingOffer case final page?) {
        _readingOffer = null;
        unawaited(_post(page.peer, {'type': 'ocr_failed', 'id': page.id}));
      }
    }
    _update();
    await _publish();
  }

  Future<void> _publish() async {
    final offer = {
      'type': 'tools',
      'torch': shareTorch && cameraMode == CameraMode.off,
      'camera':
          cameraMode == CameraMode.remote &&
          camera?.value.isInitialized == true,
      'ocr': shareOcr,
    };
    await Future.wait([for (final peer in members.keys) _post(peer, offer)]);
  }

  Future<bool> _post(String endpoint, Map<String, Object> message) async {
    if (!members.containsKey(endpoint) || _closed) return false;
    try {
      await device.send(endpoint, message);
      return true;
    } catch (_) {
      return false;
    }
  }

  Future<void> requestTorch(bool enabled, {String? target}) async {
    final current = target ?? peerFor('Torch');
    if (current == null || !members.containsKey(current)) return;
    final request = (peer: current, id: WireImage.requestId());
    _torch = request;
    if (!await _post(current, {
      'type': 'torch',
      'id': request.id,
      'enabled': enabled,
    })) {
      if (_torch == request) {
        _torch = null;
        event('Couldn’t send the torch request.');
      }
      return;
    }
    Timer(const Duration(seconds: 6), () {
      if (_torch == request && !_closed) {
        _torch = null;
        event('The other phone didn’t confirm the torch request.');
      }
    });
  }

  Future<bool> _setTorch(bool enabled) async {
    _localTorchTimer?.cancel();
    if (!enabled && !localLightOn) return true;
    try {
      await device.torch(enabled);
      localLightOn = enabled;
      if (enabled) {
        _localTorchTimer = Timer(const Duration(seconds: 20), () async {
          final owner = _torchOwner;
          _torchOwner = null;
          if (await _setTorch(false) && owner != null) {
            await _post(owner, {'type': 'torch_expired'});
          }
        });
      }
      return true;
    } catch (_) {
      return false;
    } finally {
      _update();
    }
  }

  Future<void> openCamera(CameraMode mode) async {
    if (cameraOpening ||
        scanBusy ||
        (mode == CameraMode.remote && !connected)) {
      return;
    }
    await closeCamera();
    _torchOwner = null;
    await _setTorch(false);
    cameraMode = mode;
    cameraOpening = true;
    _update();
    CameraController? next;
    try {
      final choices = await availableCameras();
      if (choices.isEmpty) throw StateError('No camera');
      final selected = choices.firstWhere(
        (c) => c.lensDirection == CameraLensDirection.back,
        orElse: () => choices.first,
      );
      next = CameraController(
        selected,
        ResolutionPreset.high,
        enableAudio: false,
      );
      await next.initialize();
      if (_closed ||
          cameraMode != mode ||
          (mode == CameraMode.remote && !connected)) {
        await next.dispose();
        return;
      }
      camera = next;
      if (mode == CameraMode.scan) {
        _scanLight = scanTorchPeer;
        if (_scanLight case final light?) {
          unawaited(requestTorch(true, target: light));
        }
      }
      event(
        mode == CameraMode.remote
            ? 'Camera armed for the paired phone.'
            : 'Frame the page and tap Capture page.',
      );
    } catch (_) {
      await next?.dispose();
      cameraMode = CameraMode.off;
      event('Couldn’t open the camera. Camera permission may be needed.');
    } finally {
      cameraOpening = false;
      _update();
      await _publish();
    }
  }

  Future<void> closeCamera() async {
    final previous = camera;
    camera = null;
    cameraMode = CameraMode.off;
    if (_scanLight case final light?) {
      unawaited(requestTorch(false, target: light));
    }
    _scanLight = null;
    _update();
    await previous?.dispose();
    await _publish();
  }

  Future<Uint8List> _take() async {
    final active = camera;
    if (active == null ||
        !active.value.isInitialized ||
        active.value.isTakingPicture) {
      throw StateError('Camera not ready');
    }
    final picture = await active.takePicture();
    try {
      return await picture.readAsBytes();
    } finally {
      await _delete(File(picture.path));
    }
  }

  Future<void> requestPhoto() async {
    final current = peerFor('Camera');
    if (current == null || _photo != null || scanBusy) return;
    final request = (peer: current, id: WireImage.requestId());
    _photo = request;
    event('Remote Photo · shutter requested on ${_memberName(current)}');
    if (!await _post(current, {'type': 'camera', 'id': request.id}) &&
        _photo == request) {
      _photo = null;
      event('Couldn’t send the shutter request.');
    }
    Timer(const Duration(seconds: 20), () {
      if (_photo == request && !_closed) {
        _photo = null;
        event('No photo received. Keep the peer open and armed.');
      }
    });
  }

  Future<void> _message(String id, Map<String, dynamic> body) async {
    if (body['type'] case final String type when type.startsWith('meeting_')) {
      await meeting.receive(id, body, fromHost: !_isHost);
      return;
    }
    final request = body['id'];
    switch (body['type']) {
      case 'tools':
        _peerTools[id] = {
          if (body['torch'] == true) 'Torch',
          if (body['camera'] == true) 'Camera',
          if (body['ocr'] == true) 'Text recognition',
        };
        _update();
      case 'torch' when request is String:
        final enabled = body['enabled'] == true;
        final permitted =
            shareTorch &&
            cameraMode == CameraMode.off &&
            (_torchOwner == null || _torchOwner == id);
        if (permitted && enabled) _torchOwner = id;
        final success = permitted && await _setTorch(enabled);
        if (permitted && (!enabled || !success) && _torchOwner == id) {
          _torchOwner = null;
        }
        if (success && enabled && _torchOwner != id) await _setTorch(false);
        await _post(id, {
          'type': 'torch_result',
          'id': request,
          'enabled': enabled,
          'success': success,
        });
      case 'torch_result'
          when request != null && request == _torch?.id && id == _torch?.peer:
        _torch = null;
        event(
          body['success'] == true
              ? (body['enabled'] == true
                    ? 'Peer light on · turns off after 20 seconds'
                    : 'Peer light off')
              : 'The other phone couldn’t use its torch.',
        );
      case 'torch_expired':
        event('${_memberName(id)} turned off its light.');
      case 'camera' when request is String:
        try {
          final armedCamera = camera;
          if (cameraMode != CameraMode.remote || armedCamera == null) {
            throw StateError('Camera is not armed');
          }
          final bytes = await _take();
          bool stillArmed() =>
              camera == armedCamera && cameraMode == CameraMode.remote;
          if (!stillArmed() || !members.containsKey(id)) return;
          await _sendImage(
            id,
            WireImage(ImageKind.camera, request, bytes),
            stillArmed,
          );
          event('Captured a photo for the paired phone.');
        } catch (_) {
          await _post(id, {'type': 'camera_failed', 'id': request});
        }
      case 'camera_failed'
          when request != null && request == _photo?.id && id == _photo?.peer:
        _photo = null;
        event('The peer couldn’t take the photo.');
      case 'ocr_result' when request is String && body['text'] is String:
        if (_scan?.accept(id, request) == true) {
          _finishScan(body['text'] as String, _memberName(id));
        }
      case 'ocr_failed' when request is String:
        final route = _scan;
        if (route != null) {
          await _retryScan(
            route,
            id,
            request,
            'Worker declined or could not read the page',
          );
        }
      case 'ocr_cancel' when request is String && request.length == 36:
        _cancelledOffers.add((peer: id, id: request));
        if (_cancelledOffers.length > 16) {
          _cancelledOffers.remove(_cancelledOffers.first);
        }
        if (offered?.peer == id && offered?.id == request) {
          offered = null;
          event('The host withdrew the shared page.');
        } else if (_readingOffer?.peer == id && _readingOffer?.id == request) {
          _readingOffer = null;
          event('The host withdrew the shared page.');
        }
    }
  }

  Future<void> _image(String id, WireImage packet) async {
    if (packet.kind == ImageKind.camera) {
      if (packet.id != _photo?.id || id != _photo?.peer) return;
      _photo = null;
      if (scanBusy) return;
      _clearScanSummary();
      preview = packet.image;
      transcript = null;
      event('Remote Photo · image received from ${_memberName(id)}');
    } else if (_cancelledOffers.contains((peer: id, id: packet.id))) {
      return;
    } else if (shareOcr && !scanBusy) {
      offered = (peer: id, id: packet.id, bytes: packet.image);
      event('Shared page from ${_memberName(id)} · approve or decline.');
    } else {
      await _post(id, {'type': 'ocr_failed', 'id': packet.id});
    }
  }

  void _clearScanSummary() {
    scanStage = null;
    scanHandoff = null;
    scanTiming = null;
  }

  Future<void> review(bool accept) async {
    final page = offered;
    if (page == null) return;
    offered = null;
    if (!accept || !shareOcr) {
      event('Shared page declined.');
      await _post(page.peer, {'type': 'ocr_failed', 'id': page.id});
      return;
    }

    _readingOffer = page;
    working = true;
    event('Reading the shared page on this phone…');
    try {
      final text = await _recognize(page.bytes);
      if (_readingOffer == page) {
        final ok = await _post(page.peer, {
          'type': 'ocr_result',
          'id': page.id,
          'text': text,
        });
        if (!ok) await _post(page.peer, {'type': 'ocr_failed', 'id': page.id});
        event(
          ok
              ? 'Worker returned the recognized text.'
              : 'Couldn’t return the recognized text.',
        );
      }
    } catch (_) {
      if (_readingOffer == page) {
        await _post(page.peer, {'type': 'ocr_failed', 'id': page.id});
        event('Couldn’t read or return that page.');
      }
    } finally {
      _readingOffer = null;
      working = false;
      _update();
    }
  }

  Future<void> importPage() async {
    if (scanBusy) return;
    working = true;
    _update();
    final private = hostOnly;
    try {
      await closeCamera();
      final picture = await openFile(
        acceptedTypeGroups: const [
          XTypeGroup(
            label: 'Images',
            extensions: ['jpg', 'jpeg', 'png', 'heic', 'webp'],
            mimeTypes: ['image/*'],
            uniformTypeIdentifiers: ['public.image'],
          ),
        ],
      );
      if (picture == null) {
        working = false;
        _update();
        return;
      }
      if (await picture.length() > WireImage.imageLimit) {
        throw const FormatException('Image too large');
      }
      await _beginScan(await picture.readAsBytes(), private);
    } catch (_) {
      working = false;
      event('Choose a readable image under 20 MB.');
    }
  }

  Future<void> capturePage() async {
    if (scanBusy || cameraMode != CameraMode.scan) return;
    working = true;
    _update();
    final private = hostOnly;
    try {
      final picture = await _take();
      await closeCamera();
      await _beginScan(picture, private);
    } catch (_) {
      working = false;
      event('Couldn’t capture the page. Try again or import an image.');
    }
  }

  Future<void> _beginScan(Uint8List bytes, bool private) async {
    if (bytes.isEmpty || bytes.length > WireImage.imageLimit) {
      throw const FormatException('Invalid image');
    }
    final route = ScanRoute(hostOnly: private);
    _scan = route;
    _scanClock
      ..reset()
      ..start();
    _recoveryClock
      ..stop()
      ..reset();
    scanStage = 'Page ready on this phone';
    scanHandoff = null;
    scanTiming = null;
    _original = bytes;
    preview = bytes;
    transcript = null;
    await _dispatchScan(
      route,
      bytes,
      private ? 'Host only · no page transfer' : 'No OCR worker available',
    );
  }

  Future<void> _retryScan(
    ScanRoute route,
    String worker,
    String request,
    String reason,
  ) async {
    final image = _original;
    if (_scan != route || image == null || !route.retry(worker, request)) {
      return;
    }
    _scanTimeout?.cancel();
    _cancelWorker(worker, request);
    if (!_recoveryClock.isRunning) _recoveryClock.start();
    await _dispatchScan(route, image, reason);
  }

  Future<void> _dispatchScan(
    ScanRoute route,
    Uint8List image,
    String reason,
  ) async {
    final worker = route.hostOnly
        ? null
        : peerFor('Text recognition', eligible: (peer) => !route.tried(peer));
    if (worker == null || !route.offerTo(worker)) {
      await _readOnHost(reason);
      return;
    }
    final request = route.id;
    final retried = _recoveryClock.isRunning;
    final reader = _memberName(worker);
    scanStage = 'Waiting for $reader to read the page';
    if (retried) scanHandoff = '$reason → reassigned to $reader';
    event(
      retried ? scanHandoff! : 'Shared page → $reader · waiting for worker',
    );
    _scanTimeout = Timer(const Duration(seconds: 60), () {
      unawaited(_retryScan(route, worker, request, 'Worker timed out'));
    });
    try {
      await _sendImage(
        worker,
        WireImage(ImageKind.ocr, request, image),
        () => _scan == route && route.awaits(worker, request),
      );
    } catch (_) {
      await _retryScan(route, worker, request, 'Transfer interrupted');
    }
  }

  void _cancelWorker(String peer, String request) {
    unawaited(_post(peer, {'type': 'ocr_cancel', 'id': request}));
  }

  Future<void> finishOnHost() async {
    if (!canFinishOnHost) return;
    if (!_recoveryClock.isRunning) _recoveryClock.start();
    await _readOnHost('Host chose to finish locally');
  }

  Future<void> _readOnHost(String reason) async {
    final scan = _scan;
    final image = _original;
    if (scan == null || image == null) return;
    final worker = scan.worker;
    if (!scan.fallback()) return;
    _scanTimeout?.cancel();
    if (worker != null) _cancelWorker(worker, scan.id);
    if (_recoveryClock.isRunning) {
      scanHandoff = '$reason → reading on this phone';
    }
    scanStage = 'Reading on this phone';
    event(
      scan.hostOnly
          ? 'Reading the private page on this phone.'
          : '$reason → reading on host',
    );
    try {
      final text = await _recognize(image);
      if (_scan != scan || _closed) return;
      scan.finishLocal();
      _finishScan(text, 'host');
    } catch (_) {
      scan.finishLocal();
      working = false;
      _scanClock.stop();
      _recoveryClock.stop();
      scanStage = 'Scan failed';
      event('Couldn’t read the page. Try a clear image with printed text.');
    }
  }

  void _finishScan(String text, String by) {
    _scanTimeout?.cancel();
    working = false;
    preview = _original;
    transcript = text;
    _scanClock.stop();
    final seconds = (_scanClock.elapsedMilliseconds / 1000).toStringAsFixed(1);
    scanStage = by == 'host' ? 'Done on this phone' : 'Done on $by';
    scanTiming = '$seconds s total';
    if (_recoveryClock.isRunning) {
      _recoveryClock.stop();
      final recovery = (_recoveryClock.elapsedMilliseconds / 1000)
          .toStringAsFixed(1);
      scanTiming = '$scanTiming · $recovery s after handoff';
    }
    event('Scan complete · $by · $seconds s');
  }

  Future<File> _scratch(String suffix) async {
    _workspace ??= getTemporaryDirectory().then(
      (directory) => directory.createTemp('devicemesh-'),
    );
    final dir = await _workspace!;
    return File('${dir.path}/${WireImage.requestId()}.$suffix');
  }

  Future<void> _sendImage(
    String id,
    WireImage packet,
    bool Function() allowed,
  ) async {
    if (!allowed() || _closed || !members.containsKey(id)) return;
    final file = await _scratch('packet');
    try {
      await file.writeAsBytes(packet.encode());
      if (allowed() && !_closed && members.containsKey(id)) {
        await device.sendFile(id, file.path);
      }
    } finally {
      await _delete(file);
    }
  }

  Future<String> _recognize(Uint8List bytes) async {
    final file = await _scratch('image');
    try {
      await file.writeAsBytes(bytes);
      return await device.readText(file.path);
    } finally {
      await _delete(file);
    }
  }

  Future<void> exportPdf() async {
    final image = _original;
    final text = transcript;
    if (image == null || text == null || exporting) return;
    exporting = true;
    _update();
    File? exportFile;
    try {
      final document = pdf.Document(title: 'DeviceMesh scan');
      final memory = pdf.MemoryImage(await _pdfPng(image));
      document.addPage(
        pdf.Page(
          pageFormat: PdfPageFormat.a4,
          build: (_) => pdf.Column(
            children: [
              pdf.Text('DeviceMesh scan', style: pdf.TextStyle(fontSize: 18)),
              pdf.SizedBox(height: 16),
              pdf.Expanded(
                child: pdf.Center(
                  child: pdf.Image(memory, fit: pdf.BoxFit.contain),
                ),
              ),
            ],
          ),
        ),
      );
      final lines = text.isEmpty ? ['No text detected.'] : text.split('\n');
      final longestLine = lines.fold(1, (length, line) {
        final width = line.runes.length;
        return width > length ? width : length;
      });
      final transcriptStyle = pdf.TextStyle(
        font: pdf.Font.courier(),
        fontSize: (750 / longestLine).clamp(1, 10).toDouble(),
      );
      document.addPage(
        pdf.MultiPage(
          build: (_) => [
            pdf.Header(level: 0, text: 'Recognized text'),
            for (final line in lines)
              if (line.isEmpty)
                pdf.SizedBox(height: transcriptStyle.fontSize)
              else
                pdf.Text(line, style: transcriptStyle),
          ],
        ),
      );
      final directory = await (_workspace ??= getTemporaryDirectory().then(
        (dir) => dir.createTemp('devicemesh-'),
      ));
      exportFile = File('${directory.path}/DeviceMesh-scan.pdf');
      await exportFile.writeAsBytes(await document.save());
      await device.exportPdf(exportFile.path);
      event('Scan PDF ready with searchable text.');
    } catch (_) {
      event('Couldn’t export the scan PDF.');
    } finally {
      if (exportFile != null) await _delete(exportFile);
      exporting = false;
      _update();
    }
  }

  static Future<Uint8List> _pdfPng(Uint8List source) async {
    final buffer = await ui.ImmutableBuffer.fromUint8List(source);
    try {
      final descriptor = await ui.ImageDescriptor.encoded(buffer);
      try {
        final scale =
            1800 /
            (descriptor.width > descriptor.height
                ? descriptor.width
                : descriptor.height);
        final codec = await descriptor.instantiateCodec(
          targetWidth: scale < 1
              ? (descriptor.width * scale).round().clamp(1, 1800)
              : null,
          targetHeight: scale < 1
              ? (descriptor.height * scale).round().clamp(1, 1800)
              : null,
        );
        try {
          final frame = await codec.getNextFrame();
          try {
            final data = await frame.image.toByteData(
              format: ui.ImageByteFormat.png,
            );
            if (data == null) {
              throw const FormatException('Could not prepare the PDF image');
            }
            return data.buffer.asUint8List(
              data.offsetInBytes,
              data.lengthInBytes,
            );
          } finally {
            frame.image.dispose();
          }
        } finally {
          codec.dispose();
        }
      } finally {
        descriptor.dispose();
      }
    } finally {
      buffer.dispose();
    }
  }

  static Future<void> _delete(File file) async {
    try {
      await file.delete();
    } on FileSystemException {
      // Temporary files are also collected by the platform.
    }
  }

  @override
  void dispose() {
    _closed = true;
    _subscription?.cancel();
    _localTorchTimer?.cancel();
    _scanTimeout?.cancel();
    unawaited(camera?.dispose());
    unawaited(_setTorch(false));
    unawaited(device.end());
    super.dispose();
  }
}
