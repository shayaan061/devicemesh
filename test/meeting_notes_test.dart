import 'package:device_mesh/meeting_notes.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  test('late peer uses the active host clock and submits text only', () async {
    final messages = <Map<String, Object>>[];
    late MeetingNotes host;
    late MeetingNotes early;
    late MeetingNotes latePeer;
    final peers = <String, MeetingNotes>{};
    host = MeetingNotes(
      (peer, data) async {
        await peers[peer]!.receive('host', data, fromHost: true);
        return true;
      },
      () {},
      (peer) => peer,
    );
    MeetingNotes connect(String name) {
      return peers[name] = MeetingNotes(
        (peer, data) async {
          messages.add(data);
          await host.receive(name, data, fromHost: false);
          return true;
        },
        () {},
        (peer) => peer,
      );
    }

    early = connect('early');
    host.start(peers.keys);
    expect(await early.reserve(), isTrue);
    final earlyTime = early.contributionTime!;
    await Future<void>.delayed(const Duration(milliseconds: 25));
    latePeer = connect('late');
    host.announce('late');
    expect(latePeer.id, host.id);
    expect(await latePeer.reserve(), isTrue);
    expect(latePeer.contributionTime!, greaterThan(earlyTime));

    // Arrival order is the opposite of the capture order.
    expect(
      await latePeer.contribute('I will send the slides.', speaker: 'Noor'),
      isTrue,
    );
    expect(await early.contribute('I will check the build.'), isTrue);
    expect(host.entries.map((entry) => entry.speaker), ['early', 'Noor']);
    final contribution = messages.firstWhere(
      (message) => message['type'] == 'meeting_text',
    );
    expect(contribution.keys.toSet(), {
      'type',
      'meeting',
      'ticket',
      'text',
      'speaker',
    });
    host.stop(peers.keys);
    expect(latePeer.active, isFalse);
    expect(host.entries, hasLength(2));
  });
}
