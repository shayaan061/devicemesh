import 'dart:async';

import 'wire.dart';

typedef MeetingEntry = ({String speaker, int elapsedMs, String text});
typedef MeetingSend =
    Future<bool> Function(String peer, Map<String, Object> message);

class MeetingNotes {
  MeetingNotes(this.send, this.changed, this.peerName);

  final MeetingSend send;
  final void Function() changed;
  final String Function(String) peerName;
  final _hostClock = Stopwatch();
  final entries = <MeetingEntry>[];
  final _tickets = <String, ({String peer, int elapsedMs})>{};
  final _saved = <String, String>{};
  String? _meetingId;
  String? _host;
  String? _ticket;
  int? contributionTime;
  Completer<bool>? _reservation;
  Completer<bool>? _receipt;
  String? summary;
  bool aiSummary = false;
  String? hostModelPath;

  bool get isHost => _hostClock.isRunning;
  bool get active => _meetingId != null;
  String? get id => _meetingId;

  void start(Iterable<String> peers) {
    if (active) return;
    _meetingId = WireImage.requestId();
    _hostClock
      ..reset()
      ..start();
    entries.clear();
    summary = null;
    aiSummary = false;
    for (final peer in peers) {
      announce(peer);
    }
    changed();
  }

  void announce(String peer) {
    if (_meetingId case final id? when isHost) {
      unawaited(send(peer, {'type': 'meeting_open', 'meeting': id}));
    }
  }

  void stop(Iterable<String> peers) {
    final id = _meetingId;
    if (id != null && isHost) {
      for (final peer in peers) {
        unawaited(send(peer, {'type': 'meeting_close', 'meeting': id}));
      }
    }
    _clear();
  }

  void remove(String peer) {
    _tickets.removeWhere((_, ticket) => ticket.peer == peer);
    if (_host == peer) _clear();
  }

  void _clear() {
    _hostClock.stop();
    _meetingId = null;
    _host = null;
    _tickets.clear();
    _saved.clear();
    _complete(_reservation, false);
    _complete(_receipt, false);
    _reservation = null;
    _receipt = null;
    discardContribution();
  }

  void discardContribution() {
    _ticket = null;
    contributionTime = null;
    changed();
  }

  Future<bool> reserve() async {
    final id = _meetingId;
    if (id == null || _reservation != null) return false;
    if (contributionTime != null) return true;
    if (isHost) {
      contributionTime = _hostClock.elapsedMilliseconds;
      changed();
      return true;
    }
    final host = _host;
    if (host == null) return false;
    final ticket = WireImage.requestId();
    final pending = Completer<bool>();
    _ticket = ticket;
    _reservation = pending;
    try {
      return await send(host, {
            'type': 'meeting_reserve',
            'meeting': id,
            'ticket': ticket,
          }) &&
          await pending.future.timeout(
            const Duration(seconds: 6),
            onTimeout: () => false,
          );
    } finally {
      if (identical(_reservation, pending)) _reservation = null;
      if (contributionTime == null && _ticket == ticket) _ticket = null;
    }
  }

  Future<bool> contribute(String text, {String? speaker}) async {
    final id = _meetingId;
    final at = contributionTime;
    final content = text.trim();
    if (id == null ||
        at == null ||
        content.isEmpty ||
        content.length > 1200 ||
        _receipt != null) {
      return false;
    }
    if (isHost) {
      _add(_speaker(speaker, 'Host'), at, content);
      discardContribution();
      return true;
    }
    final host = _host;
    final ticket = _ticket;
    if (host == null || ticket == null) return false;
    final pending = Completer<bool>();
    _receipt = pending;
    try {
      final delivered =
          await send(host, {
            'type': 'meeting_text',
            'meeting': id,
            'ticket': ticket,
            'text': content,
            if (speaker != null && speaker.trim().isNotEmpty)
              'speaker': _speaker(speaker, ''),
          }) &&
          await pending.future.timeout(
            const Duration(seconds: 8),
            onTimeout: () => false,
          );
      if (delivered && ticket == _ticket) discardContribution();
      return delivered;
    } finally {
      if (identical(_receipt, pending)) _receipt = null;
    }
  }

  Future<void> receive(
    String peer,
    Map<String, dynamic> body, {
    required bool fromHost,
  }) async {
    final id = body['meeting'];
    if (id is! String || id.length != 36) return;
    final type = body['type'];
    if (fromHost && type == 'meeting_open') {
      if (id != _meetingId) {
        _clear();
        _host = peer;
        _meetingId = id;
        changed();
      }
      return;
    }
    if (id != _meetingId) return;
    if (fromHost && type == 'meeting_close') {
      _clear();
      return;
    }
    final ticket = body['ticket'];
    if (ticket is! String || ticket.length != 36) return;
    switch (type) {
      case 'meeting_reserve' when isHost && !_saved.containsKey(ticket):
        final previous = _tickets[ticket];
        if (previous != null && previous.peer != peer) return;
        _tickets.removeWhere(
          (key, value) => key != ticket && value.peer == peer,
        );
        final at = previous?.elapsedMs ?? _hostClock.elapsedMilliseconds;
        _tickets[ticket] = (peer: peer, elapsedMs: at);
        await send(peer, {
          'type': 'meeting_tick',
          'meeting': id,
          'ticket': ticket,
          'at': at,
        });
      case 'meeting_tick' when fromHost && ticket == _ticket:
        final at = body['at'];
        if (at is int && at >= 0 && _reservation != null) {
          contributionTime = at;
          _complete(_reservation, true);
          changed();
        }
      case 'meeting_text' when isHost:
        final reservation = _tickets[ticket];
        final raw = body['text'];
        if (reservation != null &&
            reservation.peer == peer &&
            raw is String &&
            raw.trim().isNotEmpty &&
            raw.length <= 1200) {
          _tickets.remove(ticket);
          _saved[ticket] = peer;
          _add(
            _speaker(body['speaker'], peerName(peer)),
            reservation.elapsedMs,
            raw.trim(),
          );
        }
        if (_saved[ticket] == peer) {
          await send(peer, {
            'type': 'meeting_saved',
            'meeting': id,
            'ticket': ticket,
          });
        }
      case 'meeting_saved' when fromHost && ticket == _ticket:
        _complete(_receipt, true);
    }
  }

  static String _speaker(Object? name, String fallback) {
    if (name is! String || name.trim().isEmpty || name.trim().length > 28) {
      return fallback;
    }
    return name.trim().replaceAll(RegExp(r'\s+'), ' ');
  }

  void _add(String speaker, int elapsedMs, String text) {
    final entry = (speaker: speaker, elapsedMs: elapsedMs, text: text);
    final newer = entries.indexWhere((item) => item.elapsedMs > elapsedMs);
    if (newer < 0) {
      entries.add(entry);
    } else {
      entries.insert(newer, entry);
    }
    summary = null;
    aiSummary = false;
    changed();
  }

  static void _complete(Completer<bool>? completer, bool value) {
    if (completer != null && !completer.isCompleted) completer.complete(value);
  }

  static String timestamp(int ms) {
    final seconds = ms ~/ 1000;
    return '${(seconds ~/ 60).toString().padLeft(2, '0')}:${(seconds % 60).toString().padLeft(2, '0')}';
  }
}
