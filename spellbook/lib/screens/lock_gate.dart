import 'package:flutter/material.dart';

import '../store.dart';
import 'lock_screen.dart';

/// Keeps the app behind the sigil while the lock is on: when the app opens,
/// and when it comes back after a minute or more away. While the app is in
/// the background its content is covered, so the app switcher shows nothing.
class LockGate extends StatefulWidget {
  const LockGate({super.key, required this.child});
  final Widget child;

  static const awayLimit = Duration(minutes: 1);

  @override
  State<LockGate> createState() => _LockGateState();
}

class _LockGateState extends State<LockGate> with WidgetsBindingObserver {
  late bool _locked = store.lockEnabled;
  bool _covered = false;
  DateTime? _leftAt;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    SigilLock.loadArt();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    super.dispose();
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (!store.lockEnabled) {
      if (_covered || _locked) setState(() => _covered = _locked = false);
      return;
    }
    switch (state) {
      case AppLifecycleState.inactive:
        if (!_covered) setState(() => _covered = true);
      case AppLifecycleState.hidden:
      case AppLifecycleState.paused:
        _leftAt ??= DateTime.now();
        if (!_covered) setState(() => _covered = true);
      case AppLifecycleState.resumed:
        final away = _leftAt == null ? Duration.zero : DateTime.now().difference(_leftAt!);
        _leftAt = null;
        setState(() {
          _covered = false;
          if (away >= LockGate.awayLimit) _locked = true;
        });
      case AppLifecycleState.detached:
        break;
    }
  }

  void _unlock() => setState(() => _locked = false);

  @override
  Widget build(BuildContext context) {
    final locked = _locked && store.lockEnabled;
    return Stack(
      children: [
        // Kept alive underneath so reading picks up where it was.
        ExcludeFocus(excluding: locked, child: TickerMode(enabled: !locked, child: widget.child)),
        if (locked)
          Positioned.fill(
            child: HeroControllerScope.none(
              child: Navigator(
                onGenerateRoute: (_) => PageRouteBuilder(
                  pageBuilder: (context, a1, a2) => SigilLock(
                    onSequence: (seq) async {
                      final ok = store.checkLockSequence(seq);
                      if (ok) Future.delayed(const Duration(milliseconds: 650), _unlock);
                      return ok;
                    },
                    onIncantation: (words) async {
                      final ok = store.checkIncantation(words);
                      if (ok) Future.delayed(const Duration(milliseconds: 650), _unlock);
                      return ok;
                    },
                  ),
                ),
              ),
            ),
          ),
        if (_covered && !locked) const Positioned.fill(child: ColoredBox(color: Color(0xFF07030B))),
      ],
    );
  }
}

/// Asks for the current combination (or incantation). True when given.
Future<bool> verifySigil(BuildContext context) async {
  if (!store.hasLockSequence) return true;
  final ok = await Navigator.of(context).push<bool>(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (ctx) {
      void done() => Future.delayed(const Duration(milliseconds: 650), () {
            if (ctx.mounted) Navigator.of(ctx).pop(true);
          });
      return SigilLock(
        title: 'Prove yourself',
        subtitle: 'Trace your current sigil',
        onClose: () => Navigator.of(ctx).pop(false),
        onSequence: (seq) async {
          final ok = store.checkLockSequence(seq);
          if (ok) done();
          return ok;
        },
        onIncantation: (words) async {
          final ok = store.checkIncantation(words);
          if (ok) done();
          return ok;
        },
      );
    },
  ));
  return ok ?? false;
}

/// Records a new combination, traced twice. Returns it, or null if cancelled.
Future<List<int>?> recordSigil(BuildContext context) {
  return Navigator.of(context).push<List<int>>(MaterialPageRoute(
    fullscreenDialog: true,
    builder: (_) => const _RecordSigil(),
  ));
}

class _RecordSigil extends StatefulWidget {
  const _RecordSigil();
  @override
  State<_RecordSigil> createState() => _RecordSigilState();
}

class _RecordSigilState extends State<_RecordSigil> {
  static const minPoints = 6;
  List<int>? _first;
  String _hint = 'Touch at least $minPoints points, then pause';

  @override
  Widget build(BuildContext context) {
    return SigilLock(
      title: _first == null ? 'Draw a new sigil' : 'Trace it once more',
      subtitle: _hint,
      showIncantation: false,
      onClose: () => Navigator.of(context).pop(),
      onSequence: (seq) async {
        if (_first == null) {
          if (seq.length < minPoints) {
            setState(() => _hint = 'Too short: use at least $minPoints points');
            return false;
          }
          setState(() {
            _first = seq;
            _hint = 'Same points, same order';
          });
          return true;
        }
        final same =
            seq.length == _first!.length && List.generate(seq.length, (i) => seq[i] == _first![i]).every((x) => x);
        if (!same) {
          setState(() {
            _first = null;
            _hint = "They didn't match. Start again";
          });
          return false;
        }
        final nav = Navigator.of(context);
        Future.delayed(const Duration(milliseconds: 650), () {
          if (mounted) nav.pop(seq);
        });
        return true;
      },
      onIncantation: (_) async => false,
    );
  }
}

/// Asks for a new incantation, typed twice. Returns it, or null if cancelled.
Future<String?> askNewIncantation(BuildContext context) {
  final a = TextEditingController(), b = TextEditingController();
  String? error;
  return showDialog<String>(
    context: context,
    builder: (ctx) => StatefulBuilder(
      builder: (ctx, setState) => AlertDialog(
        title: const Text('New incantation'),
        content: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            TextField(
              controller: a,
              autofocus: true,
              obscureText: true,
              decoration: const InputDecoration(labelText: 'Incantation'),
            ),
            TextField(
              controller: b,
              obscureText: true,
              decoration: InputDecoration(labelText: 'Speak it again', errorText: error),
            ),
            const SizedBox(height: 8),
            const Text('Capital letters and spaces at the ends do not matter.', style: TextStyle(fontSize: 12)),
          ],
        ),
        actions: [
          TextButton(onPressed: () => Navigator.pop(ctx), child: const Text('Cancel')),
          FilledButton(
            onPressed: () {
              final w = a.text.trim();
              if (w.length < 3) {
                setState(() => error = 'Use at least 3 letters');
              } else if (w.toLowerCase() != b.text.trim().toLowerCase()) {
                setState(() => error = "They don't match");
              } else {
                Navigator.pop(ctx, w);
              }
            },
            child: const Text('Save'),
          ),
        ],
      ),
    ),
  );
}
