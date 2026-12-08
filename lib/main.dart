import 'dart:async';

import 'package:flutter/material.dart';

import 'native_device.dart';
import 'meeting_panel.dart';
import 'workflow.dart';

const _ink = Color(0xff0c0c0e);
const _panel = Color(0xff141419);
const _blue = Color(0xff5f89f2);
const _label = Color(0xff9ab4ff);
const _paper = Color(0xfff4f2e8);
const _muted = Color(0xffb1b5c1);

void main() {
  WidgetsFlutterBinding.ensureInitialized();
  runApp(const DeviceMesh());
}

class DeviceMesh extends StatelessWidget {
  const DeviceMesh({super.key});

  @override
  Widget build(BuildContext context) => MaterialApp(
    title: 'DeviceMesh',
    debugShowCheckedModeBanner: false,
    theme: ThemeData(
      brightness: Brightness.dark,
      colorScheme: const ColorScheme.dark(
        primary: _blue,
        surface: _panel,
        onSurface: _paper,
      ),
      scaffoldBackgroundColor: _ink,
      useMaterial3: true,
    ),
    home: const Toolbox(),
  );
}

class Toolbox extends StatefulWidget {
  const Toolbox({super.key});

  @override
  State<Toolbox> createState() => _ToolboxState();
}

class _ToolboxState extends State<Toolbox> {
  final workflow = Workflow(NativeDevice());
  DialogRoute<bool>? _pairingDialog;
  PairRequest? _shownPairing;
  bool _pairingSyncScheduled = false;

  @override
  void initState() {
    super.initState();
    workflow.addListener(_showPairing);
    workflow.start();
  }

  void _showPairing() {
    if (_pairingSyncScheduled || workflow.pairing == _shownPairing) return;
    _pairingSyncScheduled = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _pairingSyncScheduled = false;
      if (!mounted) return;
      final request = workflow.pairing;
      if (request == _shownPairing) return;
      final previous = _pairingDialog;
      _pairingDialog = null;
      _shownPairing = null;
      if (previous != null && previous.isActive) {
        previous.navigator?.removeRoute(previous);
      }
      if (request != null) unawaited(_presentPairing(request));
    });
  }

  Future<void> _presentPairing(PairRequest request) async {
    final dialog = DialogRoute<bool>(
      context: context,
      barrierDismissible: false,
      builder: (context) => AlertDialog(
        title: Text('Verify ${request.name}'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            const Text('Confirm this code appears on both phones.'),
            const SizedBox(height: 12),
            Text(
              request.code,
              style: const TextStyle(
                fontSize: 30,
                fontWeight: FontWeight.w800,
                letterSpacing: 5,
              ),
            ),
          ],
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(context, false),
            child: const Text('Cancel'),
          ),
          FilledButton(
            onPressed: () => Navigator.pop(context, true),
            child: const Text('Codes match'),
          ),
        ],
      ),
    );
    _shownPairing = request;
    _pairingDialog = dialog;
    final accepted = await Navigator.of(
      context,
      rootNavigator: true,
    ).push(dialog);
    if (!mounted || _pairingDialog != dialog) return;
    _shownPairing = null;
    _pairingDialog = null;
    if (workflow.pairing == request) {
      await workflow.confirm(accepted == true);
    }
  }

  @override
  void dispose() {
    workflow.removeListener(_showPairing);
    workflow.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) => Scaffold(
    body: Stack(
      fit: StackFit.expand,
      children: [
        const CustomPaint(painter: _DotGrid()),
        SafeArea(
          child: ListenableBuilder(
            listenable: workflow,
            builder: (context, _) => SingleChildScrollView(
              padding: const EdgeInsets.fromLTRB(20, 22, 20, 28),
              child: Center(
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 560),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      const Text(
                        'DeviceMesh',
                        style: TextStyle(
                          color: _paper,
                          fontSize: 43,
                          fontWeight: FontWeight.w900,
                          height: 1.05,
                        ),
                      ),
                      const SizedBox(height: 9),
                      const Text(
                        'Meeting notes from nearby phones.',
                        style: TextStyle(color: _muted, fontSize: 16),
                      ),
                      const Padding(
                        padding: EdgeInsets.only(top: 18, bottom: 20),
                        child: Divider(color: _blue, thickness: 2, height: 2),
                      ),
                      _section('SESSION', [
                        Semantics(
                          liveRegion: true,
                          child: Text(workflow.status),
                        ),
                        const SizedBox(height: 10),
                        if (workflow.link == LinkState.idle) ...[
                          _actions(
                            _button('Host', () => workflow.hostOrJoin(true)),
                            _button(
                              'Join',
                              () => workflow.hostOrJoin(false),
                              primary: false,
                            ),
                          ),
                        ] else ...[
                          for (final entry in workflow.peers.entries)
                            if (workflow.link == LinkState.joining)
                              _button(
                                'Connect to ${entry.value}',
                                () => workflow.connect(entry.key),
                              ),
                          for (final entry in workflow.members.entries)
                            Padding(
                              padding: const EdgeInsets.only(bottom: 7),
                              child: Text(
                                entry.value,
                                style: const TextStyle(color: _muted),
                              ),
                            ),
                          _button(
                            'End session',
                            () => workflow.end(),
                            primary: false,
                          ),
                        ],
                      ]),
                      if (workflow.hosting ||
                          workflow.connected ||
                          workflow.meeting.entries.isNotEmpty)
                        _section('MEETING NOTES', [
                          MeetingPanel(
                            key: ValueKey(workflow.meeting.id),
                            notes: workflow.meeting,
                            host: workflow.hosting,
                            start: () =>
                                workflow.meeting.start(workflow.members.keys),
                            stop: () =>
                                workflow.meeting.stop(workflow.members.keys),
                            button: (label, action) => _button(label, action),
                          ),
                        ]),
                    ],
                  ),
                ),
              ),
            ),
          ),
        ),
      ],
    ),
  );

  Widget _section(String label, List<Widget> children) => Container(
    margin: const EdgeInsets.only(bottom: 17),
    padding: const EdgeInsets.all(15),
    decoration: BoxDecoration(
      color: _panel,
      border: Border.all(color: _paper, width: 2),
      borderRadius: BorderRadius.circular(5),
      boxShadow: const [
        BoxShadow(color: Color(0xff30313a), offset: Offset(3, 3)),
      ],
    ),
    child: Column(
      crossAxisAlignment: CrossAxisAlignment.stretch,
      children: [
        Semantics(
          header: true,
          child: Text(
            label,
            style: const TextStyle(
              color: _label,
              fontFamily: 'monospace',
              letterSpacing: 2,
              fontWeight: FontWeight.w700,
              fontSize: 12,
            ),
          ),
        ),
        const SizedBox(height: 9),
        ...children,
      ],
    ),
  );

  Widget _actions(Widget first, Widget second) => Row(
    children: [
      Expanded(child: first),
      const SizedBox(width: 9),
      Expanded(child: second),
    ],
  );

  Widget _button(String label, VoidCallback? action, {bool primary = true}) =>
      Padding(
        padding: const EdgeInsets.only(bottom: 4),
        child: Container(
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(4),
            boxShadow: [
              if (action != null)
                BoxShadow(
                  color: primary ? _paper : const Color(0xff365dbf),
                  offset: const Offset(3, 3),
                ),
            ],
          ),
          child: OutlinedButton(
            onPressed: action,
            style: OutlinedButton.styleFrom(
              minimumSize: const Size(0, 48),
              padding: const EdgeInsets.symmetric(horizontal: 8, vertical: 8),
              backgroundColor: primary ? _blue : _panel,
              foregroundColor: primary ? _ink : _paper,
              disabledBackgroundColor: const Color(0xff252b3c),
              disabledForegroundColor: _muted,
              side: BorderSide(
                color: action == null
                    ? const Color(0xff50566a)
                    : (primary ? _paper : _blue),
                width: 2,
              ),
              shape: RoundedRectangleBorder(
                borderRadius: BorderRadius.circular(4),
              ),
            ),
            child: Text(
              label.toUpperCase(),
              textAlign: TextAlign.center,
              style: const TextStyle(
                fontWeight: FontWeight.w900,
                letterSpacing: 0.6,
                fontSize: 12,
              ),
            ),
          ),
        ),
      );
}

class _DotGrid extends CustomPainter {
  const _DotGrid();

  @override
  void paint(Canvas canvas, Size size) {
    final paint = Paint()..color = const Color(0xff28282e);
    for (double x = 10; x < size.width; x += 20) {
      for (double y = 10; y < size.height; y += 20) {
        canvas.drawCircle(Offset(x, y), 0.8, paint);
      }
    }
  }

  @override
  bool shouldRepaint(_DotGrid oldDelegate) => false;
}
