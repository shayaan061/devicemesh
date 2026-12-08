import 'dart:async';

import 'package:device_mesh/native_device.dart';
import 'package:device_mesh/workflow.dart';
import 'package:flutter_test/flutter_test.dart';

class _Transport extends NativeDevice {
  final updates = StreamController<Map<Object?, Object?>>.broadcast(sync: true);
  final declined = <String>[];
  int? capacity;

  @override
  Stream<Map<Object?, Object?>> get events => updates.stream;
  @override
  Future<bool> hasTorch() async => false;
  @override
  Future<void> host(bool advertise, {int maxPeers = 1}) async {
    capacity = maxPeers;
  }

  @override
  Future<void> confirm(String peer, bool accept) async {
    if (!accept) declined.add(peer);
  }

  @override
  Future<void> send(String peer, Map<String, Object> message) async {}
  @override
  Future<void> end() async {}

  void offer(String peer) =>
      updates.add({'type': 'pair', 'peer': peer, 'code': 'ABCDE'});

  void connected(String peer) =>
      updates.add({'type': 'connected', 'peer': peer, 'name': peer});
}

void main() {
  test('host accepts four peers and reopens a spot when one leaves', () async {
    final transport = _Transport();
    final workflow = Workflow(transport)..start();
    await workflow.hostOrJoin(true);
    expect(transport.capacity, 4);

    for (final peer in ['A', 'B', 'C', 'D']) {
      transport.offer(peer);
      await workflow.confirm(true);
      transport.connected(peer);
    }
    expect(workflow.status, '5/5 phones connected · Session full');
    transport.offer('extra');
    expect(transport.declined, ['extra']);
    transport.updates.add({'type': 'disconnected', 'peer': 'B'});
    expect(workflow.status, '4/5 phones connected · 1 spot open');
    transport.offer('extra');
    await workflow.confirm(true);
    transport.connected('extra');
    expect(workflow.members.keys, containsAll(['A', 'C', 'D', 'extra']));
    workflow.dispose();
    await transport.updates.close();
  });
}
