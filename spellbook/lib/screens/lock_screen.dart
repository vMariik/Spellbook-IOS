import 'dart:math' as math;
import 'dart:ui' as ui;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

/// The sigil lock: a transmutation circle with points to touch in order.
/// The centre gem opens "Speak the Incantation" instead.
///
/// [onSequence] gets the touched points (ids 0–13) once the person stops
/// touching for a moment; it returns whether they were right. [onIncantation]
/// checks typed words. When [setup] is set, the screen records a new
/// sequence instead (asked twice).
class SigilLock extends StatefulWidget {
  const SigilLock({
    super.key,
    required this.onSequence,
    required this.onIncantation,
    this.title = 'Trace the sigil',
    this.subtitle = 'Touch the runes in their order',
    this.showIncantation = true,
    this.initialTrail = const [],
    this.animate = true,
    this.onClose,
  });

  /// Shows a close button (used when setting a new combination).
  final VoidCallback? onClose;

  final Future<bool> Function(List<int> sequence) onSequence;
  final Future<bool> Function(String words) onIncantation;
  final String title;
  final String subtitle;
  final bool showIncantation;
  final List<int> initialTrail; // for previews
  final bool animate;

  static const int points = 14;

  /// The painted seal (frame, rune band and stone disc). Loaded once.
  static ui.Image? art;
  static Future<void> loadArt() async {
    if (art != null) return;
    final data = await rootBundle.load('assets/lock/seal.jpg');
    final codec = await ui.instantiateImageCodec(data.buffer.asUint8List());
    art = (await codec.getNextFrame()).image;
  }

  @override
  State<SigilLock> createState() => _SigilLockState();
}

class _Ripple {
  _Ripple(this.at, this.start);
  final Offset at;
  final double start;
}

class _SigilLockState extends State<SigilLock> with TickerProviderStateMixin {
  late final AnimationController _clock;
  late final List<int> _trail = [...widget.initialTrail];
  final List<_Ripple> _ripples = [];
  double _flare = 0; // success
  double _error = 0; // wrong
  bool _checking = false;
  DateTime _lastTouch = DateTime(2000);

  double get _t => _clock.lastElapsedDuration == null ? 0 : _clock.lastElapsedDuration!.inMicroseconds / 1e6;

  @override
  void initState() {
    super.initState();
    _clock = AnimationController(vsync: this, duration: const Duration(days: 1));
    if (widget.animate) _clock.forward();
    _clock.addListener(_tick);
    if (SigilLock.art == null) {
      SigilLock.loadArt().then((_) {
        if (mounted) setState(() {});
      });
    }
  }

  void _tick() {
    final now = _t;
    _ripples.removeWhere((r) => now - r.start > 0.9);
    if (_error > 0) _error = math.max(0, _error - 0.025);
    if (_flare > 0 && !_checking) _flare = math.max(0, _flare - 0.02);
    // A short pause after the last touch submits the sequence.
    if (_trail.isNotEmpty &&
        !_checking &&
        DateTime.now().difference(_lastTouch) > const Duration(milliseconds: 1100)) {
      _submit();
    }
    setState(() {});
  }

  @override
  void dispose() {
    _clock.dispose();
    super.dispose();
  }

  Future<void> _submit() async {
    _checking = true;
    final seq = [..._trail];
    final ok = await widget.onSequence(seq);
    if (!mounted) return;
    if (ok) {
      HapticFeedback.mediumImpact();
      _flare = 1;
    } else {
      HapticFeedback.heavyImpact();
      _error = 1;
    }
    _trail.clear();
    _checking = false;
  }

  void _touch(Offset local, Size size) {
    final g = SigilGeometry(size);
    if ((local - g.center).distance < g.r * 0.2 && widget.showIncantation) {
      HapticFeedback.selectionClick();
      _ripples.add(_Ripple(g.center, _t));
      _incantation();
      return;
    }
    for (var i = 0; i < SigilLock.points; i++) {
      if ((local - g.node(i)).distance < g.r * 0.11) {
        HapticFeedback.lightImpact();
        _trail.add(i);
        _ripples.add(_Ripple(g.node(i), _t));
        _lastTouch = DateTime.now();
        return;
      }
    }
  }

  Future<void> _incantation() async {
    final ctl = TextEditingController();
    final words = await showDialog<String>(
      context: context,
      barrierColor: const Color(0xB0000000),
      builder: (ctx) => _IncantationDialog(controller: ctl),
    );
    if (words == null || !mounted) return;
    final ok = await widget.onIncantation(words);
    if (!mounted) return;
    setState(() => ok ? _flare = 1 : _error = 1);
    HapticFeedback.mediumImpact();
  }

  @override
  Widget build(BuildContext context) {
    final media = MediaQuery.of(context);
    final shake = _error > 0 ? math.sin(_error * 40) * 10 * _error : 0.0;
    return Scaffold(
      backgroundColor: const Color(0xFF07030B),
      body: Stack(
        children: [
          Positioned.fill(child: CustomPaint(painter: _SmokePainter(_t, _flare))),
          Column(
            children: [
              SizedBox(height: media.padding.top + 36),
              const Text('SPELLBOOK',
                  style: TextStyle(
                    fontFamily: 'CinzelDecorative',
                    fontWeight: FontWeight.w700,
                    fontSize: 30,
                    letterSpacing: 3,
                    color: Color(0xFFF1D9FF),
                    shadows: [Shadow(color: Color(0xCCB14DFF), blurRadius: 18)],
                  )),
              const SizedBox(height: 10),
              Text(widget.title.toUpperCase(),
                  style: const TextStyle(color: Color(0xFFCFA8F5), fontSize: 13, letterSpacing: 3.2)),
              const SizedBox(height: 4),
              Text(_error > 0.3 ? 'The sigil rejects you' : widget.subtitle,
                  style: TextStyle(
                      color: _error > 0.3 ? const Color(0xFFFF7AA8) : const Color(0x99E8D5FF), fontSize: 12.5)),
              Expanded(
                child: LayoutBuilder(builder: (context, box) {
                  final size = Size(box.maxWidth, box.maxHeight);
                  return Transform.translate(
                    offset: Offset(shake, 0),
                    child: GestureDetector(
                      behavior: HitTestBehavior.opaque,
                      onTapDown: (d) => _touch(d.localPosition, size),
                      child: CustomPaint(
                        size: size,
                        painter: _SigilPainter(
                          t: _t,
                          trail: _trail,
                          ripples: _ripples,
                          flare: _flare,
                          error: _error,
                          showGem: widget.showIncantation,
                          art: SigilLock.art,
                        ),
                      ),
                    ),
                  );
                }),
              ),
              if (widget.showIncantation)
                const Text('Touch the gem to speak the incantation',
                    style: TextStyle(color: Color(0x80E8D5FF), fontSize: 12, letterSpacing: 0.4)),
              SizedBox(height: media.padding.bottom + 28),
            ],
          ),
          if (widget.onClose != null)
            Positioned(
              top: media.padding.top + 4,
              left: 4,
              child: IconButton(
                icon: const Icon(Icons.close, color: Color(0xCCE8D5FF)),
                onPressed: widget.onClose,
              ),
            ),
        ],
      ),
    );
  }
}

/// Where everything sits: 8 points on the outer ring, 6 on the inner star.
class SigilGeometry {
  SigilGeometry(Size size)
      : center = Offset(size.width / 2, size.height / 2),
        r = math.min(size.width, size.height) * 0.46;
  final Offset center;
  final double r;

  /// In the painted circle the tick ring sits at 0.63 r and the empty field
  /// inside reaches 0.515 r.
  static const outerRing = 0.63;
  static const innerRing = 0.33;

  Offset node(int i) {
    if (i < 8) {
      final a = -math.pi / 2 + i * math.pi / 4;
      return center + Offset(math.cos(a), math.sin(a)) * r * outerRing;
    }
    final a = -math.pi / 2 + (i - 8) * math.pi / 3;
    return center + Offset(math.cos(a), math.sin(a)) * r * innerRing;
  }
}

const _violet = Color(0xFFB57BFF);
const _pink = Color(0xFFFF5FD2);
const _silver = Color(0xFFE9DDF5);

/// An octagon around [c] with "radius" (centre to corner) [r], flat on top.
Path _octagon(Offset c, double r) {
  final p = Path();
  for (var i = 0; i < 8; i++) {
    final a = -math.pi / 2 + math.pi / 8 + i * math.pi / 4;
    final v = c + Offset(math.cos(a), math.sin(a)) * r;
    i == 0 ? p.moveTo(v.dx, v.dy) : p.lineTo(v.dx, v.dy);
  }
  return p..close();
}

Offset _octCorner(Offset c, double r, int i) {
  final a = -math.pi / 2 + math.pi / 8 + i * math.pi / 4;
  return c + Offset(math.cos(a), math.sin(a)) * r;
}

class _SigilPainter extends CustomPainter {
  _SigilPainter({
    required this.t,
    required this.trail,
    required this.ripples,
    required this.flare,
    required this.error,
    required this.showGem,
    this.art,
  });

  final ui.Image? art;

  final double t;
  final List<int> trail;
  final List<_Ripple> ripples;
  final double flare;
  final double error;
  final bool showGem;

  static Paint _stroke(Color c, double w) => Paint()
    ..style = PaintingStyle.stroke
    ..strokeWidth = w
    ..strokeCap = StrokeCap.round
    ..strokeJoin = StrokeJoin.round
    ..color = c;

  /// Soft light added on top (additive, so overlapping glows brighten).
  static Paint _bloom(Color c, double w, double blur, {bool fill = false}) => Paint()
    ..style = fill ? PaintingStyle.fill : PaintingStyle.stroke
    ..strokeWidth = w
    ..color = c
    ..blendMode = BlendMode.plus
    ..maskFilter = MaskFilter.blur(BlurStyle.normal, blur);

  void _glowPath(Canvas canvas, Path path, Color c, double w, double glow) {
    canvas.drawPath(path, _bloom(c.withValues(alpha: 0.16 * glow), w * 7, 9));
    canvas.drawPath(path, _bloom(c.withValues(alpha: 0.22 * glow), w * 2.5, 2.5));
    canvas.drawPath(path, _stroke(Color.lerp(c, Colors.white, 0.12)!, w));
  }

  @override
  void paint(Canvas canvas, Size size) {
    final g = SigilGeometry(size);
    final c = g.center;
    final r = g.r;
    final pulse = 0.8 + 0.2 * math.sin(t * 2.0);
    final base = Color.lerp(_violet, const Color(0xFFFF4D6D), error)!;
    final glow = (pulse + flare * 1.6).clamp(0.0, 2.4);

    // Light pooled behind the seal.
    canvas.drawCircle(c, r * 1.05, _bloom(const Color(0xFF6A1FB8).withValues(alpha: 0.12 * glow), 0, 60, fill: true));

    if (art != null) {
      _paintArt(canvas, c, r, base, glow);
    } else {
      // --- Frame: two octagons with a band of runes between them.
      final outer = _octagon(c, r * 1.04);
      final outer2 = _octagon(c, r * 1.0);
      final inner = _octagon(c, r * 0.9);
      // Dark band so the runes read clearly.
      canvas.drawPath(
          Path.combine(PathOperation.difference, outer2, inner), Paint()..color = const Color(0x8C0E0518));
      _glowPath(canvas, outer, base, 1.6, glow);
      _glowPath(canvas, outer2, base, 0.8, glow * 0.6);
      _glowPath(canvas, inner, base, 1.2, glow);

      // Runes along each side, upright to the side.
      for (var side = 0; side < 8; side++) {
        final a = _octCorner(c, r * 0.95, side);
        final b = _octCorner(c, r * 0.95, (side + 1) % 8);
        final angle = math.atan2(b.dy - a.dy, b.dx - a.dx);
        for (var k = 1; k <= 4; k++) {
          final p = Offset.lerp(a, b, k / 5)!;
          canvas.save();
          canvas.translate(p.dx, p.dy);
          canvas.rotate(angle);
          final flicker = 0.75 + 0.25 * math.sin(t * 1.3 + side * 1.7 + k);
          _rune(canvas, side * 4 + k, r * 0.032, Color.lerp(base, _silver, 0.25)!.withValues(alpha: 0.95 * flicker),
              glow);
          canvas.restore();
        }
      }

      // Corner ornaments: little silver spikes like the book's metal corners.
      for (var i = 0; i < 8; i++) {
        final v = _octCorner(c, r * 1.04, i);
        final dir = (v - c) / (v - c).distance;
        final side = Offset(-dir.dy, dir.dx);
        final tip = v + dir * r * 0.075;
        final spike = Path()
          ..moveTo(tip.dx, tip.dy)
          ..lineTo(v.dx + side.dx * r * 0.028, v.dy + side.dy * r * 0.028)
          ..lineTo(v.dx - dir.dx * r * 0.03, v.dy - dir.dy * r * 0.03)
          ..lineTo(v.dx - side.dx * r * 0.028, v.dy - side.dy * r * 0.028)
          ..close();
        canvas.drawPath(spike, _bloom(base.withValues(alpha: 0.25 * glow), 6, 5));
        canvas.drawPath(
            spike,
            Paint()
              ..shader = ui.Gradient.linear(v - dir * r * 0.03, tip,
                  [const Color(0xFF6E5A86), _silver, const Color(0xFF9C86B8)], [0, 0.55, 1]));
        canvas.drawPath(spike, _stroke(const Color(0xFF2A1638), 0.7));
        canvas.drawCircle(v, r * 0.012, Paint()..color = _silver);
      }

      // --- Inner geometry.
      // Graduated ring that turns slowly.
      canvas.save();
      canvas.translate(c.dx, c.dy);
      canvas.rotate(-t * 0.05);
      final ticks = Path();
      for (var i = 0; i < 96; i++) {
        final a = i * 2 * math.pi / 96;
        final long = i % 4 == 0;
        final r1 = r * 0.665;
        final r2 = r * (long ? 0.7 : 0.685);
        ticks
          ..moveTo(math.cos(a) * r1, math.sin(a) * r1)
          ..lineTo(math.cos(a) * r2, math.sin(a) * r2);
      }
      canvas.drawPath(ticks, _stroke(base.withValues(alpha: 0.55), 0.7));
      canvas.restore();

      final rings = Path()
        ..addOval(Rect.fromCircle(center: c, radius: r * 0.78))
        ..addOval(Rect.fromCircle(center: c, radius: r * 0.65))
        ..addOval(Rect.fromCircle(center: c, radius: r * 0.5))
        ..addOval(Rect.fromCircle(center: c, radius: r * 0.22));
      _glowPath(canvas, rings, base.withValues(alpha: 0.7), 0.8, glow * 0.6);
    }

    // Octagram through the outer points, hexagram through the inner ones.
    final star = Path();
    for (var i = 0; i < 8; i++) {
      final a = g.node(i);
      final b = g.node((i + 3) % 8);
      star
        ..moveTo(a.dx, a.dy)
        ..lineTo(b.dx, b.dy);
    }
    for (final tri in [
      [8, 10, 12],
      [9, 11, 13],
    ]) {
      star.moveTo(g.node(tri[0]).dx, g.node(tri[0]).dy);
      for (final k in [tri[1], tri[2], tri[0]]) {
        star.lineTo(g.node(k).dx, g.node(k).dy);
      }
    }
    // Spokes from the centre to the outer points.
    for (var i = 0; i < 8; i++) {
      final a = c + (g.node(i) - c) * 0.27;
      final b = c + (g.node(i) - c) * 0.58;
      star
        ..moveTo(a.dx, a.dy)
        ..lineTo(b.dx, b.dy);
    }
    _glowPath(canvas, star, base.withValues(alpha: art != null ? 0.42 : 0.55), 0.75, glow * 0.55);

    // --- The traced path.
    if (trail.length > 1) {
      final path = Path()..moveTo(g.node(trail.first).dx, g.node(trail.first).dy);
      for (final i in trail.skip(1)) {
        path.lineTo(g.node(i).dx, g.node(i).dy);
      }
      canvas.drawPath(path, _bloom(_pink.withValues(alpha: 0.32), 16, 14));
      canvas.drawPath(path, _bloom(_pink.withValues(alpha: 0.45), 5, 3));
      canvas.drawPath(path, _stroke(const Color(0xFFFFE3F7), 1.8));
      // Light running along the path.
      final metrics = path.computeMetrics().toList();
      final total = metrics.fold<double>(0, (n, m) => n + m.length);
      var at = (t * 220) % (total == 0 ? 1 : total);
      for (final m in metrics) {
        if (at <= m.length) {
          final tan = m.getTangentForOffset(at);
          if (tan != null) canvas.drawCircle(tan.position, 5, _bloom(Colors.white, 0, 5, fill: true));
          break;
        }
        at -= m.length;
      }
    }

    // --- Points: gems in silver settings.
    final lit = trail.toSet();
    for (var i = 0; i < SigilLock.points; i++) {
      final p = g.node(i);
      final on = lit.contains(i);
      final nr = r * (i < 8 ? 0.066 : 0.052);
      if (on) {
        canvas.drawCircle(p, nr * 2.4, _bloom(_pink.withValues(alpha: 0.35), 0, 16, fill: true));
      } else {
        canvas.drawCircle(p, nr * 1.6, _bloom(base.withValues(alpha: 0.1 * glow), 0, 10, fill: true));
      }
      // Setting.
      canvas.drawCircle(p, nr, Paint()..color = const Color(0xFF12071C));
      canvas.drawCircle(
          p,
          nr,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = nr * 0.22
            ..shader = ui.Gradient.sweep(p, [
              const Color(0xFF6E5A86),
              _silver,
              const Color(0xFF6E5A86),
              const Color(0xFFCBB8E2),
              const Color(0xFF6E5A86),
            ], [0, 0.2, 0.5, 0.75, 1]));
      // Faceted stone.
      final gem = _octagon(p, nr * 0.58);
      canvas.drawPath(
          gem,
          Paint()
            ..shader = ui.Gradient.radial(p - Offset(nr * 0.2, nr * 0.25), nr * 0.75, on
                ? [Colors.white, const Color(0xFFFF8FE0), const Color(0xFFB0208F)]
                : [const Color(0xFFD9B8FF), const Color(0xFF7A3CD0), const Color(0xFF2A0B4D)], [0, 0.4, 1]));
      canvas.drawPath(gem, _stroke(const Color(0x80FFFFFF), 0.6));
      canvas.drawCircle(p - Offset(nr * 0.18, nr * 0.22), nr * 0.1, Paint()..color = const Color(0xCCFFFFFF));
      if (on) {
        // A four-point sparkle.
        final s = nr * (1.5 + 0.3 * math.sin(t * 6 + i));
        final sp = Paint()
          ..color = const Color(0xE6FFFFFF)
          ..strokeWidth = 1.2
          ..blendMode = BlendMode.plus
          ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 1);
        canvas.drawLine(p - Offset(s, 0), p + Offset(s, 0), sp);
        canvas.drawLine(p - Offset(0, s), p + Offset(0, s), sp);
      }
    }

    // --- Centre emblem: the four-bladed silver star and amethyst from the icon.
    if (showGem) _emblem(canvas, c, r * 0.27, glow);

    // --- Touch ripples.
    for (final rp in ripples) {
      final k = ((t - rp.start) / 0.9).clamp(0.0, 1.0);
      final rad = r * (0.07 + 0.25 * Curves.easeOut.transform(k));
      canvas.drawCircle(rp.at, rad, _bloom(_pink.withValues(alpha: (1 - k) * 0.9), 4, 5));
      canvas.drawCircle(rp.at, rad, _stroke(const Color(0xFFFFE3F7).withValues(alpha: 1 - k), 1.1));
      canvas.drawCircle(rp.at, rad * 0.6, _stroke(_violet.withValues(alpha: (1 - k) * 0.6), 0.8));
    }

    // --- Success flare.
    if (flare > 0) {
      canvas.drawPath(_octagon(c, r * (1.04 + (1 - flare) * 0.25)), _bloom(_pink.withValues(alpha: flare), 10, 18));
    }
  }

  /// The painted rune circle, faded out at its edges into the smoke, with
  /// its glowing lines breathing (and turning red on a wrong attempt).
  void _paintArt(Canvas canvas, Offset c, double r, Color base, double glow) {
    final img = art!;
    final side = r * 2.51; // the art's octagon is 0.398 of its width across
    final dst = Rect.fromCenter(center: c, width: side, height: side);
    final src = Rect.fromLTWH(0, 0, img.width.toDouble(), img.height.toDouble());
    canvas.saveLayer(dst.inflate(2), Paint());
    canvas.drawImageRect(img, src, dst, Paint()..filterQuality = FilterQuality.high);
    // The light in the carving swells with the pulse.
    canvas.drawImageRect(
        img,
        src,
        dst,
        Paint()
          ..filterQuality = FilterQuality.high
          ..blendMode = BlendMode.plus
          ..colorFilter = ColorFilter.mode(
              Color.lerp(const Color(0xFFFFFFFF), base, 0.5)!.withValues(alpha: (0.35 * (glow - 0.6)).clamp(0.0, 0.9)),
              BlendMode.modulate));
    canvas.drawRect(
        dst,
        Paint()
          ..blendMode = BlendMode.dstIn
          ..shader = ui.Gradient.radial(
              c, side * 0.5, [Colors.white, Colors.white, const Color(0x00FFFFFF)], [0, 0.7, 0.93]));
    canvas.restore();
  }

  /// The silver star with its four rings and the amethyst, as on the app icon.
  /// [u] is the length of a blade.
  void _emblem(Canvas canvas, Offset c, double u, double glow) {
    const light = Color(0xFFF1ECF4), mid = Color(0xFFA8A0B2), dark = Color(0xFF4B4454), deep = Color(0xFF1E1924);
    Offset at(double ang, double d) => c + Offset(math.cos(ang), math.sin(ang)) * d * u;
    const up = -math.pi / 2;

    // Light behind it all.
    canvas.drawCircle(c, u * 1.1, _bloom(const Color(0xFF9B4DFF).withValues(alpha: 0.28 * glow), 0, 26, fill: true));
    // Shadow so it sits on the stone.
    canvas.drawCircle(c + Offset(u * 0.04, u * 0.08), u * 0.62,
        Paint()..color = const Color(0x99000000)..maskFilter = const MaskFilter.blur(BlurStyle.normal, 10));

    // Four rings between the blades.
    for (var k = 0; k < 4; k++) {
      final rc = at(up + math.pi / 4 + k * math.pi / 2, 0.5);
      final rad = u * 0.2, w = u * 0.08;
      canvas.drawCircle(rc + Offset(w * 0.3, w * 0.5), rad, _stroke(const Color(0xAA000000), w));
      canvas.drawCircle(
          rc,
          rad,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = w
            ..shader = ui.Gradient.linear(rc - Offset(rad, rad), rc + Offset(rad, rad), [light, mid, dark, mid],
                [0, 0.35, 0.75, 1]));
      canvas.drawCircle(rc, rad - w * 0.3, _stroke(deep.withValues(alpha: 0.6), 0.8));
      canvas.drawCircle(rc, rad + w * 0.35, _stroke(light.withValues(alpha: 0.35), 0.6));
    }

    // The star: each blade has a lit and a shaded half either side of its ridge.
    final lightDir = const Offset(-0.6, -0.8);
    for (var k = 0; k < 4; k++) {
      final ang = up + k * math.pi / 2;
      final len = k.isEven ? 1.0 : 0.92;
      final tip = at(ang, len);
      for (final side in [-1.0, 1.0]) {
        final valley = at(ang + side * math.pi / 4, 0.33);
        final barbOut = at(ang + side * 0.36, 0.6);
        final barbIn = at(ang + side * 0.15, 0.5);
        final ctrl = at(ang + side * 0.42, 0.42);
        final half = Path()
          ..moveTo(tip.dx, tip.dy)
          ..quadraticBezierTo(at(ang + side * 0.1, 0.72).dx, at(ang + side * 0.1, 0.72).dy, barbIn.dx, barbIn.dy)
          ..lineTo(barbOut.dx, barbOut.dy)
          ..quadraticBezierTo(ctrl.dx, ctrl.dy, valley.dx, valley.dy)
          ..lineTo(c.dx, c.dy)
          ..close();
        // Which way this half faces decides how much light it catches.
        final normal = Offset(math.cos(ang + side * math.pi / 2), math.sin(ang + side * math.pi / 2));
        final lit = (normal.dx * lightDir.dx + normal.dy * lightDir.dy + 1) / 2;
        final near = Color.lerp(dark, light, lit)!, far = Color.lerp(deep, mid, lit)!;
        canvas.drawPath(half, Paint()..shader = ui.Gradient.linear(c, tip, [near, far, Color.lerp(far, light, 0.3)!], [0, 0.7, 1]));
        // Brushed-metal streaks.
        canvas.save();
        canvas.clipPath(half);
        final streak = Paint()
          ..color = (lit > 0.5 ? light : deep).withValues(alpha: 0.18)
          ..strokeWidth = 0.6;
        for (var j = 1; j < 9; j++) {
          final f = j / 9;
          canvas.drawLine(at(ang + side * 0.5 * f, 0.15), at(ang + side * 0.12 * f, 0.95), streak);
        }
        canvas.restore();
        canvas.drawPath(half, _stroke(deep.withValues(alpha: 0.7), 0.7));
      }
      // Bright ridge line along the blade.
      canvas.drawLine(at(ang, 0.25), tip, _stroke(light.withValues(alpha: 0.75), 0.9));
    }

    // Silver bezel and the amethyst.
    final bez = [at(up, 0.44), at(0, 0.36), at(math.pi / 2, 0.44), at(math.pi, 0.36)];
    final bezPath = Path()..addPolygon(bez, true);
    canvas.drawPath(bezPath, Paint()..shader = ui.Gradient.linear(bez[3], bez[1], [light, mid, dark], [0, 0.5, 1]));
    canvas.drawPath(bezPath, _stroke(deep, 0.8));
    final g = [at(up, 0.37), at(0, 0.3), at(math.pi / 2, 0.37), at(math.pi, 0.3)];
    final tab = [at(up, 0.14), at(0, 0.115), at(math.pi / 2, 0.14), at(math.pi, 0.115)];
    final shades = [
      [const Color(0xFFE6C8FF), const Color(0xFFB06CFF)],
      [const Color(0xFFA25CFF), const Color(0xFF6A22D6)],
      [const Color(0xFF5E19C2), const Color(0xFF34097A)],
      [const Color(0xFF7A33E0), const Color(0xFF4A0FA0)],
    ];
    for (var k = 0; k < 4; k++) {
      final a1 = g[k], a2 = g[(k + 1) % 4], t1 = tab[k], t2 = tab[(k + 1) % 4];
      final m = Offset.lerp(a1, a2, 0.5)!;
      canvas.drawPath(Path()..addPolygon([a1, m, t2, t1], true),
          Paint()..shader = ui.Gradient.linear(a1, t2, shades[k]));
      canvas.drawPath(Path()..addPolygon([m, a2, t2], true),
          Paint()..shader = ui.Gradient.linear(a2, t1, [shades[k][1], shades[(k + 1) % 4][0]]));
      canvas.drawLine(m, t2, _stroke(const Color(0x66F0DCFF), 0.6));
      canvas.drawLine(a1, t1, _stroke(const Color(0x66F0DCFF), 0.6));
    }
    final table = Path()..addPolygon(tab, true);
    canvas.drawPath(table, Paint()..shader = ui.Gradient.radial(c - Offset(u * 0.03, u * 0.05), u * 0.14,
        [const Color(0xFFF4E6FF), const Color(0xFFB77CFF), const Color(0xFF7A35E8)], [0, 0.55, 1]));
    canvas.drawPath(Path()..addPolygon(g, true), _stroke(const Color(0xFFE9D4FF), 0.9));
    // Inner fire, pulsing, and a glint.
    canvas.drawCircle(c, u * 0.26, _bloom(const Color(0xFFC08CFF).withValues(alpha: 0.35 * glow), 0, 8, fill: true));
    final glint = at(up - 0.5, 0.22);
    canvas.drawCircle(glint, u * 0.03, Paint()..color = Colors.white);
    canvas.drawCircle(glint, u * 0.04, _bloom(Colors.white.withValues(alpha: 0.7), 0, 4, fill: true));
  }

  /// A rune built from a few strokes, different for each [seed].
  void _rune(Canvas canvas, int seed, double s, Color color, double glow) {
    final rnd = math.Random(seed * 7919 + 13);
    final path = Path()
      ..moveTo(0, -s)
      ..lineTo(0, s);
    for (var k = 0; k < 2 + rnd.nextInt(2); k++) {
      final y1 = (rnd.nextDouble() * 2 - 1) * s;
      final y2 = (rnd.nextDouble() * 2 - 1) * s;
      final side = rnd.nextBool() ? 1 : -1;
      path
        ..moveTo(0, y1)
        ..lineTo(side * s * 0.75, y2);
    }
    if (rnd.nextInt(3) == 0) path.addOval(Rect.fromCircle(center: Offset(0, -s * 0.35), radius: s * 0.28));
    canvas.drawPath(path, _bloom(color.withValues(alpha: 0.25 * glow), 3, 3));
    canvas.drawPath(path, _stroke(color, 1.1));
  }

  @override
  bool shouldRepaint(_SigilPainter old) => true;
}

/// Purple-pink smoke, drifting wisps and floating embers behind the seal.
class _SmokePainter extends CustomPainter {
  _SmokePainter(this.t, this.flare);
  final double t;
  final double flare;

  @override
  void paint(Canvas canvas, Size size) {
    final c = size.center(Offset.zero);
    canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..shader = ui.Gradient.radial(c, size.longestSide * 0.75,
              [const Color(0xFF241033), const Color(0xFF0E0616), const Color(0xFF040206)], [0, 0.55, 1]));
    final rnd = math.Random(4);
    // Soft clouds.
    for (var i = 0; i < 10; i++) {
      final speed = 0.05 + rnd.nextDouble() * 0.08;
      final phase = rnd.nextDouble() * math.pi * 2;
      final x = size.width * (0.05 + 0.9 * rnd.nextDouble()) + math.sin(t * speed * 3 + phase) * 45;
      final y = size.height * (0.1 + 0.8 * rnd.nextDouble()) + math.cos(t * speed * 2 + phase) * 35;
      final rad = size.width * (0.22 + rnd.nextDouble() * 0.3);
      final color = i % 3 == 0 ? const Color(0xFFE040C8) : const Color(0xFF8A2BE2);
      canvas.drawOval(
          Rect.fromCenter(center: Offset(x, y), width: rad * 1.7, height: rad),
          Paint()
            ..color = color.withValues(alpha: (0.15 + 0.07 * math.sin(t * 0.7 + phase)) * (1 + flare))
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 60));
    }
    // Wisps: curling ribbons of smoke rising from the bottom.
    for (var i = 0; i < 6; i++) {
      final x0 = size.width * (0.08 + 0.17 * i) + math.sin(t * 0.2 + i) * 20;
      final path = Path()..moveTo(x0, size.height * 1.02);
      for (var k = 1; k <= 6; k++) {
        final y = size.height * (1.02 - k * 0.16);
        final x = x0 + math.sin(k * 1.1 + t * 0.35 + i * 2.1) * size.width * 0.09;
        path.lineTo(x, y);
      }
      canvas.drawPath(
          path,
          Paint()
            ..style = PaintingStyle.stroke
            ..strokeWidth = 18 + i * 3
            ..color = (i.isEven ? const Color(0xFFB04DFF) : const Color(0xFFFF5FD2)).withValues(alpha: 0.07)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 16));
    }
    // Embers.
    for (var i = 0; i < 34; i++) {
      final x0 = rnd.nextDouble() * size.width;
      final speed = 8 + rnd.nextDouble() * 16;
      final y = size.height - ((t * speed + rnd.nextDouble() * size.height) % (size.height * 1.1));
      final x = x0 + math.sin(t * 0.8 + i) * 10;
      final tw = 0.5 + 0.5 * math.sin(t * 3 + i * 1.3);
      final rad = 0.8 + rnd.nextDouble() * 1.6;
      canvas.drawCircle(
          Offset(x, y),
          rad * 2.5,
          Paint()
            ..color = const Color(0xFFFF8FE6).withValues(alpha: 0.25 * tw)
            ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 3));
      canvas.drawCircle(Offset(x, y), rad * 0.6, Paint()..color = Colors.white.withValues(alpha: 0.7 * tw));
    }
    // Vignette.
    canvas.drawRect(
        Offset.zero & size,
        Paint()
          ..shader = ui.Gradient.radial(c, size.longestSide * 0.62,
              [const Color(0x00000000), const Color(0x00000000), const Color(0xB3000000)], [0, 0.6, 1]));
  }

  @override
  bool shouldRepaint(_SmokePainter old) => true;
}

class _IncantationDialog extends StatelessWidget {
  const _IncantationDialog({required this.controller});
  final TextEditingController controller;

  @override
  Widget build(BuildContext context) {
    return Dialog(
      backgroundColor: const Color(0xF0160A22),
      shape: RoundedRectangleBorder(
        borderRadius: BorderRadius.circular(22),
        side: const BorderSide(color: Color(0x80B57BFF)),
      ),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(22, 22, 22, 14),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          children: [
            const Text('Speak the Incantation',
                style: TextStyle(
                  fontFamily: 'CinzelDecorative',
                  fontWeight: FontWeight.w700,
                  fontSize: 19,
                  color: Color(0xFFF1D9FF),
                  shadows: [Shadow(color: Color(0xCCB14DFF), blurRadius: 14)],
                )),
            const SizedBox(height: 16),
            TextField(
              controller: controller,
              autofocus: true,
              obscureText: true,
              textAlign: TextAlign.center,
              style: const TextStyle(color: Colors.white, fontSize: 18, letterSpacing: 3),
              cursorColor: _pink,
              decoration: InputDecoration(
                hintText: '· · · · · · · ·',
                hintStyle: const TextStyle(color: Color(0x66E8D5FF)),
                filled: true,
                fillColor: const Color(0x33000000),
                enabledBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: Color(0x66B57BFF))),
                focusedBorder: OutlineInputBorder(
                    borderRadius: BorderRadius.circular(14), borderSide: const BorderSide(color: _pink, width: 1.5)),
              ),
              onSubmitted: (v) => Navigator.pop(context, v),
            ),
            const SizedBox(height: 10),
            Row(
              mainAxisAlignment: MainAxisAlignment.end,
              children: [
                TextButton(
                    onPressed: () => Navigator.pop(context),
                    child: const Text('Cancel', style: TextStyle(color: Color(0x99E8D5FF)))),
                FilledButton(
                  style: FilledButton.styleFrom(backgroundColor: const Color(0xFF8A3CF0), foregroundColor: Colors.white),
                  onPressed: () => Navigator.pop(context, controller.text),
                  child: const Text('Speak'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }
}

/// (Public so previews can show the prompt.)
Widget incantationPreview() => _IncantationDialog(controller: TextEditingController(text: 'Lusc'));
