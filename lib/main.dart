// ============================================================================
//  NEONDRIVE: MIDNIGHT RUN
//  A first-person pseudo-3D arcade cockpit racer for Flutter (landscape).
//
//  Single-file build:  lib/main.dart
//  Dependencies:       flutter (material / services / scheduler), dart:math,
//                      dart:typed_data and audioplayers (^6.1.0)
//
//  Highlights
//   * Pseudo-3D "OutRun" style highway rendered in a CustomPainter
//   * Synthwave skyline, sun, stars, streetlights, billboards, neon gantries
//   * Oncoming + same-direction traffic with glowing head / tail lights
//   * Detailed first-person cockpit: wheel, RPM, digital speed, boost gauge,
//     live rear-view mirror (approaching traffic + police)
//   * 3 modes: Endless Highway, Time Attack (4 stages), Police Escape
//   * Near-miss combos (x2 / x3 / x5), drifting, nitro boost, hull damage
//   * Garage with 3 cars and 4 upgrade tracks (in-memory profile)
//   * 100% synthesized audio: PCM WAV bytes generated in code (no assets)
//
//  Controls (touch):  left steering pad  |  right GAS / BRAKE-DRIFT / NITRO
//  Controls (keys):   arrows or A/D steer, W/Up gas, S/Down/Shift brake+drift,
//                     Space nitro, Esc / P pause
// ============================================================================

import 'dart:async';
import 'dart:math' as math;
import 'dart:typed_data';

import 'package:audioplayers/audioplayers.dart';
import 'package:flutter/material.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/services.dart';

// ---------------------------------------------------------------------------
// ENTRY POINT
// ---------------------------------------------------------------------------

Future<void> main() async {
  WidgetsFlutterBinding.ensureInitialized();
  await SystemChrome.setPreferredOrientations(<DeviceOrientation>[
    DeviceOrientation.landscapeLeft,
    DeviceOrientation.landscapeRight,
  ]);
  await SystemChrome.setEnabledSystemUIMode(SystemUiMode.immersiveSticky);
  runApp(const NeonDriveApp());
}

class NeonDriveApp extends StatelessWidget {
  const NeonDriveApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'NeonDrive: Midnight Run',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        brightness: Brightness.dark,
        scaffoldBackgroundColor: Neon.bg,
        colorScheme: const ColorScheme.dark(
          primary: Neon.cyan,
          secondary: Neon.magenta,
          surface: Neon.panel,
        ),
        useMaterial3: true,
      ),
      home: const AppShell(),
    );
  }
}

// ---------------------------------------------------------------------------
// PALETTE + SMALL MATH / DRAWING HELPERS
// ---------------------------------------------------------------------------

class Neon {
  static const Color bg = Color(0xFF06030F);
  static const Color panel = Color(0xFF130A28);
  static const Color panel2 = Color(0xFF1D0F3A);
  static const Color cyan = Color(0xFF00E5FF);
  static const Color magenta = Color(0xFFFF2BD6);
  static const Color violet = Color(0xFF9D4DFF);
  static const Color yellow = Color(0xFFFFE600);
  static const Color orange = Color(0xFFFF8A00);
  static const Color red = Color(0xFFFF1744);
  static const Color blue = Color(0xFF2979FF);
  static const Color green = Color(0xFF39FF88);
  static const Color gold = Color(0xFFFFC400);
  static const Color white = Color(0xFFEFF6FF);
}

Color withA(Color c, double opacity) {
  final double o = opacity < 0 ? 0 : (opacity > 1 ? 1 : opacity);
  return c.withAlpha((o * 255).round());
}

double cl(double v, double lo, double hi) => v < lo ? lo : (v > hi ? hi : v);
double lerpD(double a, double b, double t) => a + (b - a) * t;
double easeIn(double a, double b, double p) => a + (b - a) * p * p;
double easeInOut(double a, double b, double p) =>
    a + (b - a) * ((-math.cos(p * math.pi) / 2) + 0.5);

/// Wraps a distance on a looping track into the range [-len/2, len/2].
double wrapSigned(double d, double len) {
  double r = d % len;
  if (r > len / 2) r -= len;
  return r;
}

String fmtInt(int v) {
  final String s = v.abs().toString();
  final StringBuffer b = StringBuffer();
  for (int i = 0; i < s.length; i++) {
    if (i > 0 && (s.length - i) % 3 == 0) b.write(',');
    b.write(s[i]);
  }
  return v < 0 ? '-$b' : b.toString();
}

String fmtTime(double seconds) {
  final double s = seconds < 0 ? 0 : seconds;
  final int m = s ~/ 60;
  final double r = s - m * 60;
  final String rs = r.toStringAsFixed(1).padLeft(4, '0');
  return '${m.toString().padLeft(2, '0')}:$rs';
}

/// Draws (cached-free) text. Handy for painters.
void drawText(
  Canvas canvas,
  String text,
  Offset pos,
  TextStyle style, {
  TextAlign align = TextAlign.center,
  double maxWidth = 400,
}) {
  final TextPainter tp = TextPainter(
    text: TextSpan(text: text, style: style),
    textAlign: align,
    textDirection: TextDirection.ltr,
  )..layout(maxWidth: maxWidth);
  double dx = pos.dx;
  if (align == TextAlign.center) dx -= tp.width / 2;
  if (align == TextAlign.right) dx -= tp.width;
  tp.paint(canvas, Offset(dx, pos.dy - tp.height / 2));
}

/// Concentric-circle glow (cheap alternative to blur filters).
void drawGlow(Canvas canvas, Offset c, double r, Color color, double intensity) {
  if (r < 0.5 || intensity <= 0) return;
  final Paint p = Paint();
  for (int i = 4; i >= 1; i--) {
    final double f = i / 4.0;
    p.color = withA(color, intensity * 0.20 * (1.05 - f));
    canvas.drawCircle(c, r * f, p);
  }
  p.color = withA(Colors.white, intensity * 0.55);
  canvas.drawCircle(c, r * 0.16, p);
}

// ---------------------------------------------------------------------------
// GAME DATA MODELS
// ---------------------------------------------------------------------------

enum GameMode { endless, timeAttack, policeEscape }

class ModeInfo {
  final String title;
  final String subtitle;
  final String description;
  final IconData icon;
  final Color color;
  const ModeInfo(this.title, this.subtitle, this.description, this.icon, this.color);
}

ModeInfo modeInfo(GameMode m) {
  switch (m) {
    case GameMode.endless:
      return const ModeInfo(
        'ENDLESS HIGHWAY',
        'Survive. Weave. Cash in.',
        'Dodge two-way traffic and chain high-speed NEAR MISS combos (x2 / x3 / x5) for massive cash. Hull gone = run over.',
        Icons.all_inclusive,
        Neon.cyan,
      );
    case GameMode.timeAttack:
      return const ModeInfo(
        'TIME ATTACK',
        '4 stages. Beat the clock.',
        'Blast through glowing checkpoints across 4 stages. Every gate adds time. Crashes cost seconds.',
        Icons.timer,
        Neon.yellow,
      );
    case GameMode.policeEscape:
      return const ModeInfo(
        'POLICE ESCAPE',
        'Do not get boxed in.',
        'Flashing interceptors try to pincer and block you. Survive 100 seconds and shake the heat.',
        Icons.local_police,
        Neon.red,
      );
  }
}

enum Upgrade { topSpeed, acceleration, handling, nitro }

extension UpgradeInfo on Upgrade {
  String get label {
    switch (this) {
      case Upgrade.topSpeed:
        return 'TOP SPEED';
      case Upgrade.acceleration:
        return 'ACCELERATION';
      case Upgrade.handling:
        return 'HANDLING';
      case Upgrade.nitro:
        return 'NITRO CAPACITY';
    }
  }

  String get blurb {
    switch (this) {
      case Upgrade.topSpeed:
        return '+4.5% max km/h per level';
      case Upgrade.acceleration:
        return '+10% thrust per level';
      case Upgrade.handling:
        return '+8% grip & steering per level';
      case Upgrade.nitro:
        return '+0.7s boost tank per level';
    }
  }

  IconData get icon {
    switch (this) {
      case Upgrade.topSpeed:
        return Icons.speed;
      case Upgrade.acceleration:
        return Icons.trending_up;
      case Upgrade.handling:
        return Icons.sync_alt;
      case Upgrade.nitro:
        return Icons.bolt;
    }
  }
}

const List<int> kUpgradeCosts = <int>[1000, 2000, 3500, 5500, 8000];
const int kMaxUpgradeLevel = 5;

class CarSpec {
  final String id;
  final String name;
  final String tagline;
  final int price;
  final double baseTopKmh;
  final double baseAccel;
  final double baseHandling;
  final double baseNitro;
  final Color accent;
  final Color accent2;
  final Color dash;
  final int style;
  const CarSpec({
    required this.id,
    required this.name,
    required this.tagline,
    required this.price,
    required this.baseTopKmh,
    required this.baseAccel,
    required this.baseHandling,
    required this.baseNitro,
    required this.accent,
    required this.accent2,
    required this.dash,
    required this.style,
  });
}

const List<CarSpec> kCars = <CarSpec>[
  CarSpec(
    id: 'apex',
    name: 'APEX GT',
    tagline: 'Balanced grand tourer. Cyan cockpit.',
    price: 0,
    baseTopKmh: 220,
    baseAccel: 0.92,
    baseHandling: 1.00,
    baseNitro: 4.0,
    accent: Color(0xFF00E5FF),
    accent2: Color(0xFF2979FF),
    dash: Color(0xFF0A1830),
    style: 0,
  ),
  CarSpec(
    id: 'viper',
    name: 'VIPER TWIN-TURBO',
    tagline: 'Brutal thrust, twitchy tail. Crimson cockpit.',
    price: 12000,
    baseTopKmh: 250,
    baseAccel: 1.14,
    baseHandling: 0.92,
    baseNitro: 4.6,
    accent: Color(0xFFFF1744),
    accent2: Color(0xFFFF8A00),
    dash: Color(0xFF2A0A12),
    style: 1,
  ),
  CarSpec(
    id: 'phantom',
    name: 'CYBER PHANTOM V12',
    tagline: 'Hypercar royalty. Gold & violet cockpit.',
    price: 30000,
    baseTopKmh: 285,
    baseAccel: 1.30,
    baseHandling: 1.12,
    baseNitro: 5.6,
    accent: Color(0xFFFFC400),
    accent2: Color(0xFF9D4DFF),
    dash: Color(0xFF1C0C33),
    style: 2,
  ),
];

CarSpec carById(String id) =>
    kCars.firstWhere((CarSpec c) => c.id == id, orElse: () => kCars.first);

/// Final (upgrade-adjusted) stats used by the physics engine.
class CarStats {
  final double topKmh;
  final double accel;
  final double handling;
  final double nitroCap;
  const CarStats(this.topKmh, this.accel, this.handling, this.nitroCap);
}

class RunResult {
  final GameMode mode;
  final String title;
  final String subtitle;
  final bool victory;
  final int cash;
  final double km;
  final int nearMisses;
  final int bestCombo;
  final double topKmh;
  final double seconds;
  const RunResult({
    required this.mode,
    required this.title,
    required this.subtitle,
    required this.victory,
    required this.cash,
    required this.km,
    required this.nearMisses,
    required this.bestCombo,
    required this.topKmh,
    required this.seconds,
  });
}

/// In-memory player profile: wallet, garage, upgrades, records.
class Profile extends ChangeNotifier {
  int cash = 2500;
  String selectedId = 'apex';
  bool soundOn = true;
  int runs = 0;
  int totalNearMisses = 0;
  double totalKm = 0;
  final Set<String> owned = <String>{'apex'};
  final Map<String, List<int>> _levels = <String, List<int>>{
    'apex': <int>[0, 0, 0, 0],
    'viper': <int>[0, 0, 0, 0],
    'phantom': <int>[0, 0, 0, 0],
  };
  final Map<GameMode, int> best = <GameMode, int>{
    GameMode.endless: 0,
    GameMode.timeAttack: 0,
    GameMode.policeEscape: 0,
  };

  CarSpec get selected => carById(selectedId);

  bool owns(String id) => owned.contains(id);

  int level(String id, Upgrade u) => _levels[id]![u.index];

  CarStats statsFor(CarSpec c) {
    final int t = level(c.id, Upgrade.topSpeed);
    final int a = level(c.id, Upgrade.acceleration);
    final int h = level(c.id, Upgrade.handling);
    final int n = level(c.id, Upgrade.nitro);
    return CarStats(
      c.baseTopKmh * (1 + 0.045 * t),
      c.baseAccel * (1 + 0.10 * a),
      c.baseHandling * (1 + 0.08 * h),
      c.baseNitro + 0.7 * n,
    );
  }

  bool buyCar(CarSpec c) {
    if (owns(c.id) || cash < c.price) return false;
    cash -= c.price;
    owned.add(c.id);
    selectedId = c.id;
    notifyListeners();
    return true;
  }

  void selectCar(CarSpec c) {
    if (!owns(c.id)) return;
    selectedId = c.id;
    notifyListeners();
  }

  int upgradeCost(String id, Upgrade u) {
    final int l = level(id, u);
    if (l >= kMaxUpgradeLevel) return 0;
    return kUpgradeCosts[l];
  }

  bool buyUpgrade(CarSpec c, Upgrade u) {
    if (!owns(c.id)) return false;
    final int l = level(c.id, u);
    if (l >= kMaxUpgradeLevel) return false;
    final int cost = kUpgradeCosts[l];
    if (cash < cost) return false;
    cash -= cost;
    _levels[c.id]![u.index] = l + 1;
    notifyListeners();
    return true;
  }

  void toggleSound() {
    soundOn = !soundOn;
    notifyListeners();
  }

  void recordRun(RunResult r) {
    cash += r.cash;
    runs += 1;
    totalNearMisses += r.nearMisses;
    totalKm += r.km;
    if (r.cash > (best[r.mode] ?? 0)) best[r.mode] = r.cash;
    notifyListeners();
  }
}

// ---------------------------------------------------------------------------
// ARCADE AUDIO  -  fully synthesized PCM WAV generator + audioplayers playback
// ---------------------------------------------------------------------------

class ArcadeAudio {
  static const int sampleRate = 22050;

  bool enabled = true;
  bool _ready = false;
  final math.Random _rng = math.Random(1337);
  final Stopwatch _clock = Stopwatch()..start();

  late final Uint8List engineWav;
  late final Uint8List nitroWav;
  late final Uint8List screechWav;
  late final Uint8List chimeWav;
  late final Uint8List checkpointWav;
  late final Uint8List sirenWav;
  late final Uint8List crashWav;
  late final Uint8List bumpWav;

  AudioPlayer? _engine;
  AudioPlayer? _nitro;
  AudioPlayer? _screech;
  AudioPlayer? _chime;
  AudioPlayer? _checkpoint;
  AudioPlayer? _siren;
  AudioPlayer? _crash;
  AudioPlayer? _bump;

  bool _engineOn = false;
  bool _screechOn = false;
  bool _sirenOn = false;
  double _lastRate = 0;
  double _lastEngineVol = 0;
  double _lastSirenVol = 0;
  int _lastEngineMs = 0;
  int _lastSirenMs = 0;

  // ----- lifecycle ---------------------------------------------------------

  bool _prepared = false;

  /// Synthesizes every sound effect into PCM WAV bytes (synchronous).
  void prepare() {
    if (_prepared) return;
    _prepared = true;
    engineWav = _synthEngine();
    nitroWav = _synthNitro();
    screechWav = _synthScreech();
    chimeWav = _synthChime();
    checkpointWav = _synthCheckpoint();
    sirenWav = _synthSiren();
    crashWav = _synthCrash();
    bumpWav = _synthBump();
  }

  Future<void> init() async {
    if (_ready) return;
    _ready = true;
    prepare();
    try {
      await AudioPlayer.global.setAudioContext(
        AudioContext(
          android: const AudioContextAndroid(
            audioFocus: AndroidAudioFocus.none,
          ),
          iOS: AudioContextIOS(
            category: AVAudioSessionCategory.ambient,
          ),
        ),
      );
    } catch (_) {}
    try {
      _engine = AudioPlayer();
      _nitro = AudioPlayer();
      _screech = AudioPlayer();
      _chime = AudioPlayer();
      _checkpoint = AudioPlayer();
      _siren = AudioPlayer();
      _crash = AudioPlayer();
      _bump = AudioPlayer();
      await _engine!.setReleaseMode(ReleaseMode.loop);
      await _screech!.setReleaseMode(ReleaseMode.loop);
      await _siren!.setReleaseMode(ReleaseMode.loop);
      await _nitro!.setReleaseMode(ReleaseMode.stop);
      await _chime!.setReleaseMode(ReleaseMode.stop);
      await _checkpoint!.setReleaseMode(ReleaseMode.stop);
      await _crash!.setReleaseMode(ReleaseMode.stop);
      await _bump!.setReleaseMode(ReleaseMode.stop);
    } catch (_) {}
  }

  Future<void> dispose() async {
    stopAll();
    final List<AudioPlayer?> all = <AudioPlayer?>[
      _engine, _nitro, _screech, _chime, _checkpoint, _siren, _crash, _bump,
    ];
    for (final AudioPlayer? p in all) {
      try {
        await p?.dispose();
      } catch (_) {}
    }
  }

  void stopAll() {
    _engineOn = false;
    _screechOn = false;
    _sirenOn = false;
    _safe(() => _engine?.stop());
    _safe(() => _screech?.stop());
    _safe(() => _siren?.stop());
    _safe(() => _nitro?.stop());
  }

  void _safe(Future<void>? Function() f) {
    try {
      final Future<void>? r = f();
      if (r != null) {
        unawaited(r.catchError((Object _) {}));
      }
    } catch (_) {}
  }

  // ----- runtime controls --------------------------------------------------

  /// Continuous engine hum. Call every frame; internally rate-limited.
  void updateEngine({
    required double speedPct,
    required bool throttle,
    required bool boosting,
    double revBoost = 0,
  }) {
    if (!enabled || _engine == null) return;
    final int now = _clock.elapsedMilliseconds;
    if (now - _lastEngineMs < 90) return;
    _lastEngineMs = now;
    final double rate = cl(0.62 + speedPct * 1.05 + revBoost + (boosting ? 0.18 : 0), 0.5, 2.4);
    final double vol = cl(0.22 + (throttle ? 0.18 : 0.0) + speedPct * 0.12 + (boosting ? 0.1 : 0), 0, 0.6);
    if (!_engineOn) {
      _engineOn = true;
      _safe(() => _engine!.setVolume(vol));
      _safe(() => _engine!.play(BytesSource(engineWav)));
      _safe(() => _engine!.setPlaybackRate(rate));
      _lastRate = rate;
      _lastEngineVol = vol;
      return;
    }
    if ((rate - _lastRate).abs() > 0.025) {
      _lastRate = rate;
      _safe(() => _engine!.setPlaybackRate(rate));
    }
    if ((vol - _lastEngineVol).abs() > 0.03) {
      _lastEngineVol = vol;
      _safe(() => _engine!.setVolume(vol));
    }
  }

  void stopEngine() {
    if (_engineOn) {
      _engineOn = false;
      _safe(() => _engine?.stop());
    }
  }

  void setScreech(bool on, double intensity) {
    if (!enabled || _screech == null) {
      return;
    }
    if (on && !_screechOn) {
      _screechOn = true;
      _safe(() => _screech!.setVolume(cl(0.15 + intensity * 0.35, 0, 0.6)));
      _safe(() => _screech!.play(BytesSource(screechWav)));
    } else if (!on && _screechOn) {
      _screechOn = false;
      _safe(() => _screech!.stop());
    }
  }

  void setSiren(bool on, double volume) {
    if (!enabled || _siren == null) return;
    if (on) {
      final int now = _clock.elapsedMilliseconds;
      final double v = cl(volume, 0.05, 0.55);
      if (!_sirenOn) {
        _sirenOn = true;
        _lastSirenVol = v;
        _safe(() => _siren!.setVolume(v));
        _safe(() => _siren!.play(BytesSource(sirenWav)));
      } else if (now - _lastSirenMs > 200 && (v - _lastSirenVol).abs() > 0.03) {
        _lastSirenMs = now;
        _lastSirenVol = v;
        _safe(() => _siren!.setVolume(v));
      }
    } else if (_sirenOn) {
      _sirenOn = false;
      _safe(() => _siren!.stop());
    }
  }

  Future<void> _playOnce(AudioPlayer? p, Uint8List bytes, double vol) async {
    if (!enabled || p == null) return;
    try {
      await p.stop();
      await p.setVolume(cl(vol, 0, 1));
      await p.play(BytesSource(bytes));
    } catch (_) {}
  }

  void playNitro() {
    if (_prepared) unawaited(_playOnce(_nitro, nitroWav, 0.6));
  }

  void playNearMiss() {
    if (_prepared) unawaited(_playOnce(_chime, chimeWav, 0.55));
  }

  void playCheckpoint() {
    if (_prepared) unawaited(_playOnce(_checkpoint, checkpointWav, 0.7));
  }

  void playCrash() {
    if (_prepared) unawaited(_playOnce(_crash, crashWav, 0.95));
  }

  void playBump() {
    if (_prepared) unawaited(_playOnce(_bump, bumpWav, 0.7));
  }

  // ----- WAV container -----------------------------------------------------

  static Uint8List buildWav(List<double> samples) {
    final int n = samples.length;
    final int dataSize = n * 2;
    final Uint8List bytes = Uint8List(44 + dataSize);
    final ByteData bd = ByteData.view(bytes.buffer);
    void writeStr(int off, String s) {
      for (int i = 0; i < s.length; i++) {
        bytes[off + i] = s.codeUnitAt(i);
      }
    }

    writeStr(0, 'RIFF');
    bd.setUint32(4, 36 + dataSize, Endian.little);
    writeStr(8, 'WAVE');
    writeStr(12, 'fmt ');
    bd.setUint32(16, 16, Endian.little);
    bd.setUint16(20, 1, Endian.little); // PCM
    bd.setUint16(22, 1, Endian.little); // mono
    bd.setUint32(24, sampleRate, Endian.little);
    bd.setUint32(28, sampleRate * 2, Endian.little);
    bd.setUint16(32, 2, Endian.little);
    bd.setUint16(34, 16, Endian.little);
    writeStr(36, 'data');
    bd.setUint32(40, dataSize, Endian.little);
    for (int i = 0; i < n; i++) {
      final double v = samples[i] < -1 ? -1 : (samples[i] > 1 ? 1 : samples[i]);
      bd.setInt16(44 + i * 2, (v * 32767).round(), Endian.little);
    }
    return bytes;
  }

  double _noise() => _rng.nextDouble() * 2 - 1;

  // ----- synthesis ---------------------------------------------------------

  /// Seamless 0.5s engine loop: stacked harmonics + saw growl + 30 Hz pulse.
  Uint8List _synthEngine() {
    const int n = sampleRate ~/ 2;
    final List<double> s = List<double>.filled(n, 0);
    for (int i = 0; i < n; i++) {
      final double t = i / sampleRate;
      final double ph = 2 * math.pi * t;
      double v = 0.50 * math.sin(ph * 60) +
          0.28 * math.sin(ph * 120 + 0.6) +
          0.18 * math.sin(ph * 180 + 1.3) +
          0.12 * math.sin(ph * 240);
      v *= 0.75 + 0.25 * math.sin(ph * 30);
      final double saw = ((t * 60) % 1.0) * 2 - 1;
      v += 0.16 * saw;
      v += _noise() * 0.035;
      s[i] = v * 0.55;
    }
    return buildWav(s);
  }

  /// 0.9s nitro whoosh: filtered noise sweep + rising tone.
  Uint8List _synthNitro() {
    const double dur = 0.9;
    final int n = (sampleRate * dur).round();
    final List<double> s = List<double>.filled(n, 0);
    double lp = 0;
    double phase = 0;
    for (int i = 0; i < n; i++) {
      final double t = i / sampleRate;
      final double p = t / dur;
      final double env = math.min(1.0, t / 0.08) * math.pow(1 - p, 1.5).toDouble();
      final double cutoff = 0.04 + 0.5 * math.sin(math.pi * p);
      lp += cutoff * (_noise() - lp);
      phase += 2 * math.pi * (220 + 1500 * p * p) / sampleRate;
      s[i] = (lp * 2.4 + 0.22 * math.sin(phase) + 0.1 * math.sin(phase * 0.5)) * env * 0.8;
    }
    return buildWav(s);
  }

  /// 0.6s seamless tyre screech loop.
  Uint8List _synthScreech() {
    const int n = (sampleRate * 6) ~/ 10;
    final List<double> s = List<double>.filled(n, 0);
    double lp = 0;
    for (int i = 0; i < n; i++) {
      final double t = i / sampleRate;
      final double nz = _noise();
      lp += 0.18 * (nz - lp);
      final double hp = nz - lp;
      final double tone = 0.22 * math.sin(2 * math.pi * 1800 * t + 3 * math.sin(2 * math.pi * 10 * t)) +
          0.14 * math.sin(2 * math.pi * 2400 * t + 2 * math.sin(2 * math.pi * 20 * t));
      s[i] = (hp * 0.38 + tone) * 0.8;
    }
    return buildWav(s);
  }

  double _bell(double t, double t0, double f, double decay) {
    if (t < t0) return 0;
    final double u = t - t0;
    final double env = math.exp(-decay * u) * math.min(1.0, u / 0.004);
    return env * (math.sin(2 * math.pi * f * u) + 0.3 * math.sin(2 * math.pi * f * 2 * u));
  }

  /// Near-miss chime: three quick rising bell notes.
  Uint8List _synthChime() {
    const double dur = 0.7;
    final int n = (sampleRate * dur).round();
    final List<double> s = List<double>.filled(n, 0);
    for (int i = 0; i < n; i++) {
      final double t = i / sampleRate;
      s[i] = 0.30 * (_bell(t, 0.0, 1318.5, 7) + _bell(t, 0.08, 1975.5, 7) + _bell(t, 0.16, 2637.0, 6));
    }
    return buildWav(s);
  }

  /// Checkpoint arpeggio C5-E5-G5-C6.
  Uint8List _synthCheckpoint() {
    const double dur = 1.0;
    final int n = (sampleRate * dur).round();
    final List<double> s = List<double>.filled(n, 0);
    for (int i = 0; i < n; i++) {
      final double t = i / sampleRate;
      s[i] = 0.26 *
          (_bell(t, 0.00, 523.25, 4) +
              _bell(t, 0.10, 659.25, 4) +
              _bell(t, 0.20, 783.99, 4) +
              _bell(t, 0.30, 1046.5, 3));
    }
    return buildWav(s);
  }

  /// 1.6s seamless two-tone wail (phase-continuous frequency sweep).
  Uint8List _synthSiren() {
    const double dur = 1.6;
    final int n = (sampleRate * dur).round();
    final List<double> s = List<double>.filled(n, 0);
    for (int i = 0; i < n; i++) {
      final double t = i / sampleRate;
      final double phi = 2 * math.pi * 900 * t - 300 * dur * math.cos(2 * math.pi * t / dur);
      final double v = math.sin(phi) + 0.32 * math.sin(phi * 2) + 0.12 * math.sin(phi * 3);
      s[i] = v * 0.34;
    }
    return buildWav(s);
  }

  /// 1.1s crash: noise burst + sub thump + crunchy transients.
  Uint8List _synthCrash() {
    const double dur = 1.1;
    final int n = (sampleRate * dur).round();
    final List<double> s = List<double>.filled(n, 0);
    double lp = 0;
    double phase = 0;
    for (int i = 0; i < n; i++) {
      final double t = i / sampleRate;
      final double p = t / dur;
      lp += (0.55 * math.exp(-3.2 * t) + 0.03) * (_noise() - lp);
      phase += 2 * math.pi * (90 - 55 * p) / sampleRate;
      double crunch = 0;
      if ((i % 1700) < 160) crunch = _noise() * math.exp(-9 * t) * 0.8;
      final double v = lp * 3.2 * math.exp(-3.4 * t) + 0.8 * math.sin(phase) * math.exp(-5.5 * t) + crunch;
      s[i] = v * 0.9;
    }
    return buildWav(s);
  }

  /// Short metallic bump used for police rams / scrapes.
  Uint8List _synthBump() {
    const double dur = 0.35;
    final int n = (sampleRate * dur).round();
    final List<double> s = List<double>.filled(n, 0);
    double lp = 0;
    double phase = 0;
    for (int i = 0; i < n; i++) {
      final double t = i / sampleRate;
      lp += 0.3 * (_noise() - lp);
      phase += 2 * math.pi * (140 - 80 * (t / dur)) / sampleRate;
      s[i] = (lp * 1.6 + 0.7 * math.sin(phase)) * math.exp(-11 * t) * 0.8;
    }
    return buildWav(s);
  }
}

// ---------------------------------------------------------------------------
// TRACK  -  segment based pseudo-3D highway (curves + hills + roadside decor)
// ---------------------------------------------------------------------------

const Color kFogColor = Color(0xFF3A0B5A);

Color fogMix(Color c, double fog) => Color.lerp(kFogColor, c, cl(fog, 0, 1))!;

class Seg {
  final int index;
  final double z1;
  final double z2;
  final double y1;
  final double y2;
  final double curve;
  final int band;
  int deco = 0; // 0 none, 1 streetlights, 2 billboard L, 3 billboard R, 4 gantry
  Color decoColor = Neon.cyan;
  final List<TrafficCar> cars = <TrafficCar>[];

  // projection cache (rewritten each frame by the scene painter)
  double sx1 = 0, sy1 = 0, sw1 = 0, sc1 = 0;
  double sx2 = 0, sy2 = 0, sw2 = 0, sc2 = 0;
  double clip = 0;
  double fog = 1;
  bool proj = false;

  Seg({
    required this.index,
    required this.z1,
    required this.z2,
    required this.y1,
    required this.y2,
    required this.curve,
    required this.band,
  });
}

class Track {
  static const double segLen = 200;
  static const double roadW = 2000; // half width in world units
  final List<Seg> segs = <Seg>[];
  late final double length;
  final math.Random _r = math.Random(99);

  Track() {
    _build();
    _decorate();
    length = segs.length * segLen;
  }

  int get count => segs.length;

  int indexAt(double z) {
    final double len = segs.length * segLen;
    double zz = z % len;
    if (zz < 0) zz += len;
    return (zz / segLen).floor() % segs.length;
  }

  Seg segAt(double z) => segs[indexAt(z)];

  double _lastY() => segs.isEmpty ? 0 : segs.last.y2;

  void _addSegment(double curve, double y) {
    final int i = segs.length;
    segs.add(Seg(
      index: i,
      z1: i * segLen,
      z2: (i + 1) * segLen,
      y1: _lastY(),
      y2: y,
      curve: curve,
      band: (i ~/ 3) % 2,
    ));
  }

  void _road(int enter, int hold, int leave, double curve, double hill) {
    final double startY = _lastY();
    final double endY = startY + hill * segLen;
    final int total = enter + hold + leave;
    for (int n = 0; n < enter; n++) {
      _addSegment(easeIn(0, curve, n / enter), easeInOut(startY, endY, n / total));
    }
    for (int n = 0; n < hold; n++) {
      _addSegment(curve, easeInOut(startY, endY, (enter + n) / total));
    }
    for (int n = 0; n < leave; n++) {
      _addSegment(
        easeInOut(curve, 0, n / leave),
        easeInOut(startY, endY, (enter + hold + n) / total),
      );
    }
  }

  void _s(int n) => _road(n ~/ 3, n - 2 * (n ~/ 3), n ~/ 3, 0, 0);
  void _c(int n, double c) => _road(n ~/ 3, n - 2 * (n ~/ 3), n ~/ 3, c, 0);
  void _h(int n, double h) => _road(n ~/ 3, n - 2 * (n ~/ 3), n ~/ 3, 0, h);
  void _ch(int n, double c, double h) =>
      _road(n ~/ 3, n - 2 * (n ~/ 3), n ~/ 3, c, h);

  void _build() {
    _s(40);
    _c(90, 2.2);
    _h(90, 14);
    _c(80, -3.0);
    _ch(120, 3.5, -10);
    _s(60);
    _h(100, 24);
    _c(100, -4.2);
    _ch(110, 2.8, 16);
    _s(50);
    _c(70, 4.5);
    _c(70, -4.5);
    _h(120, -26);
    _ch(100, -2.5, 20);
    _s(60);
    _h(90, -14);
    _c(120, 3.2);
    _h(100, 20);
    _ch(110, -3.8, -18);
    _s(80);
    _c(90, 4.2);
    _ch(100, -2.2, 12);
    _h(120, -30);
    _c(100, -3.4);
    _h(100, 12);
    _s(60);
    final double rest = _lastY();
    if (rest.abs() > 1) {
      _road(50, 50, 50, 0, -rest / segLen);
    }
    _s(30);
    // make sure the loop closes at height 0
    final Seg last = segs.last;
    if (last.y2.abs() > 0.01) {
      _addSegment(0, 0);
    }
  }

  void _decorate() {
    const List<Color> palette = <Color>[
      Neon.cyan, Neon.magenta, Neon.yellow, Neon.violet, Neon.green, Neon.orange,
    ];
    for (final Seg s in segs) {
      final int i = s.index;
      if (i % 10 == 0) {
        s.deco = 1;
      } else if (i % 83 == 41) {
        s.deco = 2;
      } else if (i % 127 == 77) {
        s.deco = 3;
      } else if (i % 211 == 150) {
        s.deco = 4;
      }
      s.decoColor = palette[_r.nextInt(palette.length)];
    }
  }
}

// ---------------------------------------------------------------------------
// TRAFFIC / POLICE ENTITY
// ---------------------------------------------------------------------------

const List<Color> kTrafficColors = <Color>[
  Color(0xFF7C4DFF),
  Color(0xFF00BFA5),
  Color(0xFFFF4081),
  Color(0xFFFFAB00),
  Color(0xFF448AFF),
  Color(0xFFB2FF59),
  Color(0xFFE040FB),
  Color(0xFFFF6E40),
  Color(0xFFCFD8DC),
];

class TrafficCar {
  double z;
  double offset;
  double speed;
  double cruise;
  double targetOffset;
  double width;
  double height;
  int kind; // 0 sedan, 1 sports, 2 truck, 3 police
  Color color;
  bool oncoming;
  bool police;
  bool speeder;
  int role; // police role: 0 chaser, 1 blocker, 2 pincer
  double side; // pincer side +1 / -1
  int segIndex = -1;
  bool armed = false;
  double blockedTime = 0;
  double bumpCooldown = 0;
  double flashPhase = 0;

  TrafficCar({
    this.z = 0,
    this.offset = 0.25,
    this.speed = 0,
    this.cruise = 0,
    this.targetOffset = 0.25,
    this.width = 620,
    this.height = 420,
    this.kind = 0,
    this.color = Neon.violet,
    this.oncoming = false,
    this.police = false,
    this.speeder = false,
    this.role = 0,
    this.side = 1,
  });
}

// ---------------------------------------------------------------------------
// PROCEDURAL CAR SPRITE (used for traffic, police, garage preview, mirror)
// ---------------------------------------------------------------------------

void paintCarSprite(
  Canvas canvas, {
  required double cx,
  required double bottom,
  required double w,
  required double h,
  required Color color,
  required bool front,
  required int kind,
  required double fog,
  double flash = 0,
  double lights = 1.0,
  bool beams = false,
}) {
  if (w < 1.2 || h < 1.2) return;
  final Paint p = Paint();
  final bool police = kind == 3;
  final Color body = police ? fogMix(const Color(0xFF151822), fog) : fogMix(color, fog);
  final Color bodyDark = police
      ? fogMix(const Color(0xFF0B0D14), fog)
      : fogMix(Color.lerp(color, Colors.black, 0.55)!, fog);
  final double lf = (0.35 + 0.65 * cl(fog, 0, 1)) * lights;

  // headlight beams on the asphalt (oncoming traffic / police facing us)
  if (front && beams && w > 14) {
    final Path beam = Path()
      ..moveTo(cx - w * 0.40, bottom - h * 0.30)
      ..lineTo(cx - w * 1.15, bottom + h * 1.05)
      ..lineTo(cx + w * 1.15, bottom + h * 1.05)
      ..lineTo(cx + w * 0.40, bottom - h * 0.30)
      ..close();
    p.color = withA(const Color(0xFFD8F4FF), 0.07 * lf);
    canvas.drawPath(beam, p);
  }

  // shadow + underglow
  p.color = withA(Colors.black, 0.5);
  canvas.drawOval(
    Rect.fromCenter(center: Offset(cx, bottom), width: w * 1.08, height: h * 0.13),
    p,
  );
  final Color glowC = police ? (flash > 0.5 ? Neon.red : Neon.blue) : color;
  p.color = withA(glowC, 0.30 * lf);
  canvas.drawOval(
    Rect.fromCenter(center: Offset(cx, bottom - h * 0.02), width: w * 1.15, height: h * 0.17),
    p,
  );

  // wheels
  p.color = fogMix(const Color(0xFF05050A), fog);
  final double ww = w * 0.17;
  final double wh = h * 0.26;
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(cx - w * 0.49, bottom - wh, ww, wh),
      Radius.circular(ww * 0.25),
    ),
    p,
  );
  canvas.drawRRect(
    RRect.fromRectAndRadius(
      Rect.fromLTWH(cx + w * 0.49 - ww, bottom - wh, ww, wh),
      Radius.circular(ww * 0.25),
    ),
    p,
  );

  if (kind == 2) {
    // ---- truck / van: tall box ---------------------------------------
    final Rect box = Rect.fromLTRB(cx - w * 0.48, bottom - h * 0.98, cx + w * 0.48, bottom - h * 0.16);
    if (!front) {
      p.color = fogMix(Color.lerp(color, Colors.white, 0.15)!, fog);
      canvas.drawRRect(RRect.fromRectAndRadius(box, Radius.circular(w * 0.04)), p);
      p.color = withA(Colors.black, 0.25);
      canvas.drawRect(Rect.fromLTWH(cx - w * 0.01, box.top + h * 0.04, w * 0.02, box.height - h * 0.08), p);
      p.color = withA(Neon.cyan, 0.65 * lf);
      canvas.drawRect(Rect.fromLTWH(box.left + w * 0.06, box.top + h * 0.12, box.width - w * 0.12, h * 0.035), p);
    } else {
      p.color = body;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTRB(cx - w * 0.48, bottom - h * 0.70, cx + w * 0.48, bottom - h * 0.14),
          Radius.circular(w * 0.06),
        ),
        p,
      );
      p.color = fogMix(const Color(0xFF0A0A1C), fog);
      canvas.drawRect(
        Rect.fromLTRB(cx - w * 0.38, bottom - h * 0.66, cx + w * 0.38, bottom - h * 0.42),
        p,
      );
      p.color = bodyDark;
      canvas.drawRect(
        Rect.fromLTRB(cx - w * 0.44, bottom - h * 0.98, cx + w * 0.44, bottom - h * 0.70),
        p,
      );
    }
  } else {
    // ---- cars: body + cabin ------------------------------------------
    final double roof = kind == 1 ? 0.84 : (police ? 0.95 : 1.0);
    final Path cabin = Path()
      ..moveTo(cx - w * 0.43, bottom - h * 0.58)
      ..lineTo(cx - w * 0.30, bottom - h * roof)
      ..lineTo(cx + w * 0.30, bottom - h * roof)
      ..lineTo(cx + w * 0.43, bottom - h * 0.58)
      ..close();
    p.color = bodyDark;
    canvas.drawPath(cabin, p);
    final Path glass = Path()
      ..moveTo(cx - w * 0.37, bottom - h * 0.60)
      ..lineTo(cx - w * 0.26, bottom - h * (roof - 0.05))
      ..lineTo(cx + w * 0.26, bottom - h * (roof - 0.05))
      ..lineTo(cx + w * 0.37, bottom - h * 0.60)
      ..close();
    p.color = fogMix(const Color(0xFF080A1A), fog);
    canvas.drawPath(glass, p);
    p.color = withA(Colors.white, 0.08 * fog);
    final Path shine = Path()
      ..moveTo(cx - w * 0.30, bottom - h * 0.60)
      ..lineTo(cx - w * 0.22, bottom - h * (roof - 0.05))
      ..lineTo(cx - w * 0.12, bottom - h * (roof - 0.05))
      ..lineTo(cx - w * 0.20, bottom - h * 0.60)
      ..close();
    canvas.drawPath(shine, p);

    final RRect lower = RRect.fromRectAndRadius(
      Rect.fromLTRB(cx - w * 0.5, bottom - h * 0.62, cx + w * 0.5, bottom - h * 0.12),
      Radius.circular(h * 0.09),
    );
    p.color = body;
    canvas.drawRRect(lower, p);
    // body highlight line
    p.color = withA(Colors.white, 0.14 * fog);
    canvas.drawRect(
      Rect.fromLTWH(cx - w * 0.46, bottom - h * 0.585, w * 0.92, h * 0.025),
      p,
    );
    if (police) {
      p.color = fogMix(Colors.white, fog);
      canvas.drawRect(Rect.fromLTWH(cx - w * 0.5, bottom - h * 0.40, w, h * 0.07), p);
    }
  }

  // ---- lights --------------------------------------------------------
  final double ly = bottom - h * 0.42;
  if (front) {
    // headlights + grille
    p.color = fogMix(const Color(0xFF08080F), fog);
    canvas.drawRect(Rect.fromCenter(center: Offset(cx, ly + h * 0.02), width: w * 0.30, height: h * 0.09), p);
    for (int s = -1; s <= 1; s += 2) {
      final double hx = cx + s * w * 0.34;
      p.color = withA(const Color(0xFFF2FFFF), 0.95 * lf);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(hx, ly), width: w * 0.22, height: h * 0.10),
          Radius.circular(h * 0.04),
        ),
        p,
      );
      drawGlow(canvas, Offset(hx, ly), math.max(h * 0.55, 6), const Color(0xFFBFF3FF), 0.8 * lf);
    }
  } else {
    // taillights: two clusters + connecting light bar
    p.color = withA(const Color(0xFFFF1744), 0.95 * lf);
    for (int s = -1; s <= 1; s += 2) {
      final double tx = cx + s * w * 0.33;
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromCenter(center: Offset(tx, ly), width: w * 0.24, height: h * 0.10),
          Radius.circular(h * 0.03),
        ),
        p,
      );
      drawGlow(canvas, Offset(tx, ly), math.max(h * 0.5, 6), const Color(0xFFFF1744), 0.85 * lf);
    }
    p.color = withA(const Color(0xFFFF5252), 0.55 * lf);
    canvas.drawRect(Rect.fromCenter(center: Offset(cx, ly), width: w * 0.44, height: h * 0.03), p);
  }
  // plate
  p.color = fogMix(const Color(0xFFE9E3B5), fog);
  canvas.drawRect(Rect.fromCenter(center: Offset(cx, bottom - h * 0.24), width: w * 0.20, height: h * 0.055), p);

  // ---- police light bar -------------------------------------------------
  if (police) {
    final double barY = bottom - h * 0.97;
    final bool a = flash > 0.5;
    final double ia = a ? 1.0 : 0.15;
    final double ib = a ? 0.15 : 1.0;
    p.color = withA(Neon.red, ia);
    canvas.drawRect(Rect.fromLTWH(cx - w * 0.28, barY - h * 0.06, w * 0.26, h * 0.075), p);
    p.color = withA(Neon.blue, ib);
    canvas.drawRect(Rect.fromLTWH(cx + w * 0.02, barY - h * 0.06, w * 0.26, h * 0.075), p);
    drawGlow(canvas, Offset(cx - w * 0.15, barY), math.max(h * 1.3, 8), Neon.red, ia * 0.9);
    drawGlow(canvas, Offset(cx + w * 0.15, barY), math.max(h * 1.3, 8), Neon.blue, ib * 0.9);
  }
}

// ---------------------------------------------------------------------------
// GAME ENGINE  -  physics, traffic, police AI, scoring, game modes
// ---------------------------------------------------------------------------

const double kKmhToUnits = 50.0;
const double kRefTrafficSpeed = 11000.0;
const double kPlayerWidth = 560.0;

class Popup {
  String text;
  Color color;
  double life;
  final double maxLife;
  final double size;
  Popup(this.text, this.color, this.life, this.size) : maxLife = life;
}

class GameEngine extends ChangeNotifier {
  GameEngine({
    required this.mode,
    required this.car,
    required this.stats,
    required this.audio,
    int seed = 7,
  }) : rng = math.Random(seed) {
    _init();
  }

  // ---- configuration ----------------------------------------------------
  final GameMode mode;
  final CarSpec car;
  final CarStats stats;
  final ArcadeAudio audio;
  final math.Random rng;
  final Track track = Track();
  final List<TrafficCar> cars = <TrafficCar>[];
  final List<Popup> popups = <Popup>[];
  final ValueNotifier<int> hudTick = ValueNotifier<int>(0);
  int _hudCounter = 0;

  late final double maxBase;

  static const List<double> stageEnds = <double>[380000, 780000, 1200000, 1640000];
  static const List<double> stageTimes = <double>[52, 50, 52, 54];
  static const double escapeTotal = 100;

  // ---- input ------------------------------------------------------------
  double padSteer = 0; // from the touch steering pad (-1..1)
  bool padGas = false;
  bool padBrake = false;
  bool padNitro = false;
  double steerAxis = 0;
  bool gasHeld = false;
  bool brakeHeld = false;
  bool nitroHeld = false;

  // ---- player state -----------------------------------------------------
  double position = 0; // wrapped track z
  double distance = 0; // unwrapped
  double speed = 0;
  double playerX = 0.25;
  double steerVis = 0;
  double lean = 0;
  double roll = 0;
  double wheelAngle = 0;
  double rpm = 0.2;
  int gear = 1;
  double boostP = 0.05;
  double nitro = 0;
  bool nitroActive = false;
  bool drifting = false;
  bool offroad = false;
  double skid = 0;
  double hull = 100;
  double bust = 0;
  bool boxedIn = false;

  // ---- timers / effects -------------------------------------------------
  double clock = 0;
  double elapsed = 0;
  double countdown = 3.4;
  double crashTimer = 0;
  double invuln = 0;
  double shake = 0;
  double shakeX = 0;
  double shakeY = 0;
  double redFlash = 0;
  double cyanFlash = 0;
  double nitroFx = 0;
  double bgScroll = 0;
  double crashSpin = 0;
  bool paused = false;
  bool finished = false;
  double postTimer = 0;
  bool resultsReady = false;
  RunResult? result;

  // ---- scoring ----------------------------------------------------------
  double cash = 0;
  int nearMisses = 0;
  int streak = 0;
  int bestStreak = 0;
  double comboTimer = 0;
  double topKmhReached = 0;
  String comboLabel = '';

  // ---- mode state -------------------------------------------------------
  double timeLeft = 0;
  int stageIndex = 0;
  double nextCheckpointDist = stageEnds[0];
  int cpSeg = -1;
  double policeSpawnTimer = 5;
  int policeSerial = 0;
  double nearestPolice = 99999;
  int goFlag = 0;

  // ---- derived ----------------------------------------------------------
  double get kmh => speed / kKmhToUnits;
  double get speedPct => cl(speed / maxBase, 0, 1.5);
  double get nitroFrac => cl(nitro / stats.nitroCap, 0, 1);
  int get policeCount => cars.where((TrafficCar c) => c.police).length;
  int get multiplier {
    if (streak >= 6) return 5;
    if (streak >= 4) return 3;
    if (streak >= 2) return 2;
    return 1;
  }

  double get escapeLeft => math.max(0, escapeTotal - elapsed);
  double get stageProgress {
    final double start = stageIndex == 0 ? 0 : stageEnds[stageIndex - 1];
    return cl((distance - start) / (stageEnds[stageIndex] - start), 0, 1);
  }

  // =========================================================================
  // INITIALISATION
  // =========================================================================

  void _init() {
    maxBase = stats.topKmh * kKmhToUnits;
    nitro = stats.nitroCap * 0.55;
    position = 0;
    playerX = 0.25;
    timeLeft = stageTimes[0];
    final int traffic = mode == GameMode.policeEscape ? 17 : 21;
    for (int i = 0; i < traffic; i++) {
      final TrafficCar c = TrafficCar();
      _place(c, initial: true);
      cars.add(c);
    }
    for (final TrafficCar c in cars) {
      _syncSeg(c);
    }
  }

  void _syncSeg(TrafficCar c) {
    final int si = track.indexAt(c.z);
    if (si != c.segIndex) {
      if (c.segIndex >= 0) track.segs[c.segIndex].cars.remove(c);
      track.segs[si].cars.add(c);
      c.segIndex = si;
    }
  }

  void _place(TrafficCar c, {required bool initial}) {
    final double len = track.length;
    for (int attempt = 0; attempt < 8; attempt++) {
      bool onc = rng.nextDouble() < (mode == GameMode.endless ? 0.42 : 0.36);
      final bool speeder = !initial &&
          speed > maxBase * 0.45 &&
          rng.nextDouble() < 0.16;
      if (speeder) onc = false;
      final List<double> lanes = onc ? <double>[-0.75, -0.25] : <double>[0.25, 0.75];
      final double lane = lanes[rng.nextInt(2)];
      double rel;
      if (speeder) {
        rel = -(6500 + rng.nextDouble() * 1500);
      } else if (initial) {
        rel = 3500 + rng.nextDouble() * 30000;
      } else {
        rel = 31000 + rng.nextDouble() * 5000;
      }
      final double z = ((position + rel) % len + len) % len;
      bool clear = true;
      for (final TrafficCar o in cars) {
        if (identical(o, c) || o.police) continue;
        if ((o.offset - lane).abs() < 0.2 && wrapSigned(o.z - z, len).abs() < 2600) {
          clear = false;
          break;
        }
      }
      if (!clear && attempt < 7) continue;
      final double r = rng.nextDouble();
      c.kind = r < 0.18 ? 2 : (r < 0.45 ? 1 : 0);
      if (c.kind == 2) {
        c.width = 780;
        c.height = 680;
        c.color = const Color(0xFFB0BEC5);
      } else if (c.kind == 1) {
        c.width = 640;
        c.height = 330;
        c.color = kTrafficColors[rng.nextInt(kTrafficColors.length)];
      } else {
        c.width = 620;
        c.height = 410;
        c.color = kTrafficColors[rng.nextInt(kTrafficColors.length)];
      }
      c.police = false;
      c.speeder = speeder;
      c.oncoming = onc;
      c.z = z;
      c.offset = lane;
      c.targetOffset = lane;
      final double kindMul = c.kind == 2 ? 0.8 : 1.0;
      if (onc) {
        c.cruise = -kRefTrafficSpeed * (0.38 + 0.22 * rng.nextDouble()) * kindMul;
      } else if (speeder) {
        c.cruise = math.max(speed * 1.12 + 1200, maxBase * 0.8);
      } else if (lane < 0.5) {
        c.cruise = kRefTrafficSpeed * (0.52 + 0.14 * rng.nextDouble()) * kindMul;
      } else {
        c.cruise = kRefTrafficSpeed * (0.32 + 0.14 * rng.nextDouble()) * kindMul;
      }
      c.speed = c.cruise;
      c.armed = rel > 450;
      c.blockedTime = 0;
      _syncSeg(c);
      return;
    }
  }

  void _spawnPolice() {
    final TrafficCar c = TrafficCar(
      kind: 3,
      police: true,
      width: 640,
      height: 390,
      color: Colors.white,
    );
    c.role = policeSerial % 3;
    c.side = rng.nextBool() ? 1 : -1;
    policeSerial++;
    c.z = ((position - 7500 - rng.nextDouble() * 1500) % track.length + track.length) % track.length;
    c.offset = rng.nextBool() ? 0.25 : 0.75;
    c.targetOffset = c.offset;
    c.speed = speed;
    c.oncoming = false;
    c.flashPhase = rng.nextDouble();
    cars.add(c);
    _syncSeg(c);
    _popup('INTERCEPTOR INBOUND', Neon.red, size: 20, life: 1.8);
  }

  // =========================================================================
  // INPUT
  // =========================================================================

  void _readInput() {
    final Set<LogicalKeyboardKey> k = HardwareKeyboard.instance.logicalKeysPressed;
    double keySteer = 0;
    if (k.contains(LogicalKeyboardKey.arrowLeft) || k.contains(LogicalKeyboardKey.keyA)) keySteer -= 1;
    if (k.contains(LogicalKeyboardKey.arrowRight) || k.contains(LogicalKeyboardKey.keyD)) keySteer += 1;
    steerAxis = keySteer != 0 ? keySteer : padSteer;
    gasHeld = padGas || k.contains(LogicalKeyboardKey.arrowUp) || k.contains(LogicalKeyboardKey.keyW);
    brakeHeld = padBrake ||
        k.contains(LogicalKeyboardKey.arrowDown) ||
        k.contains(LogicalKeyboardKey.keyS) ||
        k.contains(LogicalKeyboardKey.shiftLeft) ||
        k.contains(LogicalKeyboardKey.shiftRight);
    nitroHeld = padNitro || k.contains(LogicalKeyboardKey.space);
  }

  void setPaused(bool v) {
    paused = v;
    if (v) {
      audio.stopAll();
    }
    notifyListeners();
  }

  // =========================================================================
  // MAIN UPDATE
  // =========================================================================

  void update(double rawDt) {
    if (paused) return;
    final double dt = rawDt <= 0 ? 0.0 : math.min(rawDt, 0.033);
    if (dt == 0) return;
    clock += dt;
    _readInput();
    _updatePopups(dt);

    if (finished) {
      _updateFinished(dt);
      notifyListeners();
      return;
    }

    if (countdown > 0) {
      countdown -= dt;
      goFlag = countdown > 2.4 ? 3 : (countdown > 1.4 ? 2 : (countdown > 0.4 ? 1 : 0));
      _updateRpm(dt);
      _updateEffects(dt);
      audio.updateEngine(
        speedPct: 0,
        throttle: gasHeld,
        boosting: false,
        revBoost: gasHeld ? 0.45 : 0,
      );
      if (countdown <= 0) {
        _popup('GO!', Neon.green, size: 46, life: 1.0);
      }
      _tickHud();
      notifyListeners();
      return;
    }

    elapsed += dt;
    _updatePlayer(dt);
    _updateTraffic(dt);
    _checkCollisions(dt);
    _updateMode(dt);
    _updateEffects(dt);
    _updateAudio(dt);
    _tickHud();
    notifyListeners();
  }

  void _tickHud() {
    _hudCounter++;
    if (_hudCounter % 3 == 0) hudTick.value = hudTick.value + 1;
  }

  void _updateFinished(double dt) {
    postTimer += dt;
    speed = math.max(0, speed - maxBase * 0.35 * dt);
    position = (position + speed * dt) % track.length;
    distance += speed * dt;
    final Seg seg = track.segAt(position);
    bgScroll += seg.curve * speedPct * dt * 0.05;
    steerVis *= 0.95;
    wheelAngle = steerVis * 1.9;
    _updateRpm(dt);
    _moveTrafficOnly(dt);
    _updateEffects(dt);
    if (postTimer > 1.7 && !resultsReady) {
      resultsReady = true;
      _tickHud();
    }
    _tickHud();
  }

  void _moveTrafficOnly(double dt) {
    for (final TrafficCar c in cars) {
      c.z = ((c.z + c.speed * dt) % track.length + track.length) % track.length;
      _syncSeg(c);
    }
  }

  // =========================================================================
  // PLAYER PHYSICS
  // =========================================================================

  void _updatePlayer(double dt) {
    final Seg seg = track.segAt(position);
    final bool control = crashTimer < 0.7;
    final double pct = cl(speed / maxBase, 0, 1.5);

    // steering smoothing (wheel feel)
    final double steerCmd = control ? steerAxis : 0;
    steerVis += (steerCmd - steerVis) * math.min(1.0, dt * 9);
    wheelAngle = steerVis * 1.9;

    // drift: hold brake while turning at speed
    drifting = control &&
        brakeHeld &&
        steerVis.abs() > 0.25 &&
        pct > 0.35 &&
        !offroad;

    // nitro
    final bool wasActive = nitroActive;
    nitroActive = nitroHeld && nitro > 0.05 && control && speed > maxBase * 0.12;
    if (nitroActive) {
      nitro = math.max(0, nitro - dt);
      if (!wasActive) {
        audio.playNitro();
        _popup('NITRO!', Neon.blue, size: 28, life: 0.9);
      }
    } else if (nitro < stats.nitroCap) {
      nitro = math.min(stats.nitroCap, nitro + dt * (drifting ? 0.9 : 0.10));
    }

    // longitudinal
    final double accel = maxBase / 5.2 * stats.accel;
    final double maxCur = maxBase * (nitroActive ? 1.32 : 1.0);
    if (nitroActive) {
      speed += accel * 2.5 * dt;
    } else if (gasHeld && control) {
      if (speed < maxBase) speed += accel * dt * (1 - 0.55 * pct);
    } else {
      speed -= maxBase * 0.12 * dt;
    }
    if (brakeHeld) {
      speed -= maxBase * (drifting ? 0.16 : 0.85) * dt;
    }
    if (speed > maxCur) speed -= maxBase * 0.45 * dt;

    // lateral
    final double dxBase = dt * 2.0 * math.min(pct, 1.0);
    final double steerGain = stats.handling * (drifting ? 1.55 : 1.0) * 1.1;
    playerX += steerVis * dxBase * steerGain;
    final double centrifugal = 0.26 / stats.handling * (drifting ? 0.35 : 1.0);
    playerX -= dxBase * math.min(pct, 1.0) * seg.curve * centrifugal;
    if (drifting) speed -= maxBase * 0.05 * dt;

    // off-road / wall
    offroad = playerX.abs() > 1.08;
    if (offroad) {
      if (speed > maxBase * 0.30) speed -= maxBase * 0.95 * dt;
      shake = math.max(shake, 0.35 * math.min(pct, 1.0));
    }
    if (playerX.abs() > 1.65) {
      playerX = playerX.isNegative ? -1.65 : 1.65;
      if (speed > maxBase * 0.2) {
        speed -= maxBase * 1.6 * dt;
        shake = math.max(shake, 0.6);
        redFlash = math.max(redFlash, 0.25);
        hull -= 4 * dt;
        if (hull <= 0) {
          hull = 0;
          _finish('WRECKED', 'You scraped yourself to scrap.', false);
          return;
        }
      }
    }
    if (speed < 0) speed = 0;

    // crash recovery state
    if (crashTimer > 0) {
      crashTimer -= dt;
      crashSpin = math.sin(crashTimer * 17) * 0.16 * cl(crashTimer / 1.3, 0, 1);
    } else {
      crashSpin = 0;
    }
    if (invuln > 0) invuln -= dt;

    // advance
    position = (position + speed * dt) % track.length;
    distance += speed * dt;
    cash += speed * dt / 400.0 * (mode == GameMode.policeEscape ? 1.2 : 1.0);
    if (kmh > topKmhReached) topKmhReached = kmh;

    // visuals
    final double leanTarget = steerVis * 0.55 * math.min(pct, 1.0) - seg.curve * 0.09 * math.min(pct, 1.0);
    lean += (leanTarget - lean) * math.min(1.0, dt * 5);
    roll = lean * 0.035 + crashSpin + (drifting ? steerVis * 0.02 : 0);
    bgScroll += seg.curve * math.min(pct, 1.2) * dt * 0.05 + (drifting ? steerVis * dt * 0.02 : 0);

    // skid intensity for audio / smoke
    final bool hardCorner = seg.curve.abs() > 3.0 && pct > 0.85 && gasHeld;
    skid = drifting ? 1.0 : (hardCorner ? 0.55 : (crashTimer > 0.6 ? 0.8 : 0.0));

    // combo timer
    if (comboTimer > 0) {
      comboTimer -= dt;
      if (comboTimer <= 0) {
        streak = 0;
        comboLabel = '';
      }
    }

    _updateRpm(dt);
  }

  void _updateRpm(double dt) {
    final double pct = cl(speed / maxBase, 0, 1.35);
    const List<double> gearTop = <double>[0.17, 0.32, 0.48, 0.64, 0.82, 1.4];
    int gr = 0;
    while (gr < 5 && pct > gearTop[gr]) {
      gr++;
    }
    final double low = gr == 0 ? 0.0 : gearTop[gr - 1];
    final double frac = cl((pct - low) / (gearTop[gr] - low), 0, 1);
    double target = 0.24 + 0.66 * frac;
    if (gasHeld) target += 0.05;
    if (nitroActive) target += 0.05;
    if (speed < 50 && gasHeld) target = 0.55 + 0.1 * math.sin(clock * 40);
    rpm += (target - rpm) * math.min(1.0, dt * 10);
    gear = gr + 1;
    final double boostTarget = nitroActive ? 1.0 : (gasHeld ? 0.22 + 0.5 * rpm : 0.05);
    boostP += (boostTarget - boostP) * math.min(1.0, dt * 4);
  }

  // =========================================================================
  // TRAFFIC + POLICE AI
  // =========================================================================

  void _updateTraffic(double dt) {
    final double len = track.length;
    final List<TrafficCar> recycle = <TrafficCar>[];
    nearestPolice = 99999;
    for (final TrafficCar c in cars) {
      if (c.bumpCooldown > 0) c.bumpCooldown -= dt;
      if (c.police) {
        _updatePolice(c, dt);
      } else {
        _updateCivilian(c, dt);
      }
      c.z = ((c.z + c.speed * dt) % len + len) % len;
      _syncSeg(c);

      final double rel = wrapSigned(c.z - position, len);
      if (!c.police) {
        // arm near-miss judging for cars approaching from the front
        if (rel > 450) c.armed = true;
        final bool behindAndSlower = rel < -3500 && c.speed < speed + 500;
        if (behindAndSlower || rel < -12000 || rel > 38000) {
          recycle.add(c);
        }
      }
    }
    for (final TrafficCar c in recycle) {
      _place(c, initial: false);
    }

    // maintain police population
    if (mode == GameMode.policeEscape) {
      policeSpawnTimer -= dt;
      final int target = math.min(5, 2 + (elapsed ~/ 22));
      if (policeSpawnTimer <= 0 && policeCount < target) {
        _spawnPolice();
        policeSpawnTimer = 5.5;
      }
    }
  }

  void _updateCivilian(TrafficCar c, double dt) {
    final double len = track.length;
    double target = c.cruise;
    // follow the vehicle in front (same lane + same direction)
    for (final TrafficCar b in cars) {
      if (identical(b, c) || b.police || b.oncoming != c.oncoming) continue;
      if ((b.offset - c.offset).abs() > 0.3) continue;
      final double d = wrapSigned(b.z - c.z, len);
      if (!c.oncoming) {
        if (d > 0 && d < 2600 && c.cruise > b.speed) target = math.min(target, b.speed * 0.98);
      } else {
        if (d < 0 && d > -2600 && c.cruise < b.speed) target = math.max(target, b.speed * 0.98);
      }
    }
    // do not rear-end the player; speeders swap lanes to overtake
    if (!c.oncoming) {
      final double ahead = wrapSigned(position - c.z, len);
      if (ahead > 0 && ahead < 2000 && (c.offset - playerX).abs() < 0.42) {
        if (c.speed > speed) target = math.min(target, speed * 0.985);
        c.blockedTime += dt;
        if (c.blockedTime > 1.2) {
          c.targetOffset = playerX > 0.5 ? 0.25 : 0.75;
          c.blockedTime = 0;
        }
      } else {
        c.blockedTime = math.max(0, c.blockedTime - dt);
      }
    }
    c.speed += (target - c.speed) * math.min(1.0, dt * 2.0);
    final double dx = c.targetOffset - c.offset;
    c.offset += cl(dx, -dt * 0.5, dt * 0.5);
  }

  void _updatePolice(TrafficCar c, double dt) {
    final double len = track.length;
    final double rel = wrapSigned(c.z - position, len);
    final double heat = 1 + elapsed / 45.0;
    double desiredRel;
    double desiredOffset;
    switch (c.role) {
      case 0: // chaser: sit on your bumper
        desiredRel = -800;
        desiredOffset = playerX;
        break;
      case 1: // blocker: get ahead, then brake-check
        desiredRel = rel < 2400 ? 3800 : 1300;
        desiredOffset = playerX * 0.85;
        break;
      default: // pincer: run alongside and squeeze
        desiredRel = 0;
        desiredOffset = playerX + c.side * (rel.abs() < 700 ? 0.24 : 0.55);
        break;
    }
    c.blockedTime += dt;
    final bool surge = (c.blockedTime % 9.0) > 6.4;
    final double cap = maxBase * (1.10 + 0.03 * heat) * (surge ? 1.22 : 1.0);
    double want = speed + cl((desiredRel - rel) * 1.1, -5000, 6500);
    want = cl(want, speed * 0.55, cap);
    c.speed += (want - c.speed) * math.min(1.0, dt * 3.0);
    c.offset += cl(desiredOffset - c.offset, -dt * 0.55 * heat, dt * 0.55 * heat);
    c.offset = cl(c.offset, -0.9, 0.95);
    c.flashPhase = (c.flashPhase + dt * 3.2) % 1.0;
    // teleport stragglers back into the fight
    if (rel < -13000 || rel > 15000) {
      c.z = ((position - 7000) % len + len) % len;
      c.speed = speed;
      c.blockedTime = 0;
    }
    if (rel.abs() < nearestPolice) nearestPolice = rel.abs();
  }

  // =========================================================================
  // COLLISIONS, NEAR MISSES, CRASHES
  // =========================================================================

  void _checkCollisions(double dt) {
    final double len = track.length;
    // police containment bookkeeping
    bool left = false, right = false, front = false, back = false;
    int near = 0;
    for (final TrafficCar c in cars) {
      final double rel = wrapSigned(c.z - position, len);
      final double dxo = c.offset - playerX;
      final double dxn = dxo.abs();
      final double hitX = (c.width + kPlayerWidth) / 2 / Track.roadW;

      if (c.police) {
        if (rel.abs() < 900 && dxn < 0.9) {
          near++;
          if (dxo < -0.2) left = true;
          if (dxo > 0.2) right = true;
        }
        if (rel > 800 && rel < 2800 && dxn < 0.6) front = true;
        if (rel < -300 && rel > -1900 && dxn < 0.6) back = true;
      }

      // near-miss judging when a car crosses the front plane
      if (!c.police && c.armed && rel <= 450) {
        c.armed = false;
        if (rel > -2500 && dxn >= hitX && dxn < hitX + 0.30 && speedPct > 0.3 && crashTimer <= 0) {
          _nearMiss(c);
        }
      }

      // contact
      final bool inZone = rel < 450 && rel > -260;
      if (inZone && dxn < hitX && invuln <= 0 && crashTimer <= 0) {
        if (c.police && rel <= 0) {
          _bump(c, dxo);
        } else {
          _crash(c, dxo);
          if (finished) return;
        }
      }
    }

    if (mode == GameMode.policeEscape) {
      boxedIn = (front && back) || (left && right) || (front && (left || right));
      double rate = 0;
      if (near > 0) rate += 5.5 * near;
      if (boxedIn) rate += 20;
      if (speed < maxBase * 0.4 && near > 0) rate += 8;
      if (rate > 0) {
        bust += rate * dt;
      } else {
        bust = math.max(0, bust - 9 * dt);
      }
      if (bust >= 100) {
        bust = 100;
        _finish('BUSTED', 'The interceptors boxed you in.', false);
      }
    }
  }

  void _nearMiss(TrafficCar c) {
    streak++;
    comboTimer = 3.8;
    if (streak > bestStreak) bestStreak = streak;
    nearMisses++;
    final int m = multiplier;
    final double base = 85.0 * (c.oncoming ? 2.0 : 1.0) * (0.6 + math.min(speedPct, 1.3) * 0.8);
    final int gain = (base * m).round();
    cash += gain;
    nitro = math.min(stats.nitroCap, nitro + 0.35);
    cyanFlash = 1;
    comboLabel = 'NEAR MISS x$m';
    final Color col = m >= 5 ? Neon.magenta : (m >= 3 ? Neon.yellow : Neon.cyan);
    _popup('NEAR MISS x$m  +\$${fmtInt(gain)}', col, size: 20.0 + m * 2.5, life: 1.3);
    audio.playNearMiss();
  }

  void _bump(TrafficCar c, double dxo) {
    if (c.bumpCooldown > 0) return;
    c.bumpCooldown = 0.9;
    hull -= 7;
    speed *= 0.94;
    shake = math.max(shake, 0.7);
    redFlash = math.max(redFlash, 0.45);
    playerX += dxo > 0 ? -0.18 : 0.18;
    c.offset += dxo > 0 ? 0.12 : -0.12;
    streak = 0;
    comboTimer = 0;
    audio.playBump();
    _popup('RAMMED  -7% HULL', Neon.red, size: 20, life: 1.0);
    if (hull <= 0) {
      hull = 0;
      _finish('WRECKED', 'The cops turned your ride into scrap.', false);
    }
  }

  void _crash(TrafficCar c, double dxo) {
    final double rel = math.min((speed - c.speed).abs() / maxBase, 2.0);
    final double dmg = cl(14 + rel * 28, 14, 55);
    hull -= dmg;
    speed *= 0.30;
    crashTimer = 1.3;
    invuln = 2.8;
    shake = 1.0;
    redFlash = 1.0;
    streak = 0;
    comboTimer = 0;
    comboLabel = '';
    playerX += dxo > 0 ? -0.22 : 0.22;
    audio.playCrash();
    _popup('CRASH  -${dmg.round()}% HULL', Neon.red, size: 26, life: 1.6);
    if (mode == GameMode.timeAttack) {
      timeLeft = math.max(0, timeLeft - 3);
      _popup('-3.0s PENALTY', Neon.orange, size: 18, life: 1.4);
    }
    if (c.police) {
      c.z = ((position - 6500) % track.length + track.length) % track.length;
      c.speed = speed;
      c.offset = playerX > 0.5 ? 0.25 : 0.75;
    } else {
      _place(c, initial: false);
    }
    if (hull <= 0) {
      hull = 0;
      _finish('WRECKED', 'Hull integrity reached zero.', false);
    }
  }

  // =========================================================================
  // MODE LOGIC
  // =========================================================================

  void _updateMode(double dt) {
    switch (mode) {
      case GameMode.endless:
        break;
      case GameMode.timeAttack:
        timeLeft -= dt;
        final double remain = nextCheckpointDist - distance;
        cpSeg = (remain > 0 && remain < 34000) ? track.indexAt(position + remain) : -1;
        if (distance >= nextCheckpointDist) {
          final int bonus = 1500 * (stageIndex + 1);
          cash += bonus;
          audio.playCheckpoint();
          cyanFlash = 1;
          if (stageIndex >= stageEnds.length - 1) {
            final int timeBonus = (math.max(0, timeLeft) * 100).round();
            cash += timeBonus;
            _popup('FINISH!  +\$${fmtInt(bonus + timeBonus)}', Neon.green, size: 34, life: 2.2);
            _finish('FINISH LINE!', 'All 4 stages cleared. Time bonus +\$${fmtInt(timeBonus)}.', true);
            return;
          }
          stageIndex++;
          timeLeft += stageTimes[stageIndex];
          nextCheckpointDist = stageEnds[stageIndex];
          _popup('CHECKPOINT $stageIndex/4  +${stageTimes[stageIndex].round()}s  +\$${fmtInt(bonus)}', Neon.green, size: 26, life: 2.0);
        }
        if (timeLeft <= 0) {
          timeLeft = 0;
          _finish('TIME UP', 'Reached stage ${stageIndex + 1} of 4.', false);
        }
        break;
      case GameMode.policeEscape:
        if (elapsed >= escapeTotal) {
          cash += 6000;
          _popup('ESCAPED!  +\$6,000', Neon.green, size: 34, life: 2.2);
          _finish('YOU ESCAPED!', 'Heat lost. Escape bonus +\$6,000.', true);
        }
        break;
    }
  }

  void _finish(String title, String subtitle, bool victory) {
    if (finished) return;
    finished = true;
    postTimer = 0;
    audio.stopAll();
    result = RunResult(
      mode: mode,
      title: title,
      subtitle: subtitle,
      victory: victory,
      cash: cash.round(),
      km: distance / 180000.0,
      nearMisses: nearMisses,
      bestCombo: bestStreak,
      topKmh: topKmhReached,
      seconds: elapsed,
    );
    _tickHud();
  }

  // =========================================================================
  // EFFECTS, POPUPS, AUDIO
  // =========================================================================

  void _popup(String text, Color color, {double size = 22, double life = 1.4}) {
    popups.insert(0, Popup(text, color, life, size));
    while (popups.length > 4) {
      popups.removeLast();
    }
  }

  void _updatePopups(double dt) {
    for (final Popup p in popups) {
      p.life -= dt;
    }
    popups.removeWhere((Popup p) => p.life <= 0);
  }

  void _updateEffects(double dt) {
    final double pct = math.min(speedPct, 1.3);
    shake = math.max(0, shake - dt * 2.2);
    redFlash = math.max(0, redFlash - dt * 1.8);
    cyanFlash = math.max(0, cyanFlash - dt * 3.0);
    final double nTarget = nitroActive ? 1.0 : 0.0;
    nitroFx += (nTarget - nitroFx) * math.min(1.0, dt * (nitroActive ? 6 : 3));
    final double amp = shake * 11 + nitroFx * 3.2 + pct * 0.9 + (offroad ? 2.5 * pct : 0);
    shakeX = (rng.nextDouble() - 0.5) * 2 * amp;
    shakeY = (rng.nextDouble() - 0.5) * 2 * amp * 0.8;
  }

  @override
  void dispose() {
    hudTick.dispose();
    super.dispose();
  }

  void _updateAudio(double dt) {
    audio.updateEngine(
      speedPct: math.min(speedPct, 1.3),
      throttle: gasHeld,
      boosting: nitroActive,
      revBoost: (rpm - 0.45) * 0.25,
    );
    audio.setScreech(skid > 0.2, skid);
    if (mode == GameMode.policeEscape && nearestPolice < 9000) {
      audio.setSiren(true, 0.12 + 0.45 * (1 - nearestPolice / 9000));
    } else {
      audio.setSiren(false, 0);
    }
  }
}

// ---------------------------------------------------------------------------
// SCENE PAINTER  -  sky, synthwave skyline, pseudo-3D road, sprites, FX
// ---------------------------------------------------------------------------

class _Star {
  final double x, y, size, phase;
  const _Star(this.x, this.y, this.size, this.phase);
}

class _Bld {
  final double x, w, h;
  final int seed;
  final Color neon;
  final bool antenna;
  const _Bld(this.x, this.w, this.h, this.seed, this.neon, this.antenna);
}

class ScenePainter extends CustomPainter {
  final GameEngine g;
  ScenePainter(this.g) : super(repaint: g);

  static const int drawDistance = 130;
  static const double camDepth = 0.84;
  static const double camHeight = 420;
  static const double horizonFrac = 0.32;

  static const Color _groundA = Color(0xFF14072E);
  static const Color _groundB = Color(0xFF1C0C3F);
  static const Color _roadA = Color(0xFF1C1633);
  static const Color _roadB = Color(0xFF171028);

  static final List<_Star> _stars = _genStars();
  static final List<_Bld> _farCity = _genCity(11, 40, 0.030, 0.060, 0.05, 0.12);
  static final List<_Bld> _nearCity = _genCity(23, 24, 0.045, 0.090, 0.08, 0.21);

  static List<_Star> _genStars() {
    final math.Random r = math.Random(5);
    return List<_Star>.generate(
      70,
      (int i) => _Star(r.nextDouble(), r.nextDouble() * 0.9, 0.6 + r.nextDouble() * 1.3, r.nextDouble() * 6.28),
    );
  }

  static List<_Bld> _genCity(int seed, int count, double wMin, double wMax, double hMin, double hMax) {
    final math.Random r = math.Random(seed);
    const List<Color> neons = <Color>[Neon.cyan, Neon.magenta, Neon.violet, Neon.blue, Neon.yellow];
    final List<_Bld> out = <_Bld>[];
    final double step = 2.0 / count;
    for (int i = 0; i < count; i++) {
      out.add(_Bld(
        i * step + r.nextDouble() * step * 0.4,
        wMin + r.nextDouble() * (wMax - wMin),
        hMin + r.nextDouble() * (hMax - hMin),
        r.nextInt(100000),
        neons[r.nextInt(neons.length)],
        r.nextDouble() < 0.25,
      ));
    }
    return out;
  }

  final Paint _p = Paint();
  final Paint _lp = Paint()
    ..style = PaintingStyle.stroke
    ..strokeCap = StrokeCap.butt;
  final Path _path = Path();

  Size? _cacheSize;
  Shader? _skyShader;
  Shader? _sunShader;
  Shader? _hazeShader;

  @override
  bool shouldRepaint(covariant ScenePainter oldDelegate) => true;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    if (_cacheSize != size) _buildShaders(size);
    canvas.save();
    canvas.clipRect(Offset.zero & size);
    canvas.translate(g.shakeX, g.shakeY);
    canvas.translate(w / 2, h * 0.5);
    canvas.rotate(g.roll);
    canvas.scale(1.07);
    canvas.translate(-w / 2, -h * 0.5);
    _drawSky(canvas, size);
    _drawRoad(canvas, size);
    canvas.restore();
    _drawScreenFx(canvas, size);
  }

  void _buildShaders(Size size) {
    _cacheSize = size;
    final double w = size.width;
    final double h = size.height;
    final double hz = h * horizonFrac;
    _skyShader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[Color(0xFF020008), Color(0xFF12033A), Color(0xFF4A0F6E), Color(0xFFFF3D9A)],
      stops: <double>[0.0, 0.45, 0.82, 1.0],
    ).createShader(Rect.fromLTRB(0, -h * 0.15, w, hz));
    final double sr = h * 0.15;
    final Offset sc = Offset(w * 0.62, hz - sr * 0.35);
    _sunShader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[Color(0xFFFFF176), Color(0xFFFF9E40), Color(0xFFFF2BD6)],
    ).createShader(Rect.fromCircle(center: sc, radius: sr));
    _hazeShader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[
        withA(kFogColor, 0.0),
        withA(const Color(0xFFB0289E), 0.75),
        withA(kFogColor, 0.0),
      ],
      stops: const <double>[0.0, 0.38, 1.0],
    ).createShader(Rect.fromLTRB(0, hz - h * 0.05, w, hz + h * 0.12));
  }

  // -------------------------------------------------------------------------
  // SKY + CITY
  // -------------------------------------------------------------------------

  void _drawSky(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final double hz = h * horizonFrac;

    _p
      ..shader = _skyShader
      ..style = PaintingStyle.fill;
    canvas.drawRect(Rect.fromLTRB(-w * 0.2, -h * 0.2, w * 1.2, hz + 1), _p);
    _p.shader = null;

    // stars
    for (final _Star s in _stars) {
      final double tw = 0.5 + 0.5 * math.sin(g.clock * 2.0 + s.phase);
      _p.color = withA(Colors.white, 0.25 + 0.55 * tw);
      final double sx = ((s.x - g.bgScroll * 0.03) % 1.0) * w;
      canvas.drawCircle(Offset(sx, s.y * hz * 0.8), s.size * 0.6, _p);
    }

    // sun
    final double sr = h * 0.15;
    final Offset sc = Offset(w * 0.62, hz - sr * 0.35);
    drawGlow(canvas, sc, sr * 2.1, Neon.magenta, 0.55);
    _p.shader = _sunShader;
    canvas.drawCircle(sc, sr, _p);
    _p.shader = null;
    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: sc, radius: sr)));
    _p.color = const Color(0xFF2B0A55);
    for (int i = 0; i < 6; i++) {
      final double yy = sc.dy + sr * (0.02 + i * 0.17);
      canvas.drawRect(Rect.fromLTWH(sc.dx - sr, yy, sr * 2, 1.0 + i * 1.2), _p);
    }
    canvas.restore();

    _drawCity(canvas, size, _farCity, 0.20, const Color(0xFF1B0B3D), false, 0.55);
    _drawCity(canvas, size, _nearCity, 0.42, const Color(0xFF0D0522), true, 1.0);

    // ground base + horizon haze
    _p.color = const Color(0xFF0B0418);
    canvas.drawRect(Rect.fromLTRB(-w * 0.2, hz, w * 1.2, h * 1.2), _p);
  }

  void _drawCity(Canvas canvas, Size size, List<_Bld> list, double parallax, Color body, bool windows, double neonA) {
    final double w = size.width;
    final double h = size.height;
    final double hz = h * horizonFrac;
    final double span = 2.0 * w;
    final double ox = -((g.bgScroll * parallax * w) % span);
    for (int rep = 0; rep < 2; rep++) {
      for (final _Bld b in list) {
        final double bx = ox + rep * span + b.x * w;
        final double bw = b.w * w;
        final double bh = b.h * h;
        if (bx > w * 1.1 || bx + bw < -w * 0.1) continue;
        _p.color = body;
        canvas.drawRect(Rect.fromLTWH(bx, hz - bh, bw, bh + 2), _p);
        _p.color = withA(b.neon, 0.75 * neonA);
        canvas.drawRect(Rect.fromLTWH(bx, hz - bh, bw, 1.4), _p);
        if (b.antenna) {
          _p.color = withA(b.neon, 0.6 * neonA);
          canvas.drawRect(Rect.fromLTWH(bx + bw * 0.5 - 0.7, hz - bh - h * 0.035, 1.4, h * 0.035), _p);
          final bool blink = ((g.clock * 1.5 + b.seed) % 1.0) < 0.5;
          if (blink) {
            _p.color = withA(Neon.red, 0.95);
            canvas.drawCircle(Offset(bx + bw * 0.5, hz - bh - h * 0.035), 1.8, _p);
          }
        }
        if (windows && bw > h * 0.045) {
          final double cw = h * 0.030;
          final double rh = h * 0.032;
          final int cols = math.max(2, (bw / cw).floor());
          final int rows = (bh / rh).floor() - 1;
          final double cellW = bw / cols;
          for (int r = 0; r < rows; r++) {
            for (int c = 0; c < cols; c++) {
              final int hs = (b.seed * 7919 + r * 104729 + c * 1299709) & 0x7fffffff;
              if (hs % 7 >= 3) continue;
              final int ci = hs % 3;
              _p.color = withA(ci == 0 ? Neon.yellow : (ci == 1 ? Neon.cyan : Neon.magenta), 0.55);
              canvas.drawRect(
                Rect.fromLTWH(bx + c * cellW + cellW * 0.25, hz - bh + rh * 0.6 + r * rh, cellW * 0.5, rh * 0.45),
                _p,
              );
            }
          }
        }
      }
    }
  }

  // -------------------------------------------------------------------------
  // ROAD
  // -------------------------------------------------------------------------

  void _quad(Canvas canvas, double ax, double ay, double bx, double by, double cx, double cy, double dx, double dy, Color c) {
    _path
      ..reset()
      ..moveTo(ax, ay)
      ..lineTo(bx, by)
      ..lineTo(cx, cy)
      ..lineTo(dx, dy)
      ..close();
    _p.color = c;
    canvas.drawPath(_path, _p);
  }

  void _addQuad(double ax, double ay, double bx, double by, double cx, double cy, double dx, double dy) {
    _path
      ..moveTo(ax, ay)
      ..lineTo(bx, by)
      ..lineTo(cx, cy)
      ..lineTo(dx, dy)
      ..close();
  }

  void _drawRoad(Canvas canvas, Size size) {
    final Track t = g.track;
    final List<Seg> segs = t.segs;
    final int n = segs.length;
    final double w = size.width;
    final double h = size.height;
    final double hz = h * horizonFrac;
    final double ky = h * 1.15;
    final double kx = w * 0.36;
    final double pos = g.position;
    final int baseIdx = (pos / Track.segLen).floor() % n;
    final Seg base = segs[baseIdx];
    final double basePct = (pos % Track.segLen) / Track.segLen;
    final double camY = camHeight + lerpD(base.y1, base.y2, basePct);
    final double camX = g.playerX * Track.roadW;
    double x = 0;
    double dx = -(base.curve * basePct);
    double maxY = h * 1.1;

    for (int i = 0; i < drawDistance; i++) {
      final int idx = (baseIdx + i) % n;
      final bool looped = baseIdx + i >= n;
      final Seg s = segs[idx];
      final double camZ = pos - 200 - (looped ? t.length : 0);
      final double z1 = s.z1 - camZ;
      final double z2 = s.z2 - camZ;
      final double fn = i / drawDistance;
      s.fog = math.exp(-fn * fn * 3.0);
      s.clip = maxY;
      if (z1 < 30) {
        s.proj = false;
        x += dx;
        dx += s.curve;
        continue;
      }
      final double sc1 = camDepth / z1;
      final double sc2 = camDepth / z2;
      s.sc1 = sc1 * kx;
      s.sc2 = sc2 * kx;
      s.sx1 = w / 2 + sc1 * (x - camX) * kx;
      s.sx2 = w / 2 + sc2 * (x + dx - camX) * kx;
      s.sy1 = hz - sc1 * (s.y1 - camY) * ky;
      s.sy2 = hz - sc2 * (s.y2 - camY) * ky;
      s.sw1 = sc1 * Track.roadW * kx;
      s.sw2 = sc2 * Track.roadW * kx;
      s.proj = true;
      x += dx;
      dx += s.curve;
      if (s.sy2 >= s.sy1 || s.sy2 >= maxY) continue;
      _drawSegment(canvas, s, w, i);
      maxY = s.sy1;
    }

    // horizon haze
    _p.shader = _hazeShader;
    canvas.drawRect(Rect.fromLTRB(-w * 0.2, hz - h * 0.05, w * 1.2, hz + h * 0.12), _p);
    _p.shader = null;

    // sprites: back to front
    for (int i = drawDistance - 1; i >= 0; i--) {
      final int idx = (baseIdx + i) % n;
      final Seg s = segs[idx];
      if (!s.proj) continue;
      for (final TrafficCar c in s.cars) {
        _drawCar(canvas, s, c, size, i);
      }
      if (s.deco != 0) _drawDeco(canvas, s, size);
      if (s.index == g.cpSeg) _drawCheckpoint(canvas, s, size);
    }
  }

  void _drawSegment(Canvas canvas, Seg s, double w, int i) {
    final double f = s.fog;
    final bool b0 = s.band == 0;
    final double x1 = s.sx1, x2 = s.sx2, w1 = s.sw1, w2 = s.sw2, y1 = s.sy1, y2 = s.sy2;
    final double lo = -w * 0.2;
    final double hi = w * 1.2;

    // ground
    _p.color = fogMix(b0 ? _groundA : _groundB, f);
    canvas.drawRect(Rect.fromLTRB(lo, y2, hi, y1), _p);
    if (b0 && f > 0.12) {
      _p.color = withA(Neon.magenta, 0.20 * f);
      canvas.drawRect(Rect.fromLTRB(lo, y1 - 1.2, hi, y1), _p);
    }

    // rumble strips + neon glow
    final double r1 = w1 * 0.10;
    final double r2 = w2 * 0.10;
    final Color rl = b0 ? Neon.magenta : const Color(0xFF42126E);
    final Color rr = b0 ? Neon.cyan : const Color(0xFF12386E);
    _quad(canvas, x1 - w1 - r1, y1, x1 - w1, y1, x2 - w2, y2, x2 - w2 - r2, y2, fogMix(rl, f));
    _quad(canvas, x1 + w1, y1, x1 + w1 + r1, y1, x2 + w2 + r2, y2, x2 + w2, y2, fogMix(rr, f));
    if (i < 80) {
      _quad(canvas, x1 - w1 - r1 * 4, y1, x1 - w1 - r1, y1, x2 - w2 - r2, y2, x2 - w2 - r2 * 4, y2,
          withA(Neon.magenta, 0.10 * f));
      _quad(canvas, x1 + w1 + r1, y1, x1 + w1 + r1 * 4, y1, x2 + w2 + r2 * 4, y2, x2 + w2 + r2, y2,
          withA(Neon.cyan, 0.10 * f));
    }

    // asphalt
    _quad(canvas, x1 - w1, y1, x1 + w1, y1, x2 + w2, y2, x2 - w2, y2, fogMix(b0 ? _roadA : _roadB, f));

    // center glow (soft yellow)
    if (i < 70) {
      _quad(canvas, x1 - w1 * 0.07, y1, x1 + w1 * 0.07, y1, x2 + w2 * 0.07, y2, x2 - w2 * 0.07, y2,
          withA(Neon.yellow, 0.10 * f));
    }

    // solid center double line
    _path.reset();
    for (int k = -1; k <= 1; k += 2) {
      _addQuad(
        x1 + k * w1 * 0.030 - w1 * 0.010, y1, x1 + k * w1 * 0.030 + w1 * 0.010, y1,
        x2 + k * w2 * 0.030 + w2 * 0.010, y2, x2 + k * w2 * 0.030 - w2 * 0.010, y2,
      );
    }
    _p.color = fogMix(const Color(0xFFFFE600), f);
    canvas.drawPath(_path, _p);

    // dashed lane dividers
    if (b0) {
      _path.reset();
      for (int k = -1; k <= 1; k += 2) {
        _addQuad(
          x1 + k * w1 * 0.5 - w1 * 0.010, y1, x1 + k * w1 * 0.5 + w1 * 0.010, y1,
          x2 + k * w2 * 0.5 + w2 * 0.010, y2, x2 + k * w2 * 0.5 - w2 * 0.010, y2,
        );
      }
      _p.color = fogMix(const Color(0xFFB8F4FF), f);
      canvas.drawPath(_path, _p);
    }

    // road edge lines
    _path.reset();
    for (int k = -1; k <= 1; k += 2) {
      _addQuad(
        x1 + k * w1 * 0.965 - w1 * 0.012, y1, x1 + k * w1 * 0.965 + w1 * 0.012, y1,
        x2 + k * w2 * 0.965 + w2 * 0.012, y2, x2 + k * w2 * 0.965 - w2 * 0.012, y2,
      );
    }
    _p.color = withA(Colors.white, 0.75 * f);
    canvas.drawPath(_path, _p);
  }

  // -------------------------------------------------------------------------
  // SPRITES
  // -------------------------------------------------------------------------

  void _drawCar(Canvas canvas, Seg s, TrafficCar c, Size size, int i) {
    final double pct = (c.z % Track.segLen) / Track.segLen;
    final double sc = lerpD(s.sc1, s.sc2, pct);
    final double sx = lerpD(s.sx1, s.sx2, pct) + sc * c.offset * Track.roadW;
    final double sy = lerpD(s.sy1, s.sy2, pct);
    final double cw = sc * c.width;
    final double ch = sc * c.height;
    if (cw < 1.5) return;
    final bool clip = sy > s.clip;
    if (clip) {
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(-size.width, -size.height, size.width * 2, s.clip));
    }
    paintCarSprite(
      canvas,
      cx: sx,
      bottom: sy,
      w: cw,
      h: ch,
      color: c.color,
      front: c.oncoming,
      kind: c.kind,
      fog: s.fog,
      flash: c.flashPhase,
      beams: c.oncoming && i < 70,
    );
    if (clip) canvas.restore();
  }

  void _line(Canvas canvas, double x1, double y1, double x2, double y2, double width, Color c) {
    _lp
      ..strokeWidth = width < 1 ? 1 : width
      ..color = c;
    canvas.drawLine(Offset(x1, y1), Offset(x2, y2), _lp);
  }

  void _drawDeco(Canvas canvas, Seg s, Size size) {
    final double f = s.fog;
    final double sc = s.sc1;
    final double py = s.sy1;
    final bool clip = py > s.clip;
    if (clip) {
      canvas.save();
      canvas.clipRect(Rect.fromLTRB(-size.width, -size.height, size.width * 2, s.clip));
    }
    switch (s.deco) {
      case 1:
        for (int side = -1; side <= 1; side += 2) {
          final double px = s.sx1 + side * s.sw1 * 1.16;
          final double ph = sc * 2600;
          if (ph < 3) continue;
          final Color metal = fogMix(const Color(0xFF3A3058), f);
          _line(canvas, px, py, px, py - ph, sc * 70, metal);
          final double hx = px - side * sc * 750;
          final double hy = py - ph;
          _line(canvas, px, hy, hx, hy, sc * 55, metal);
          final Color lamp = side < 0 ? Neon.magenta : Neon.cyan;
          _p.color = withA(Colors.white, 0.9 * (0.3 + 0.7 * f));
          canvas.drawRect(Rect.fromCenter(center: Offset(hx, hy + sc * 30), width: sc * 380, height: sc * 70), _p);
          drawGlow(canvas, Offset(hx, hy + sc * 40), sc * 1000, lamp, 0.55 * (0.3 + 0.7 * f));
          _p.color = withA(lamp, 0.10 * f);
          canvas.drawOval(
            Rect.fromCenter(center: Offset(hx, py), width: sc * 2000, height: math.max(2.0, sc * 260)),
            _p,
          );
        }
        break;
      case 2:
      case 3:
        final int side = s.deco == 2 ? -1 : 1;
        final double px = s.sx1 + side * s.sw1 * 1.6;
        final double pw = sc * 2600;
        final double ph = sc * 1200;
        if (pw < 4) break;
        final Color metal = fogMix(const Color(0xFF30284A), f);
        _line(canvas, px - pw * 0.3, py, px - pw * 0.3, py - sc * 3300, sc * 90, metal);
        _line(canvas, px + pw * 0.3, py, px + pw * 0.3, py - sc * 3300, sc * 90, metal);
        final Rect panel = Rect.fromCenter(center: Offset(px, py - sc * 2800), width: pw, height: ph);
        _p.color = fogMix(const Color(0xFF080414), f);
        canvas.drawRect(panel, _p);
        final Color nc = s.decoColor;
        _p.color = withA(nc, 0.25 * f);
        canvas.drawRect(panel.deflate(pw * 0.03), _p);
        for (int b = 0; b < 3; b++) {
          _p.color = withA(nc, (0.9 - b * 0.18) * (0.3 + 0.7 * f));
          canvas.drawRect(
            Rect.fromLTWH(panel.left + pw * 0.10, panel.top + ph * (0.18 + b * 0.27), pw * (0.8 - b * 0.18), ph * 0.14),
            _p,
          );
        }
        _lp
          ..strokeWidth = math.max(1.0, sc * 50)
          ..color = withA(nc, 0.95 * (0.3 + 0.7 * f));
        canvas.drawRect(panel, _lp);
        drawGlow(canvas, panel.center, pw * 0.7, nc, 0.35 * f);
        break;
      case 4:
        final double ph = sc * 3600;
        if (ph < 6) break;
        final double lx = s.sx1 - s.sw1 * 1.14;
        final double rx = s.sx1 + s.sw1 * 1.14;
        final Color metal = fogMix(const Color(0xFF2A2244), f);
        _line(canvas, lx, py, lx, py - ph, sc * 120, metal);
        _line(canvas, rx, py, rx, py - ph, sc * 120, metal);
        final Color nc = s.decoColor;
        _line(canvas, lx, py - ph, rx, py - ph, sc * 330, withA(nc, 0.28 * f));
        _line(canvas, lx, py - ph, rx, py - ph, sc * 150, withA(nc, 0.95 * (0.3 + 0.7 * f)));
        for (int k = 1; k < 6; k++) {
          final double lxk = lerpD(lx, rx, k / 6.0);
          drawGlow(canvas, Offset(lxk, py - ph + sc * 120), sc * 520, Neon.white, 0.45 * f);
        }
        break;
      default:
        break;
    }
    if (clip) canvas.restore();
  }

  void _drawCheckpoint(Canvas canvas, Seg s, Size size) {
    final double sc = s.sc1;
    final double py = s.sy1;
    final double f = cl(s.fog + 0.35, 0, 1);
    final double lx = s.sx1 - s.sw1 * 1.05;
    final double rx = s.sx1 + s.sw1 * 1.05;
    final double ph = sc * 3800;
    if (ph < 4) return;
    // glowing floor strip
    _quad(canvas, s.sx1 - s.sw1, s.sy1, s.sx1 + s.sw1, s.sy1, s.sx2 + s.sw2, s.sy2, s.sx2 - s.sw2, s.sy2,
        withA(Neon.green, 0.40 + 0.2 * math.sin(g.clock * 8)));
    _line(canvas, lx, py, lx, py - ph, sc * 200, withA(Neon.green, 0.95 * f));
    _line(canvas, rx, py, rx, py - ph, sc * 200, withA(Neon.green, 0.95 * f));
    final double bannerH = sc * 800;
    final double top = py - ph;
    const int cells = 14;
    final double cwid = (rx - lx) / cells;
    for (int c = 0; c < cells; c++) {
      for (int r = 0; r < 2; r++) {
        _p.color = ((c + r) % 2 == 0) ? Colors.white : const Color(0xFF0B2A18);
        canvas.drawRect(Rect.fromLTWH(lx + c * cwid, top + r * bannerH / 2, cwid + 0.6, bannerH / 2 + 0.6), _p);
      }
    }
    drawGlow(canvas, Offset(lx, top), sc * 1800, Neon.green, 0.8 * f);
    drawGlow(canvas, Offset(rx, top), sc * 1800, Neon.green, 0.8 * f);
    drawGlow(canvas, Offset((lx + rx) / 2, top + bannerH / 2), (rx - lx) * 0.45, Neon.green, 0.35 * f);
  }

  // -------------------------------------------------------------------------
  // SCREEN SPACE FX
  // -------------------------------------------------------------------------

  void _drawScreenFx(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final double hz = h * horizonFrac;
    final double li = cl((g.speedPct - 0.72) * 2.0, 0, 1) * 0.45 + g.nitroFx * 0.65;
    if (li > 0.02) {
      final Offset c = Offset(w / 2, hz + h * 0.05);
      final Color lc = Color.lerp(Colors.white, Neon.cyan, g.nitroFx)!;
      for (int k = 0; k < 30; k++) {
        final double ang = ((k * 137.508) % 360) * math.pi / 180;
        final double dirx = math.cos(ang);
        final double diry = math.sin(ang);
        final double ph = (g.clock * (1.1 + 0.9 * g.nitroFx) + k * 0.0713) % 1.0;
        final double r0 = w * (0.12 + 0.55 * ph * ph);
        final double r1 = r0 + w * (0.03 + 0.10 * ph) * (0.6 + li);
        _lp
          ..strokeWidth = 0.8 + ph * 1.8
          ..color = withA(lc, li * (0.12 + 0.35 * ph));
        canvas.drawLine(
          Offset(c.dx + dirx * r0, c.dy + diry * r0 * 0.7),
          Offset(c.dx + dirx * r1, c.dy + diry * r1 * 0.7),
          _lp,
        );
      }
    }
    if (g.nitroFx > 0.02) {
      _p.shader = RadialGradient(
        center: Alignment.center,
        radius: 0.95,
        colors: <Color>[const Color(0x00000000), withA(Neon.blue, 0.55 * g.nitroFx)],
        stops: const <double>[0.55, 1.0],
      ).createShader(Offset.zero & size);
      canvas.drawRect(Offset.zero & size, _p);
      _p.shader = null;
    }
    if (g.redFlash > 0.01) {
      _p.color = withA(Neon.red, g.redFlash * 0.38);
      canvas.drawRect(Offset.zero & size, _p);
    }
    if (g.cyanFlash > 0.01) {
      _p.color = withA(Neon.cyan, g.cyanFlash * 0.13);
      canvas.drawRect(Offset.zero & size, _p);
    }
    // police strobe on the screen edges
    if (g.mode == GameMode.policeEscape && g.nearestPolice < 3000 && !g.finished) {
      final double inten = cl(1 - g.nearestPolice / 3000, 0, 1) * 0.22;
      final bool a = ((g.clock * 3.2) % 1.0) > 0.5;
      _p.shader = LinearGradient(
        colors: <Color>[
          withA(a ? Neon.red : Neon.blue, inten),
          const Color(0x00000000),
          const Color(0x00000000),
          withA(a ? Neon.blue : Neon.red, inten),
        ],
        stops: const <double>[0.0, 0.25, 0.75, 1.0],
      ).createShader(Offset.zero & size);
      canvas.drawRect(Offset.zero & size, _p);
      _p.shader = null;
    }
  }
}

// ---------------------------------------------------------------------------
// COCKPIT PAINTER  -  pillars, mirror, dashboard, gauges, steering wheel
// ---------------------------------------------------------------------------

TextStyle _ts(double size, Color color, {FontWeight weight = FontWeight.w700, double spacing = 0.5}) {
  return TextStyle(
    fontSize: size,
    color: color,
    fontWeight: weight,
    letterSpacing: spacing,
    height: 1.0,
    decoration: TextDecoration.none,
  );
}

class CockpitPainter extends CustomPainter {
  final GameEngine g;
  final CarSpec car;
  CockpitPainter(this.g, this.car) : super(repaint: g);

  final Paint _p = Paint();
  final Paint _sp = Paint()..style = PaintingStyle.stroke;
  final Paint _blur = Paint()
    ..style = PaintingStyle.stroke
    ..maskFilter = const MaskFilter.blur(BlurStyle.normal, 7);

  static const double _arcStart = math.pi * 0.75;
  static const double _arcSweep = math.pi * 1.5;

  @override
  bool shouldRepaint(covariant CockpitPainter oldDelegate) => true;

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    canvas.save();
    canvas.translate(g.shakeX * 0.35, g.shakeY * 0.35);
    _drawRoofAndPillars(canvas, w, h);
    _drawMirror(canvas, w, h);
    _drawDash(canvas, w, h);
    _drawBinnacle(canvas, w, h);
    _drawWheel(canvas, w, h);
    _drawNitroGlow(canvas, w, h);
    _drawCracks(canvas, w, h);
    canvas.restore();
  }

  // -------------------------------------------------------------------------
  // ROOF + A-PILLARS
  // -------------------------------------------------------------------------

  void _drawRoofAndPillars(Canvas canvas, double w, double h) {
    final Color acc = car.accent;
    final Path roof = Path()
      ..moveTo(-6, -6)
      ..lineTo(w + 6, -6)
      ..lineTo(w + 6, h * 0.05)
      ..quadraticBezierTo(w / 2, h * 0.135, -6, h * 0.05)
      ..close();
    _p.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[const Color(0xFF040208), Color.lerp(car.dash, Colors.black, 0.35)!],
    ).createShader(Rect.fromLTWH(0, 0, w, h * 0.12));
    canvas.drawPath(roof, _p);
    _p.shader = null;
    final Path roofEdge = Path()
      ..moveTo(-6, h * 0.05)
      ..quadraticBezierTo(w / 2, h * 0.135, w + 6, h * 0.05);
    _sp
      ..strokeWidth = 2.0
      ..color = withA(acc, 0.65);
    canvas.drawPath(roofEdge, _sp);

    for (int side = 0; side < 2; side++) {
      final bool left = side == 0;
      double fx(double v) => left ? v : w - v;
      final Path pillar = Path()
        ..moveTo(fx(-6), -6)
        ..lineTo(fx(w * 0.105), -6)
        ..lineTo(fx(w * 0.045), h * 0.66)
        ..lineTo(fx(-6), h * 0.80)
        ..close();
      _p.shader = LinearGradient(
        begin: left ? Alignment.centerLeft : Alignment.centerRight,
        end: left ? Alignment.centerRight : Alignment.centerLeft,
        colors: <Color>[const Color(0xFF030207), Color.lerp(car.dash, Colors.black, 0.2)!],
      ).createShader(Rect.fromLTWH(left ? 0 : w - w * 0.11, 0, w * 0.11, h));
      canvas.drawPath(pillar, _p);
      _p.shader = null;
      _sp
        ..strokeWidth = 2.0
        ..color = withA(acc, 0.7);
      canvas.drawLine(Offset(fx(w * 0.105), 0), Offset(fx(w * 0.045), h * 0.66), _sp);
      _sp
        ..strokeWidth = 7
        ..color = withA(acc, 0.10);
      canvas.drawLine(Offset(fx(w * 0.105), 0), Offset(fx(w * 0.045), h * 0.66), _sp);
      // wing mirror stub
      _p.color = const Color(0xFF0A0614);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left ? w * 0.012 : w - w * 0.075, h * 0.50, w * 0.063, h * 0.085),
          Radius.circular(h * 0.025),
        ),
        _p,
      );
      _p.color = withA(car.accent2, 0.5);
      canvas.drawRRect(
        RRect.fromRectAndRadius(
          Rect.fromLTWH(left ? w * 0.019 : w - w * 0.068, h * 0.512, w * 0.049, h * 0.061),
          Radius.circular(h * 0.018),
        ),
        _p,
      );
    }
  }

  // -------------------------------------------------------------------------
  // REAR VIEW MIRROR (live traffic + police)
  // -------------------------------------------------------------------------

  void _drawMirror(Canvas canvas, double w, double h) {
    final double mw = w * 0.25;
    final double mh = h * 0.115;
    final Rect r = Rect.fromCenter(center: Offset(w / 2, h * 0.118), width: mw, height: mh);
    final RRect rr = RRect.fromRectAndRadius(r, Radius.circular(mh * 0.28));

    // stem
    _p.color = const Color(0xFF07040E);
    final Path stem = Path()
      ..moveTo(w / 2 - 7, 0)
      ..lineTo(w / 2 + 7, 0)
      ..lineTo(w / 2 + 3, r.top)
      ..lineTo(w / 2 - 3, r.top)
      ..close();
    canvas.drawPath(stem, _p);

    // police alert glow around the mirror
    if (g.mode == GameMode.policeEscape && g.nearestPolice < 7000 && !g.finished) {
      final bool a = ((g.clock * 3.2) % 1.0) > 0.5;
      final double inten = cl(1 - g.nearestPolice / 7000, 0.2, 1);
      _blur
        ..strokeWidth = 5
        ..color = withA(a ? Neon.red : Neon.blue, 0.85 * inten);
      canvas.drawRRect(rr.inflate(3), _blur);
    }

    _p.color = const Color(0xFF0A0614);
    canvas.drawRRect(rr.inflate(3.5), _p);

    canvas.save();
    canvas.clipRRect(rr);
    _drawMirrorWorld(canvas, r);
    canvas.restore();

    _sp
      ..strokeWidth = 1.6
      ..color = withA(car.accent, 0.85);
    canvas.drawRRect(rr.inflate(3.5), _sp);
  }

  void _drawMirrorWorld(Canvas canvas, Rect r) {
    final double vpx = r.center.dx - g.lean * r.width * 0.10;
    final double vpy = r.top + r.height * 0.46;
    // sky + city glow
    _p.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: const <Color>[Color(0xFF12033A), Color(0xFF6A1B8A), Color(0xFFFF3D9A)],
    ).createShader(Rect.fromLTRB(r.left, r.top, r.right, vpy));
    canvas.drawRect(Rect.fromLTRB(r.left, r.top, r.right, vpy), _p);
    _p.shader = null;
    // tiny skyline
    _p.color = const Color(0xFF14062E);
    for (int i = 0; i < 14; i++) {
      final double bx = r.left + ((i * 0.071 + g.bgScroll * -0.2) % 1.0) * r.width;
      final double bh = r.height * (0.08 + 0.14 * (((i * 37) % 11) / 11));
      canvas.drawRect(Rect.fromLTWH(bx, vpy - bh, r.width * 0.045, bh), _p);
    }
    // ground
    _p.color = const Color(0xFF0B0418);
    canvas.drawRect(Rect.fromLTRB(r.left, vpy, r.right, r.bottom), _p);
    // road
    final double bw = r.width * 0.95;
    final Path road = Path()
      ..moveTo(vpx - r.width * 0.012, vpy)
      ..lineTo(vpx + r.width * 0.012, vpy)
      ..lineTo(r.center.dx + bw * 0.5 - g.playerX * bw * 0.35, r.bottom + 2)
      ..lineTo(r.center.dx - bw * 0.5 - g.playerX * bw * 0.35, r.bottom + 2)
      ..close();
    _p.color = const Color(0xFF1C1633);
    canvas.drawPath(road, _p);
    // edge neon
    _sp
      ..strokeWidth = 1.4
      ..color = withA(Neon.magenta, 0.9);
    canvas.drawLine(Offset(vpx - r.width * 0.012, vpy), Offset(r.center.dx - bw * 0.5 - g.playerX * bw * 0.35, r.bottom + 2), _sp);
    _sp.color = withA(Neon.cyan, 0.9);
    canvas.drawLine(Offset(vpx + r.width * 0.012, vpy), Offset(r.center.dx + bw * 0.5 - g.playerX * bw * 0.35, r.bottom + 2), _sp);
    // moving center dashes
    final double ph = (g.distance / 5200.0) % 1.0;
    final double span = r.bottom - vpy;
    for (int k = 0; k < 9; k++) {
      final double tt = ((k - ph) % 9.0) / 9.0;
      final double y0 = vpy + span * tt * tt;
      final double y1 = vpy + span * math.min(1.0, (tt + 0.045) * (tt + 0.045) + 0.002);
      final double cxm = lerpD(vpx, r.center.dx - g.playerX * bw * 0.35, tt * tt);
      final double dw = 0.6 + 3.5 * tt * tt;
      _p.color = withA(Neon.yellow, 0.35 + 0.6 * tt);
      canvas.drawRect(Rect.fromLTRB(cxm - dw / 2, y0, cxm + dw / 2, y1), _p);
    }

    // cars behind us, far to near
    final double len = g.track.length;
    final List<_MirrorEntry> list = <_MirrorEntry>[];
    for (final TrafficCar c in g.cars) {
      final double rel = wrapSigned(c.z - g.position, len);
      if (rel < -150 && rel > -15000) list.add(_MirrorEntry(-rel, c));
    }
    list.sort((_MirrorEntry a, _MirrorEntry b) => b.dist.compareTo(a.dist));
    for (final _MirrorEntry e in list) {
      final TrafficCar c = e.car;
      final double proj = 1 / (1 + e.dist / 850);
      final double by = vpy + (span + r.height * 0.28) * proj * 0.92;
      final double bx = lerpD(vpx, r.center.dx - g.playerX * bw * 0.35, proj * proj) +
          (c.offset) * bw * 0.52 * proj;
      final double cw = r.width * 0.34 * proj * (c.width / 620.0);
      final double ch = cw * (c.height / c.width);
      paintCarSprite(
        canvas,
        cx: bx,
        bottom: by,
        w: cw,
        h: ch,
        color: c.color,
        front: !c.oncoming,
        kind: c.kind,
        fog: 1.0,
        flash: c.flashPhase,
        beams: !c.oncoming && cw > 12,
      );
    }
    // glass sheen + vignette
    final Path sheen = Path()
      ..moveTo(r.left + r.width * 0.10, r.top)
      ..lineTo(r.left + r.width * 0.30, r.top)
      ..lineTo(r.left + r.width * 0.18, r.bottom)
      ..lineTo(r.left, r.bottom)
      ..lineTo(r.left, r.top + r.height * 0.4)
      ..close();
    _p.color = withA(Colors.white, 0.06);
    canvas.drawPath(sheen, _p);
    _p.shader = LinearGradient(
      begin: Alignment.centerLeft,
      end: Alignment.centerRight,
      colors: const <Color>[Color(0x88000000), Color(0x00000000), Color(0x00000000), Color(0x88000000)],
      stops: const <double>[0, 0.12, 0.88, 1],
    ).createShader(r);
    canvas.drawRect(r, _p);
    _p.shader = null;
  }

  // -------------------------------------------------------------------------
  // DASHBOARD
  // -------------------------------------------------------------------------

  Path _dashPath(double w, double h) {
    return Path()
      ..moveTo(-6, h + 6)
      ..lineTo(-6, h * 0.80)
      ..cubicTo(w * 0.14, h * 0.79, w * 0.20, h * 0.625, w * 0.30, h * 0.615)
      ..lineTo(w * 0.70, h * 0.615)
      ..cubicTo(w * 0.80, h * 0.625, w * 0.86, h * 0.79, w + 6, h * 0.80)
      ..lineTo(w + 6, h + 6)
      ..close();
  }

  Path _dashTopLine(double w, double h) {
    return Path()
      ..moveTo(-6, h * 0.80)
      ..cubicTo(w * 0.14, h * 0.79, w * 0.20, h * 0.625, w * 0.30, h * 0.615)
      ..lineTo(w * 0.70, h * 0.615)
      ..cubicTo(w * 0.80, h * 0.625, w * 0.86, h * 0.79, w + 6, h * 0.80);
  }

  void _drawDash(Canvas canvas, double w, double h) {
    final Path dash = _dashPath(w, h);
    _p.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[
        Color.lerp(car.dash, Colors.white, 0.10)!,
        car.dash,
        const Color(0xFF030207),
      ],
      stops: const <double>[0.0, 0.35, 1.0],
    ).createShader(Rect.fromLTWH(0, h * 0.6, w, h * 0.4));
    canvas.drawPath(dash, _p);
    _p.shader = null;

    // style specific trim
    canvas.save();
    canvas.clipPath(dash);
    switch (car.style) {
      case 0: // Apex GT - cyan hex/diagonal tech lines
        _sp
          ..strokeWidth = 1.0
          ..color = withA(car.accent, 0.10);
        for (int i = -10; i < 30; i++) {
          canvas.drawLine(Offset(i * w * 0.035, h * 0.6), Offset(i * w * 0.035 - h * 0.25, h), _sp);
        }
        break;
      case 1: // Viper - carbon weave + twin racing stripes on the shoulders
        _sp
          ..strokeWidth = 1.0
          ..color = withA(Colors.white, 0.05);
        for (int i = 0; i < 40; i++) {
          canvas.drawLine(Offset(0, h * 0.6 + i * 6.0), Offset(w, h * 0.6 + i * 6.0), _sp);
        }
        for (int i = 0; i < 70; i++) {
          canvas.drawLine(Offset(i * 7.0, h * 0.6), Offset(i * 7.0, h), _sp);
        }
        for (int side = 0; side < 2; side++) {
          final double sx = side == 0 ? w * 0.16 : w * 0.84;
          _p.color = withA(car.accent, 0.75);
          canvas.drawRect(Rect.fromLTWH(sx - w * 0.020, h * 0.70, w * 0.012, h * 0.35), _p);
          _p.color = withA(Colors.white, 0.65);
          canvas.drawRect(Rect.fromLTWH(sx + w * 0.002, h * 0.70, w * 0.012, h * 0.35), _p);
        }
        break;
      default: // Phantom - gold pinstripes, violet underglow, stitching
        _p.shader = LinearGradient(
          begin: Alignment.bottomCenter,
          end: Alignment.topCenter,
          colors: <Color>[withA(car.accent2, 0.45), withA(car.accent2, 0.0)],
        ).createShader(Rect.fromLTWH(0, h * 0.8, w, h * 0.2));
        canvas.drawRect(Rect.fromLTWH(0, h * 0.8, w, h * 0.2), _p);
        _p.shader = null;
        _sp
          ..strokeWidth = 1.2
          ..color = withA(car.accent, 0.55);
        canvas.drawPath(_dashTopLine(w, h).shift(Offset(0, h * 0.022)), _sp);
        canvas.drawPath(_dashTopLine(w, h).shift(Offset(0, h * 0.034)), _sp);
        _sp
          ..strokeWidth = 1.0
          ..color = withA(car.accent, 0.25);
        for (int i = 0; i < 60; i++) {
          canvas.drawLine(Offset(i * w / 30, h * 0.93), Offset(i * w / 30 + w / 60, h * 0.93), _sp);
        }
        break;
    }
    canvas.restore();

    // glowing top edge
    final Path top = _dashTopLine(w, h);
    _sp
      ..strokeWidth = 7
      ..color = withA(car.accent, 0.16);
    canvas.drawPath(top, _sp);
    _sp
      ..strokeWidth = 2.4
      ..color = withA(car.accent, 0.95);
    canvas.drawPath(top, _sp);
    _sp
      ..strokeWidth = 1.2
      ..color = withA(car.accent2, 0.7);
    canvas.drawPath(top.shift(Offset(0, h * 0.012)), _sp);

    if (g.nitroFx > 0.02) {
      _blur
        ..strokeWidth = 10
        ..color = withA(Neon.blue, 0.75 * g.nitroFx);
      canvas.drawPath(top, _blur);
    }
  }

  // -------------------------------------------------------------------------
  // INSTRUMENT BINNACLE: RPM | SPEED | BOOST
  // -------------------------------------------------------------------------

  void _drawBinnacle(Canvas canvas, double w, double h) {
    final Rect b = Rect.fromLTRB(w * 0.285, h * 0.585, w * 0.715, h * 0.815);
    final RRect rr = RRect.fromRectAndCorners(
      b,
      topLeft: Radius.circular(h * 0.07),
      topRight: Radius.circular(h * 0.07),
      bottomLeft: Radius.circular(h * 0.02),
      bottomRight: Radius.circular(h * 0.02),
    );
    _p.shader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[Color(0xFF0E0B20), Color(0xFF040309)],
    ).createShader(b);
    canvas.drawRRect(rr, _p);
    _p.shader = null;
    _sp
      ..strokeWidth = 5
      ..color = withA(car.accent, 0.14);
    canvas.drawRRect(rr, _sp);
    _sp
      ..strokeWidth = 1.8
      ..color = withA(car.accent, 0.9);
    canvas.drawRRect(rr, _sp);

    final double cy = h * 0.700;
    final double gr = math.min(h * 0.088, w * 0.054);
    final double cx = w / 2;
    final double gap = math.min(w * 0.132, gr * 3.3);

    // RPM gauge
    _drawArcGauge(canvas, Offset(cx - gap, cy), gr, g.rpm, car.accent, 0.82, 'RPM', 'x1000');
    drawText(canvas, 'G${g.gear}', Offset(cx - gap, cy + gr * 0.45), _ts(gr * 0.34, Colors.white));
    drawText(canvas, (g.rpm * 9).toStringAsFixed(1), Offset(cx - gap, cy - gr * 0.12), _ts(gr * 0.30, withA(Colors.white, 0.8)));

    // BOOST gauge
    _drawArcGauge(canvas, Offset(cx + gap, cy), gr, g.boostP, Neon.blue, 0.85, 'BOOST', 'PSI');
    drawText(canvas, (g.boostP * 28).toStringAsFixed(0), Offset(cx + gap, cy + gr * 0.45), _ts(gr * 0.34, Neon.cyan));

    // digital speed
    final String sp = g.kmh.round().toString().padLeft(3, '0');
    final Color spc = g.nitroActive ? Neon.cyan : Colors.white;
    drawText(canvas, sp, Offset(cx, cy - gr * 0.12), _ts(gr * 1.02, spc, weight: FontWeight.w900, spacing: 1.5));
    drawText(canvas, 'KM/H', Offset(cx, cy + gr * 0.50), _ts(gr * 0.28, car.accent, spacing: 1.5));
    // nitro bar
    final double bw = gr * 2.0;
    final Rect nb = Rect.fromCenter(center: Offset(cx, cy + gr * 0.86), width: bw, height: gr * 0.16);
    _p.color = withA(Colors.white, 0.10);
    canvas.drawRRect(RRect.fromRectAndRadius(nb, Radius.circular(gr * 0.08)), _p);
    final double nf = g.nitroFrac;
    if (nf > 0.01) {
      _p.shader = LinearGradient(colors: <Color>[Neon.blue, Neon.cyan]).createShader(nb);
      canvas.drawRRect(
        RRect.fromRectAndRadius(Rect.fromLTWH(nb.left, nb.top, nb.width * nf, nb.height), Radius.circular(gr * 0.08)),
        _p,
      );
      _p.shader = null;
    }
    // hull LEDs
    final int leds = 5;
    for (int i = 0; i < leds; i++) {
      final bool on = g.hull > (i * 100.0 / leds);
      final Color lc = g.hull < 35 ? Neon.red : (g.hull < 65 ? Neon.orange : Neon.green);
      final bool blink = g.hull < 35 && ((g.clock * 4) % 1.0) > 0.5;
      _p.color = on && !blink ? withA(lc, 0.95) : withA(Colors.white, 0.08);
      canvas.drawCircle(Offset(cx - gr * 0.8 + i * gr * 0.4, cy - gr * 0.98), gr * 0.075, _p);
    }
  }

  void _drawArcGauge(Canvas canvas, Offset c, double r, double value, Color accent, double redFrom, String label, String unit) {
    _p.color = const Color(0xFF07050F);
    canvas.drawCircle(c, r, _p);
    _sp
      ..strokeWidth = 1.4
      ..color = withA(accent, 0.55);
    canvas.drawCircle(c, r, _sp);
    // ticks
    for (int i = 0; i <= 18; i++) {
      final double t = i / 18.0;
      final double a = _arcStart + _arcSweep * t;
      final bool major = i % 3 == 0;
      final double r0 = r * (major ? 0.74 : 0.82);
      final double r1 = r * 0.92;
      _sp
        ..strokeWidth = major ? 1.6 : 1.0
        ..color = t >= redFrom ? withA(Neon.red, 0.95) : withA(Colors.white, major ? 0.8 : 0.4);
      canvas.drawLine(
        Offset(c.dx + math.cos(a) * r0, c.dy + math.sin(a) * r0),
        Offset(c.dx + math.cos(a) * r1, c.dy + math.sin(a) * r1),
        _sp,
      );
    }
    final double v = cl(value, 0, 1);
    // value arc
    final Rect arcRect = Rect.fromCircle(center: c, radius: r * 0.62);
    _sp
      ..strokeWidth = r * 0.10
      ..strokeCap = StrokeCap.round
      ..color = v >= redFrom ? withA(Neon.red, 0.9) : withA(accent, 0.85);
    canvas.drawArc(arcRect, _arcStart, _arcSweep * v, false, _sp);
    _sp.strokeCap = StrokeCap.butt;
    // needle
    final double na = _arcStart + _arcSweep * v;
    _sp
      ..strokeWidth = math.max(1.6, r * 0.06)
      ..color = v >= redFrom ? Neon.red : Colors.white;
    canvas.drawLine(
      Offset(c.dx - math.cos(na) * r * 0.10, c.dy - math.sin(na) * r * 0.10),
      Offset(c.dx + math.cos(na) * r * 0.80, c.dy + math.sin(na) * r * 0.80),
      _sp,
    );
    _p.color = accent;
    canvas.drawCircle(c, r * 0.08, _p);
    drawText(canvas, label, Offset(c.dx, c.dy - r * 0.46), _ts(r * 0.22, withA(accent, 0.95), spacing: 1.0));
    drawText(canvas, unit, Offset(c.dx, c.dy + r * 0.72), _ts(r * 0.17, withA(Colors.white, 0.45), spacing: 0.8));
  }

  // -------------------------------------------------------------------------
  // STEERING WHEEL (rotates with steering)
  // -------------------------------------------------------------------------

  void _drawWheel(Canvas canvas, double w, double h) {
    final Offset c = Offset(w / 2, h * 1.17);
    final double R = h * 0.37;
    final double rim = h * 0.055;
    canvas.save();
    canvas.translate(c.dx, c.dy);
    canvas.rotate(g.wheelAngle);

    // drop shadow
    _sp
      ..strokeWidth = rim * 1.5
      ..color = withA(Colors.black, 0.45);
    canvas.drawCircle(Offset.zero, R + 2, _sp);

    // spokes
    _sp
      ..strokeWidth = h * 0.05
      ..strokeCap = StrokeCap.round
      ..color = const Color(0xFF110D24);
    canvas.drawLine(Offset.zero, Offset(-(R - rim * 0.4), 0), _sp);
    canvas.drawLine(Offset.zero, Offset(R - rim * 0.4, 0), _sp);
    canvas.drawLine(Offset.zero, Offset(0, R - rim * 0.4), _sp);
    _sp
      ..strokeWidth = 1.4
      ..color = withA(car.accent, 0.5);
    canvas.drawLine(Offset(-h * 0.1, 0), Offset(-(R - rim * 0.8), 0), _sp);
    canvas.drawLine(Offset(h * 0.1, 0), Offset(R - rim * 0.8, 0), _sp);
    _sp.strokeCap = StrokeCap.butt;

    // rim
    _sp
      ..strokeWidth = rim
      ..color = const Color(0xFF0C0919);
    canvas.drawCircle(Offset.zero, R, _sp);
    _sp
      ..strokeWidth = 1.6
      ..color = withA(car.accent, 0.55);
    canvas.drawCircle(Offset.zero, R + rim / 2, _sp);
    _sp
      ..strokeWidth = 1.2
      ..color = withA(car.accent2, 0.40);
    canvas.drawCircle(Offset.zero, R - rim / 2, _sp);
    // grip stitching
    _sp
      ..strokeWidth = 1.0
      ..color = withA(Colors.white, 0.10);
    for (int i = 0; i < 48; i++) {
      final double a = i * math.pi * 2 / 48;
      canvas.drawLine(
        Offset(math.cos(a) * (R - rim * 0.3), math.sin(a) * (R - rim * 0.3)),
        Offset(math.cos(a) * (R + rim * 0.3), math.sin(a) * (R + rim * 0.3)),
        _sp,
      );
    }
    // 12 o'clock marker
    _sp
      ..strokeWidth = rim * 0.92
      ..color = car.accent;
    canvas.drawArc(Rect.fromCircle(center: Offset.zero, radius: R), -math.pi / 2 - 0.20, 0.40, false, _sp);
    _sp
      ..strokeWidth = rim * 1.4
      ..color = withA(car.accent, 0.20);
    canvas.drawArc(Rect.fromCircle(center: Offset.zero, radius: R), -math.pi / 2 - 0.22, 0.44, false, _sp);

    // hub
    _p.shader = RadialGradient(
      colors: <Color>[Color.lerp(car.dash, Colors.white, 0.2)!, const Color(0xFF05030C)],
    ).createShader(Rect.fromCircle(center: Offset.zero, radius: h * 0.10));
    canvas.drawCircle(Offset.zero, h * 0.10, _p);
    _p.shader = null;
    _sp
      ..strokeWidth = 2
      ..color = withA(car.accent, 0.9);
    canvas.drawCircle(Offset.zero, h * 0.10, _sp);
    canvas.restore();
  }

  void _drawNitroGlow(Canvas canvas, double w, double h) {
    final double f = g.nitroFx;
    if (f < 0.02) return;
    final double flick = 0.8 + 0.2 * math.sin(g.clock * 55);
    drawGlow(canvas, Offset(w * 0.06, h * 0.93), h * 0.55 * flick, Neon.blue, 0.9 * f);
    drawGlow(canvas, Offset(w * 0.94, h * 0.93), h * 0.55 * flick, Neon.blue, 0.9 * f);
    _p.shader = LinearGradient(
      begin: Alignment.bottomCenter,
      end: Alignment.topCenter,
      colors: <Color>[withA(Neon.cyan, 0.30 * f), withA(Neon.blue, 0.0)],
    ).createShader(Rect.fromLTWH(0, h * 0.7, w, h * 0.3));
    canvas.drawRect(Rect.fromLTWH(0, h * 0.7, w, h * 0.3), _p);
    _p.shader = null;
  }

  void _drawCracks(Canvas canvas, double w, double h) {
    if (g.hull >= 70) return;
    final double sev = cl((70 - g.hull) / 70, 0, 1);
    _sp
      ..strokeWidth = 1.0
      ..color = withA(Colors.white, 0.35 + 0.35 * sev);
    final List<List<double>> sets = <List<double>>[
      <double>[0.82, 0.18, 0.76, 0.26, 0.79, 0.33, 0.70, 0.40],
      <double>[0.82, 0.18, 0.88, 0.27, 0.86, 0.35, 0.93, 0.44],
      <double>[0.82, 0.18, 0.72, 0.15, 0.64, 0.20, 0.58, 0.18],
      <double>[0.18, 0.30, 0.25, 0.36, 0.22, 0.44, 0.31, 0.50],
      <double>[0.18, 0.30, 0.12, 0.38, 0.14, 0.46, 0.08, 0.52],
    ];
    final int count = g.hull < 25 ? 5 : (g.hull < 45 ? 4 : 2);
    for (int s = 0; s < count; s++) {
      final List<double> v = sets[s];
      final Path p = Path()..moveTo(v[0] * w, v[1] * h);
      for (int i = 2; i < v.length; i += 2) {
        p.lineTo(v[i] * w, v[i + 1] * h);
      }
      canvas.drawPath(p, _sp);
    }
  }
}

class _MirrorEntry {
  final double dist;
  final TrafficCar car;
  _MirrorEntry(this.dist, this.car);
}

// ---------------------------------------------------------------------------
// UI HELPERS
// ---------------------------------------------------------------------------

BoxDecoration neonBox(Color c, {double glow = 0.28, double radius = 14, Color? fill, double border = 1.5}) {
  return BoxDecoration(
    color: fill ?? withA(Neon.panel, 0.88),
    borderRadius: BorderRadius.circular(radius),
    border: Border.all(color: withA(c, 0.9), width: border),
    boxShadow: <BoxShadow>[
      BoxShadow(color: withA(c, glow), blurRadius: 18, spreadRadius: 0.5),
    ],
  );
}

class NeonButton extends StatelessWidget {
  final String label;
  final VoidCallback? onTap;
  final Color color;
  final IconData? icon;
  final bool filled;
  final double fontSize;
  final EdgeInsets padding;
  const NeonButton({
    super.key,
    required this.label,
    required this.onTap,
    this.color = Neon.cyan,
    this.icon,
    this.filled = false,
    this.fontSize = 14,
    this.padding = const EdgeInsets.symmetric(horizontal: 18, vertical: 11),
  });

  @override
  Widget build(BuildContext context) {
    final bool enabled = onTap != null;
    final Color c = enabled ? color : Colors.grey;
    return Material(
      color: Colors.transparent,
      child: InkWell(
        onTap: onTap,
        borderRadius: BorderRadius.circular(12),
        child: Container(
          padding: padding,
          decoration: BoxDecoration(
            borderRadius: BorderRadius.circular(12),
            color: filled && enabled ? withA(c, 0.9) : withA(c, 0.10),
            border: Border.all(color: withA(c, enabled ? 0.95 : 0.4), width: 1.6),
            boxShadow: enabled ? <BoxShadow>[BoxShadow(color: withA(c, 0.35), blurRadius: 14)] : const <BoxShadow>[],
          ),
          child: Row(
            mainAxisSize: MainAxisSize.min,
            mainAxisAlignment: MainAxisAlignment.center,
            children: <Widget>[
              if (icon != null) ...<Widget>[
                Icon(icon, size: fontSize + 4, color: filled && enabled ? Colors.black : c),
                const SizedBox(width: 8),
              ],
              Text(
                label,
                style: TextStyle(
                  fontSize: fontSize,
                  fontWeight: FontWeight.w900,
                  letterSpacing: 1.6,
                  color: filled && enabled ? Colors.black : c,
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class CashChip extends StatelessWidget {
  final int cash;
  const CashChip(this.cash, {super.key});
  @override
  Widget build(BuildContext context) {
    return Container(
      padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 7),
      decoration: neonBox(Neon.yellow, glow: 0.2, radius: 20, fill: withA(Colors.black, 0.5)),
      child: Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
        const Icon(Icons.monetization_on, color: Neon.yellow, size: 18),
        const SizedBox(width: 6),
        Text(
          fmtInt(cash),
          style: const TextStyle(color: Neon.yellow, fontWeight: FontWeight.w900, fontSize: 16, letterSpacing: 1),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// APP SHELL (screen routing, shared profile + audio)
// ---------------------------------------------------------------------------

enum AppScreen { menu, garage, race }

class AppShell extends StatefulWidget {
  const AppShell({super.key});
  @override
  State<AppShell> createState() => _AppShellState();
}

class _AppShellState extends State<AppShell> {
  final Profile profile = Profile();
  final ArcadeAudio audio = ArcadeAudio();
  AppScreen screen = AppScreen.menu;
  GameMode mode = GameMode.endless;
  Key raceKey = UniqueKey();

  @override
  void initState() {
    super.initState();
    unawaited(audio.init());
    profile.addListener(_onProfile);
  }

  void _onProfile() {
    audio.enabled = profile.soundOn;
    if (!profile.soundOn) audio.stopAll();
    if (mounted) setState(() {});
  }

  @override
  void dispose() {
    profile.removeListener(_onProfile);
    unawaited(audio.dispose());
    profile.dispose();
    super.dispose();
  }

  void _go(AppScreen s) => setState(() => screen = s);

  void _play(GameMode m) {
    setState(() {
      mode = m;
      raceKey = UniqueKey();
      screen = AppScreen.race;
    });
  }

  @override
  Widget build(BuildContext context) {
    Widget child;
    switch (screen) {
      case AppScreen.menu:
        child = MenuScreen(
          key: const ValueKey<String>('menu'),
          profile: profile,
          onPlay: _play,
          onGarage: () => _go(AppScreen.garage),
        );
        break;
      case AppScreen.garage:
        child = GarageScreen(
          key: const ValueKey<String>('garage'),
          profile: profile,
          onBack: () => _go(AppScreen.menu),
        );
        break;
      case AppScreen.race:
        child = RaceScreen(
          key: raceKey,
          mode: mode,
          profile: profile,
          audio: audio,
          onRetry: () => _play(mode),
          onGarage: () => _go(AppScreen.garage),
          onMenu: () => _go(AppScreen.menu),
        );
        break;
    }
    return AnimatedSwitcher(duration: const Duration(milliseconds: 250), child: child);
  }
}

// ---------------------------------------------------------------------------
// MENU
// ---------------------------------------------------------------------------

class MenuBgPainter extends CustomPainter {
  final Animation<double> t;
  MenuBgPainter(this.t) : super(repaint: t);

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final double hz = h * 0.50;
    final Paint p = Paint();
    p.shader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[Color(0xFF020008), Color(0xFF14043F), Color(0xFF5A1280), Color(0xFFFF3D9A)],
      stops: <double>[0, 0.4, 0.8, 1],
    ).createShader(Rect.fromLTWH(0, 0, w, hz));
    canvas.drawRect(Rect.fromLTWH(0, 0, w, hz), p);
    p.shader = null;
    // sun
    final double sr = h * 0.26;
    final Offset sc = Offset(w * 0.5, hz - sr * 0.15);
    drawGlow(canvas, sc, sr * 2.0, Neon.magenta, 0.5);
    p.shader = const LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[Color(0xFFFFF176), Color(0xFFFF9E40), Color(0xFFFF2BD6)],
    ).createShader(Rect.fromCircle(center: sc, radius: sr));
    canvas.drawCircle(sc, sr, p);
    p.shader = null;
    canvas.save();
    canvas.clipPath(Path()..addOval(Rect.fromCircle(center: sc, radius: sr)));
    p.color = const Color(0xFF2B0A55);
    for (int i = 0; i < 7; i++) {
      canvas.drawRect(Rect.fromLTWH(sc.dx - sr, sc.dy + sr * (0.0 + i * 0.15), sr * 2, 1.0 + i * 1.5), p);
    }
    canvas.restore();
    // skyline
    final math.Random r = math.Random(3);
    p.color = const Color(0xFF0D0522);
    double x = 0;
    while (x < w) {
      final double bw = w * (0.02 + r.nextDouble() * 0.04);
      final double bh = h * (0.05 + r.nextDouble() * 0.17);
      canvas.drawRect(Rect.fromLTWH(x, hz - bh, bw, bh), p);
      final Paint e = Paint()..color = withA(<Color>[Neon.cyan, Neon.magenta, Neon.violet][r.nextInt(3)], 0.7);
      canvas.drawRect(Rect.fromLTWH(x, hz - bh, bw, 1.3), e);
      x += bw + w * 0.004;
    }
    // ground
    p.color = const Color(0xFF0A0318);
    canvas.drawRect(Rect.fromLTWH(0, hz, w, h - hz), p);
    final Paint lp = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1.2;
    // horizontal moving lines
    for (int k = 0; k < 14; k++) {
      final double f = ((k + t.value) % 14) / 14.0;
      final double y = hz + (h - hz) * math.pow(f, 2.2).toDouble();
      lp.color = withA(Neon.magenta, 0.12 + 0.5 * f);
      canvas.drawLine(Offset(0, y), Offset(w, y), lp);
    }
    // vertical perspective lines
    for (int k = -12; k <= 12; k++) {
      lp.color = withA(Neon.cyan, 0.28);
      canvas.drawLine(Offset(w / 2 + k * w * 0.012, hz), Offset(w / 2 + k * w * 0.16, h), lp);
    }
    // darken for legibility
    p.color = withA(Colors.black, 0.45);
    canvas.drawRect(Offset.zero & size, p);
  }

  @override
  bool shouldRepaint(covariant MenuBgPainter oldDelegate) => true;
}

class MenuScreen extends StatefulWidget {
  final Profile profile;
  final void Function(GameMode) onPlay;
  final VoidCallback onGarage;
  const MenuScreen({super.key, required this.profile, required this.onPlay, required this.onGarage});
  @override
  State<MenuScreen> createState() => _MenuScreenState();
}

class _MenuScreenState extends State<MenuScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _ctl = AnimationController(vsync: this, duration: const Duration(seconds: 3))..repeat();

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  Widget _modeCard(GameMode m) {
    final ModeInfo info = modeInfo(m);
    final int best = widget.profile.best[m] ?? 0;
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.symmetric(horizontal: 7),
        child: Material(
          color: Colors.transparent,
          child: InkWell(
            borderRadius: BorderRadius.circular(18),
            onTap: () => widget.onPlay(m),
            child: Container(
              padding: const EdgeInsets.all(13),
              decoration: neonBox(info.color, glow: 0.30, radius: 18, fill: withA(Neon.panel, 0.82)),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                crossAxisAlignment: CrossAxisAlignment.start,
                children: <Widget>[
                  Row(children: <Widget>[
                    Container(
                      padding: const EdgeInsets.all(7),
                      decoration: BoxDecoration(
                        shape: BoxShape.circle,
                        color: withA(info.color, 0.16),
                        border: Border.all(color: withA(info.color, 0.9)),
                      ),
                      child: Icon(info.icon, color: info.color, size: 22),
                    ),
                    const SizedBox(width: 10),
                    Expanded(
                      child: Text(
                        info.title,
                        style: TextStyle(color: info.color, fontWeight: FontWeight.w900, fontSize: 15, letterSpacing: 1.4),
                      ),
                    ),
                  ]),
                  const SizedBox(height: 8),
                  Text(info.subtitle, style: const TextStyle(color: Neon.white, fontWeight: FontWeight.w700, fontSize: 12)),
                  const SizedBox(height: 5),
                  Text(
                    info.description,
                    maxLines: 4,
                    overflow: TextOverflow.ellipsis,
                    style: TextStyle(color: withA(Colors.white, 0.65), fontSize: 11, height: 1.25),
                  ),
                  const SizedBox(height: 9),
                  Row(children: <Widget>[
                    Icon(Icons.emoji_events, size: 14, color: withA(Neon.gold, 0.9)),
                    const SizedBox(width: 4),
                    Text('BEST  \$${fmtInt(best)}',
                        style: TextStyle(color: withA(Neon.gold, 0.95), fontWeight: FontWeight.w800, fontSize: 11)),
                    const Spacer(),
                    Icon(Icons.play_circle_fill, color: info.color, size: 26),
                  ]),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Stack(children: <Widget>[
        Positioned.fill(child: CustomPaint(painter: MenuBgPainter(_ctl))),
        SafeArea(
          child: ListenableBuilder(
            listenable: widget.profile,
            builder: (BuildContext context, Widget? _) {
              final CarSpec car = widget.profile.selected;
              return SingleChildScrollView(
                padding: const EdgeInsets.fromLTRB(22, 10, 22, 12),
                child: Column(
                  mainAxisSize: MainAxisSize.min,
                  children: <Widget>[
                    Row(children: <Widget>[
                      Expanded(
                        child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
                          ShaderMask(
                            shaderCallback: (Rect r) => const LinearGradient(colors: <Color>[Neon.cyan, Neon.magenta]).createShader(r),
                            child: const Text(
                              'NEONDRIVE',
                              style: TextStyle(fontSize: 40, fontWeight: FontWeight.w900, letterSpacing: 8, color: Colors.white, height: 1.0),
                            ),
                          ),
                          const SizedBox(height: 2),
                          const Text(
                            'M I D N I G H T   R U N',
                            style: TextStyle(fontSize: 13, fontWeight: FontWeight.w800, letterSpacing: 3, color: Neon.magenta),
                          ),
                        ]),
                      ),
                      CashChip(widget.profile.cash),
                      const SizedBox(width: 10),
                      IconButton(
                        onPressed: widget.profile.toggleSound,
                        icon: Icon(widget.profile.soundOn ? Icons.volume_up : Icons.volume_off, color: Neon.cyan),
                        style: IconButton.styleFrom(
                          backgroundColor: withA(Neon.cyan, 0.12),
                          side: BorderSide(color: withA(Neon.cyan, 0.7)),
                        ),
                      ),
                    ]),
                    const SizedBox(height: 14),
                    IntrinsicHeight(
                      child: Row(
                        crossAxisAlignment: CrossAxisAlignment.stretch,
                        children: <Widget>[
                          _modeCard(GameMode.endless),
                          _modeCard(GameMode.timeAttack),
                          _modeCard(GameMode.policeEscape),
                        ],
                      ),
                    ),
                    const SizedBox(height: 14),
                    Row(children: <Widget>[
                      Container(
                        padding: const EdgeInsets.symmetric(horizontal: 14, vertical: 9),
                        decoration: neonBox(car.accent, glow: 0.2, radius: 12, fill: withA(Colors.black, 0.55)),
                        child: Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
                          Icon(Icons.directions_car, color: car.accent, size: 20),
                          const SizedBox(width: 8),
                          Text('SELECTED: ${car.name}',
                              style: TextStyle(color: car.accent, fontWeight: FontWeight.w900, letterSpacing: 1.2, fontSize: 12)),
                        ]),
                      ),
                      const Spacer(),
                      Flexible(
                        child: Text(
                          'Left: steer pad   |   Right: GAS  BRAKE/DRIFT  NITRO',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: withA(Colors.white, 0.5), fontSize: 11),
                        ),
                      ),
                      const SizedBox(width: 12),
                      NeonButton(label: 'GARAGE & TUNING', icon: Icons.build, color: Neon.magenta, onTap: widget.onGarage, filled: true, fontSize: 13),
                    ]),
                  ],
                ),
              );
            },
          ),
        ),
      ]),
    );
  }
}

// ---------------------------------------------------------------------------
// GARAGE & TUNING SHOP
// ---------------------------------------------------------------------------

class CarPreviewPainter extends CustomPainter {
  final CarSpec car;
  final Animation<double> t;
  CarPreviewPainter(this.car, this.t) : super(repaint: t);

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final Paint p = Paint();
    final double hz = h * 0.42;
    p.shader = LinearGradient(
      begin: Alignment.topCenter,
      end: Alignment.bottomCenter,
      colors: <Color>[const Color(0xFF05020F), Color.lerp(const Color(0xFF3A0B5A), car.accent2, 0.35)!],
    ).createShader(Rect.fromLTWH(0, 0, w, hz));
    canvas.drawRect(Rect.fromLTWH(0, 0, w, hz), p);
    p.shader = null;
    p.color = const Color(0xFF0A0318);
    canvas.drawRect(Rect.fromLTWH(0, hz, w, h - hz), p);
    final Paint lp = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 1;
    for (int k = 0; k < 10; k++) {
      final double f = ((k + t.value) % 10) / 10.0;
      final double y = hz + (h - hz) * math.pow(f, 2.0).toDouble();
      lp.color = withA(car.accent, 0.10 + 0.35 * f);
      canvas.drawLine(Offset(0, y), Offset(w, y), lp);
    }
    for (int k = -8; k <= 8; k++) {
      lp.color = withA(car.accent2, 0.30);
      canvas.drawLine(Offset(w / 2 + k * w * 0.012, hz), Offset(w / 2 + k * w * 0.14, h), lp);
    }
    final double bob = math.sin(t.value * math.pi * 2) * 1.5;
    final double cw = math.min(w * 0.55, h * 0.95);
    drawGlow(canvas, Offset(w / 2, h * 0.78), cw * 0.9, car.accent, 0.25);
    paintCarSprite(
      canvas,
      cx: w / 2,
      bottom: h * 0.80 + bob,
      w: cw,
      h: cw * 0.56,
      color: Color.lerp(car.accent, Colors.black, 0.45)!,
      front: false,
      kind: 1,
      fog: 1,
      lights: 0.8 + 0.2 * math.sin(t.value * math.pi * 4),
    );
    // cockpit badge
    drawText(canvas, car.name, Offset(w / 2, h * 0.10), _ts(14, car.accent, weight: FontWeight.w900, spacing: 2));
  }

  @override
  bool shouldRepaint(covariant CarPreviewPainter oldDelegate) => oldDelegate.car != car;
}

class StatBar extends StatelessWidget {
  final String label;
  final double value;
  final String text;
  final Color color;
  const StatBar({super.key, required this.label, required this.value, required this.text, required this.color});
  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: const EdgeInsets.symmetric(vertical: 3),
      child: Row(children: <Widget>[
        SizedBox(width: 78, child: Text(label, style: TextStyle(color: withA(Colors.white, 0.65), fontSize: 10, fontWeight: FontWeight.w800, letterSpacing: 1))),
        Expanded(
          child: ClipRRect(
            borderRadius: BorderRadius.circular(4),
            child: LinearProgressIndicator(
              value: cl(value, 0, 1),
              minHeight: 7,
              backgroundColor: withA(Colors.white, 0.08),
              valueColor: AlwaysStoppedAnimation<Color>(color),
            ),
          ),
        ),
        SizedBox(width: 58, child: Text(text, textAlign: TextAlign.right, style: TextStyle(color: color, fontSize: 11, fontWeight: FontWeight.w900))),
      ]),
    );
  }
}

class GarageScreen extends StatefulWidget {
  final Profile profile;
  final VoidCallback onBack;
  const GarageScreen({super.key, required this.profile, required this.onBack});
  @override
  State<GarageScreen> createState() => _GarageScreenState();
}

class _GarageScreenState extends State<GarageScreen> with SingleTickerProviderStateMixin {
  late final AnimationController _ctl = AnimationController(vsync: this, duration: const Duration(seconds: 4))..repeat();
  late String viewId = widget.profile.selectedId;
  String toast = '';

  @override
  void dispose() {
    _ctl.dispose();
    super.dispose();
  }

  void _say(String s) => setState(() => toast = s);

  Widget _carChip(CarSpec c) {
    final bool sel = c.id == viewId;
    final bool owned = widget.profile.owns(c.id);
    return Expanded(
      child: Padding(
        padding: const EdgeInsets.only(right: 6),
        child: InkWell(
          borderRadius: BorderRadius.circular(10),
          onTap: () => setState(() => viewId = c.id),
          child: Container(
            padding: const EdgeInsets.symmetric(vertical: 7, horizontal: 6),
            decoration: BoxDecoration(
              borderRadius: BorderRadius.circular(10),
              color: sel ? withA(c.accent, 0.20) : withA(Colors.white, 0.04),
              border: Border.all(color: withA(c.accent, sel ? 0.95 : 0.35), width: sel ? 1.8 : 1),
            ),
            child: Column(children: <Widget>[
              Icon(owned ? Icons.directions_car : Icons.lock, color: c.accent, size: 18),
              const SizedBox(height: 3),
              Text(c.name.split(' ').first,
                  style: TextStyle(color: c.accent, fontWeight: FontWeight.w900, fontSize: 10, letterSpacing: 0.8)),
            ]),
          ),
        ),
      ),
    );
  }

  Widget _upgradeRow(CarSpec car, Upgrade u) {
    final Profile pr = widget.profile;
    final bool owned = pr.owns(car.id);
    final int lvl = pr.level(car.id, u);
    final bool maxed = lvl >= kMaxUpgradeLevel;
    final int cost = pr.upgradeCost(car.id, u);
    final bool afford = pr.cash >= cost;
    return Container(
      margin: const EdgeInsets.only(bottom: 8),
      padding: const EdgeInsets.all(10),
      decoration: neonBox(car.accent, glow: 0.10, radius: 12, fill: withA(Neon.panel, 0.9), border: 1),
      child: Row(children: <Widget>[
        Icon(u.icon, color: car.accent, size: 26),
        const SizedBox(width: 10),
        Expanded(
          child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
            Text(u.label, style: const TextStyle(color: Neon.white, fontWeight: FontWeight.w900, fontSize: 12, letterSpacing: 1.2)),
            const SizedBox(height: 2),
            Text(u.blurb, style: TextStyle(color: withA(Colors.white, 0.5), fontSize: 10)),
            const SizedBox(height: 6),
            Row(children: List<Widget>.generate(kMaxUpgradeLevel, (int i) {
              final bool on = i < lvl;
              return Container(
                width: 22,
                height: 7,
                margin: const EdgeInsets.only(right: 4),
                decoration: BoxDecoration(
                  borderRadius: BorderRadius.circular(3),
                  color: on ? car.accent : withA(Colors.white, 0.10),
                  boxShadow: on ? <BoxShadow>[BoxShadow(color: withA(car.accent, 0.6), blurRadius: 6)] : const <BoxShadow>[],
                ),
              );
            })),
          ]),
        ),
        const SizedBox(width: 8),
        NeonButton(
          label: maxed ? 'MAX' : '\$${fmtInt(cost)}',
          color: maxed ? Neon.green : (afford ? Neon.yellow : Neon.red),
          fontSize: 12,
          padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 9),
          onTap: (!owned || maxed)
              ? null
              : () {
                  if (pr.buyUpgrade(car, u)) {
                    _say('${u.label} upgraded to level ${pr.level(car.id, u)}');
                  } else {
                    _say('Not enough cash for ${u.label}');
                  }
                },
        ),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      body: Container(
        decoration: const BoxDecoration(
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[Color(0xFF0A0418), Color(0xFF1A0838)],
          ),
        ),
        child: SafeArea(
          child: ListenableBuilder(
            listenable: widget.profile,
            builder: (BuildContext context, Widget? _) {
              final Profile pr = widget.profile;
              final CarSpec car = carById(viewId);
              final CarStats st = pr.statsFor(car);
              final bool owned = pr.owns(car.id);
              final bool selected = pr.selectedId == car.id;
              return Padding(
                padding: const EdgeInsets.fromLTRB(18, 8, 18, 10),
                child: Column(children: <Widget>[
                  Row(children: <Widget>[
                    NeonButton(label: 'BACK', icon: Icons.arrow_back, onTap: widget.onBack, fontSize: 12, padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8)),
                    const SizedBox(width: 14),
                    const Flexible(
                      child: Text('GARAGE & TUNING SHOP',
                          overflow: TextOverflow.ellipsis,
                          style: TextStyle(color: Neon.magenta, fontWeight: FontWeight.w900, fontSize: 17, letterSpacing: 2)),
                    ),
                    const Spacer(),
                    if (toast.isNotEmpty)
                      Flexible(
                        child: Padding(
                          padding: const EdgeInsets.only(right: 12),
                          child: Text(toast, overflow: TextOverflow.ellipsis, style: const TextStyle(color: Neon.green, fontSize: 11, fontWeight: FontWeight.w700)),
                        ),
                      ),
                    CashChip(pr.cash),
                  ]),
                  const SizedBox(height: 8),
                  Expanded(
                    child: Row(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
                      Expanded(
                        flex: 5,
                        child: SingleChildScrollView(
                          child: Column(children: <Widget>[
                            Row(children: kCars.map(_carChip).toList()),
                            const SizedBox(height: 8),
                            SizedBox(
                              height: 130,
                              child: ClipRRect(
                                borderRadius: BorderRadius.circular(14),
                                child: CustomPaint(painter: CarPreviewPainter(car, _ctl), child: const SizedBox.expand()),
                              ),
                            ),
                            const SizedBox(height: 6),
                            Text(car.tagline, textAlign: TextAlign.center, style: TextStyle(color: withA(Colors.white, 0.6), fontSize: 11)),
                            const SizedBox(height: 4),
                            StatBar(label: 'TOP SPEED', value: st.topKmh / 340, text: '${st.topKmh.round()} km/h', color: car.accent),
                            StatBar(label: 'ACCEL', value: st.accel / 1.9, text: st.accel.toStringAsFixed(2), color: car.accent),
                            StatBar(label: 'HANDLING', value: st.handling / 1.6, text: st.handling.toStringAsFixed(2), color: car.accent),
                            StatBar(label: 'NITRO', value: st.nitroCap / 10, text: '${st.nitroCap.toStringAsFixed(1)} s', color: car.accent),
                            const SizedBox(height: 8),
                            if (!owned)
                              NeonButton(
                                label: 'BUY  \$${fmtInt(car.price)}',
                                icon: Icons.shopping_cart,
                                color: pr.cash >= car.price ? Neon.yellow : Neon.red,
                                filled: pr.cash >= car.price,
                                onTap: () {
                                  if (pr.buyCar(car)) {
                                    _say('${car.name} unlocked!');
                                  } else {
                                    _say('Need \$${fmtInt(car.price - pr.cash)} more');
                                  }
                                },
                              )
                            else
                              NeonButton(
                                label: selected ? 'SELECTED' : 'SELECT CAR',
                                icon: selected ? Icons.check_circle : Icons.directions_car,
                                color: car.accent,
                                filled: !selected,
                                onTap: selected
                                    ? null
                                    : () {
                                        pr.selectCar(car);
                                        _say('${car.name} equipped');
                                      },
                              ),
                          ]),
                        ),
                      ),
                      const SizedBox(width: 16),
                      Expanded(
                        flex: 6,
                        child: SingleChildScrollView(
                          child: Column(crossAxisAlignment: CrossAxisAlignment.stretch, children: <Widget>[
                            Padding(
                              padding: const EdgeInsets.only(bottom: 8),
                              child: Text(
                                owned ? 'UPGRADES  -  ${car.name}' : 'UNLOCK ${car.name} TO TUNE IT',
                                style: TextStyle(color: car.accent, fontWeight: FontWeight.w900, letterSpacing: 2, fontSize: 12),
                              ),
                            ),
                            for (final Upgrade u in Upgrade.values) _upgradeRow(car, u),
                          ]),
                        ),
                      ),
                    ]),
                  ),
                ]),
              );
            },
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// RACE SCREEN  -  game loop host, controls, HUD, overlays
// ---------------------------------------------------------------------------

class RaceScreen extends StatefulWidget {
  final GameMode mode;
  final Profile profile;
  final ArcadeAudio audio;
  final VoidCallback onRetry;
  final VoidCallback onGarage;
  final VoidCallback onMenu;
  const RaceScreen({
    super.key,
    required this.mode,
    required this.profile,
    required this.audio,
    required this.onRetry,
    required this.onGarage,
    required this.onMenu,
  });
  @override
  State<RaceScreen> createState() => _RaceScreenState();
}

class _RaceScreenState extends State<RaceScreen> with SingleTickerProviderStateMixin, WidgetsBindingObserver {
  late final CarSpec car;
  late final GameEngine engine;
  late final Ticker _ticker;
  late final ScenePainter _scene;
  late final CockpitPainter _cockpit;
  Duration _last = Duration.zero;
  bool paused = false;
  bool _recorded = false;
  bool _newBest = false;

  @override
  void initState() {
    super.initState();
    car = widget.profile.selected;
    engine = GameEngine(
      mode: widget.mode,
      car: car,
      stats: widget.profile.statsFor(car),
      audio: widget.audio,
      seed: DateTime.now().millisecondsSinceEpoch & 0xFFFF,
    );
    _scene = ScenePainter(engine);
    _cockpit = CockpitPainter(engine, car);
    widget.audio.enabled = widget.profile.soundOn;
    _ticker = createTicker(_onTick)..start();
    WidgetsBinding.instance.addObserver(this);
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state != AppLifecycleState.resumed && !engine.finished && !paused) {
      _setPaused(true);
    }
  }

  void _onTick(Duration elapsed) {
    final double dt = (elapsed - _last).inMicroseconds / 1000000.0;
    _last = elapsed;
    widget.audio.enabled = widget.profile.soundOn;
    engine.update(dt);
    if (engine.resultsReady && !_recorded && engine.result != null) {
      _recorded = true;
      final RunResult r = engine.result!;
      _newBest = r.cash > (widget.profile.best[r.mode] ?? 0);
      widget.profile.recordRun(r);
      if (mounted) setState(() {});
    }
  }

  void _setPaused(bool v) {
    if (engine.finished) return;
    engine.setPaused(v);
    setState(() => paused = v);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    widget.audio.stopAll();
    engine.dispose();
    super.dispose();
  }

  KeyEventResult _onKey(FocusNode node, KeyEvent e) {
    if (e is KeyDownEvent) {
      if (e.logicalKey == LogicalKeyboardKey.escape || e.logicalKey == LogicalKeyboardKey.keyP) {
        _setPaused(!paused);
        return KeyEventResult.handled;
      }
    }
    return KeyEventResult.ignored;
  }

  @override
  Widget build(BuildContext context) {
    final ModeInfo info = modeInfo(widget.mode);
    return Scaffold(
      backgroundColor: Colors.black,
      body: Focus(
        autofocus: true,
        onKeyEvent: _onKey,
        child: LayoutBuilder(
          builder: (BuildContext context, BoxConstraints cons) {
            final double u = cl(cons.maxHeight / 400.0, 0.7, 1.35);
            return Stack(children: <Widget>[
              Positioned.fill(child: RepaintBoundary(child: CustomPaint(painter: _scene, isComplex: true, willChange: true))),
              Positioned.fill(child: IgnorePointer(child: RepaintBoundary(child: CustomPaint(painter: _cockpit, willChange: true)))),
              Positioned.fill(child: IgnorePointer(child: HudOverlay(engine: engine, modeColor: info.color))),
              // steering pad (left)
              Positioned(
                left: 14 * u,
                bottom: 10 * u,
                child: SteeringPad(engine: engine, accent: car.accent, width: 230 * u, height: 92 * u),
              ),
              // pedals (right)
              Positioned(
                right: 14 * u,
                bottom: 10 * u,
                child: Row(crossAxisAlignment: CrossAxisAlignment.end, children: <Widget>[
                  NitroButton(engine: engine, size: 84 * u, onChanged: (bool v) => engine.padNitro = v),
                  SizedBox(width: 10 * u),
                  PedalButton(
                    label: 'BRAKE',
                    sub: 'DRIFT',
                    icon: Icons.stop_circle_outlined,
                    color: Neon.orange,
                    width: 72 * u,
                    height: 112 * u,
                    onChanged: (bool v) => engine.padBrake = v,
                  ),
                  SizedBox(width: 8 * u),
                  PedalButton(
                    label: 'GAS',
                    sub: '',
                    icon: Icons.keyboard_double_arrow_up,
                    color: Neon.green,
                    width: 82 * u,
                    height: 138 * u,
                    onChanged: (bool v) => engine.padGas = v,
                  ),
                ]),
              ),
              // pause
              Positioned(
                top: 6,
                right: 8,
                child: Material(
                  color: withA(Colors.black, 0.55),
                  shape: CircleBorder(side: BorderSide(color: withA(Neon.cyan, 0.8))),
                  child: IconButton(
                    onPressed: () => _setPaused(true),
                    icon: const Icon(Icons.pause, color: Neon.cyan),
                  ),
                ),
              ),
              if (paused) _pauseOverlay(),
              if (engine.resultsReady && engine.result != null)
                ResultsOverlay(
                  result: engine.result!,
                  newBest: _newBest,
                  onRetry: widget.onRetry,
                  onGarage: widget.onGarage,
                  onMenu: widget.onMenu,
                ),
            ]);
          },
        ),
      ),
    );
  }

  Widget _pauseOverlay() {
    return Positioned.fill(
      child: Container(
        color: withA(Colors.black, 0.72),
        alignment: Alignment.center,
        child: SingleChildScrollView(
          child: Container(
            width: 330,
            padding: const EdgeInsets.all(18),
            decoration: neonBox(Neon.cyan, glow: 0.35, radius: 18),
            child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
              const Text('PAUSED', style: TextStyle(fontSize: 26, fontWeight: FontWeight.w900, letterSpacing: 6, color: Neon.cyan)),
              const SizedBox(height: 14),
              NeonButton(label: 'RESUME', icon: Icons.play_arrow, color: Neon.green, filled: true, onTap: () => _setPaused(false)),
              const SizedBox(height: 8),
              NeonButton(label: 'RESTART', icon: Icons.refresh, color: Neon.yellow, onTap: widget.onRetry),
              const SizedBox(height: 8),
              NeonButton(
                label: widget.profile.soundOn ? 'SOUND: ON' : 'SOUND: OFF',
                icon: widget.profile.soundOn ? Icons.volume_up : Icons.volume_off,
                color: Neon.violet,
                onTap: () {
                  widget.profile.toggleSound();
                  setState(() {});
                },
              ),
              const SizedBox(height: 8),
              NeonButton(label: 'QUIT TO MENU', icon: Icons.home, color: Neon.red, onTap: widget.onMenu),
            ]),
          ),
        ),
      ),
    );
  }
}

// ---------------------------------------------------------------------------
// TOUCH CONTROLS
// ---------------------------------------------------------------------------

class SteeringPad extends StatefulWidget {
  final GameEngine engine;
  final Color accent;
  final double width;
  final double height;
  const SteeringPad({super.key, required this.engine, required this.accent, required this.width, required this.height});
  @override
  State<SteeringPad> createState() => _SteeringPadState();
}

class _SteeringPadState extends State<SteeringPad> {
  int? _ptr;
  double _val = 0;

  void _update(double dx) {
    final double half = widget.width / 2;
    double v = (dx - half) / (half * 0.80);
    v = cl(v, -1, 1);
    if (v.abs() < 0.05) v = 0;
    widget.engine.padSteer = v;
    setState(() => _val = v);
  }

  void _release() {
    _ptr = null;
    widget.engine.padSteer = 0;
    setState(() => _val = 0);
  }

  @override
  void dispose() {
    widget.engine.padSteer = 0;
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (PointerDownEvent e) {
        _ptr ??= e.pointer;
        if (e.pointer == _ptr) _update(e.localPosition.dx);
      },
      onPointerMove: (PointerMoveEvent e) {
        if (e.pointer == _ptr) _update(e.localPosition.dx);
      },
      onPointerUp: (PointerUpEvent e) {
        if (e.pointer == _ptr) _release();
      },
      onPointerCancel: (PointerCancelEvent e) {
        if (e.pointer == _ptr) _release();
      },
      child: SizedBox(
        width: widget.width,
        height: widget.height,
        child: CustomPaint(painter: _PadPainter(_val, widget.accent)),
      ),
    );
  }
}

class _PadPainter extends CustomPainter {
  final double v;
  final Color accent;
  _PadPainter(this.v, this.accent);

  @override
  void paint(Canvas canvas, Size size) {
    final double w = size.width;
    final double h = size.height;
    final RRect track = RRect.fromRectAndRadius(Rect.fromLTWH(0, h * 0.18, w, h * 0.64), Radius.circular(h * 0.32));
    final Paint p = Paint();
    p.shader = LinearGradient(colors: <Color>[withA(accent, 0.20), withA(Colors.black, 0.55), withA(accent, 0.20)]).createShader(Offset.zero & size);
    canvas.drawRRect(track, p);
    p.shader = null;
    final Paint sp = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 2
      ..color = withA(accent, 0.8);
    canvas.drawRRect(track, sp);
    // ticks
    sp
      ..strokeWidth = 1.2
      ..color = withA(Colors.white, 0.25);
    for (int i = -5; i <= 5; i++) {
      final double x = w / 2 + i * (w * 0.8 / 10);
      canvas.drawLine(Offset(x, h * 0.40), Offset(x, h * 0.60), sp);
    }
    drawText(canvas, '<', Offset(h * 0.30, h * 0.5), _ts(h * 0.34, withA(accent, v < -0.1 ? 1.0 : 0.55), weight: FontWeight.w900));
    drawText(canvas, '>', Offset(w - h * 0.30, h * 0.5), _ts(h * 0.34, withA(accent, v > 0.1 ? 1.0 : 0.55), weight: FontWeight.w900));
    drawText(canvas, 'STEER', Offset(w / 2, h * 0.07), _ts(h * 0.12, withA(Colors.white, 0.55), spacing: 3));
    final double kx = w / 2 + v * (w / 2 - h * 0.45);
    final double kr = h * 0.31;
    drawGlow(canvas, Offset(kx, h * 0.5), kr * 2.0, accent, 0.5 + 0.3 * v.abs());
    p.shader = RadialGradient(colors: <Color>[withA(Colors.white, 0.95), accent]).createShader(Rect.fromCircle(center: Offset(kx, h * 0.5), radius: kr));
    canvas.drawCircle(Offset(kx, h * 0.5), kr, p);
    p.shader = null;
    sp
      ..strokeWidth = 2
      ..color = Colors.white;
    canvas.drawCircle(Offset(kx, h * 0.5), kr, sp);
  }

  @override
  bool shouldRepaint(covariant _PadPainter old) => old.v != v || old.accent != accent;
}

class _RibPainter extends CustomPainter {
  final Color color;
  _RibPainter(this.color);
  @override
  void paint(Canvas canvas, Size size) {
    final Paint p = Paint()
      ..strokeWidth = 2
      ..color = withA(color, 0.22);
    for (double y = 12; y < size.height - 6; y += 11) {
      canvas.drawLine(Offset(10, y), Offset(size.width - 10, y), p);
    }
  }

  @override
  bool shouldRepaint(covariant _RibPainter old) => old.color != color;
}

class PedalButton extends StatefulWidget {
  final String label;
  final String sub;
  final IconData icon;
  final Color color;
  final double width;
  final double height;
  final ValueChanged<bool> onChanged;
  const PedalButton({
    super.key,
    required this.label,
    required this.sub,
    required this.icon,
    required this.color,
    required this.width,
    required this.height,
    required this.onChanged,
  });
  @override
  State<PedalButton> createState() => _PedalButtonState();
}

class _PedalButtonState extends State<PedalButton> {
  bool down = false;

  void _set(bool v) {
    if (down == v) return;
    setState(() => down = v);
    widget.onChanged(v);
  }

  @override
  void dispose() {
    widget.onChanged(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    final Color c = widget.color;
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedContainer(
        duration: const Duration(milliseconds: 60),
        width: widget.width,
        height: widget.height,
        transform: Matrix4.translationValues(0, down ? 4 : 0, 0),
        decoration: BoxDecoration(
          borderRadius: BorderRadius.circular(16),
          gradient: LinearGradient(
            begin: Alignment.topCenter,
            end: Alignment.bottomCenter,
            colors: <Color>[withA(c, down ? 0.75 : 0.30), withA(Colors.black, 0.65)],
          ),
          border: Border.all(color: withA(c, 0.95), width: down ? 2.6 : 1.8),
          boxShadow: <BoxShadow>[BoxShadow(color: withA(c, down ? 0.75 : 0.30), blurRadius: down ? 26 : 12)],
        ),
        child: Stack(alignment: Alignment.center, children: <Widget>[
          Positioned.fill(child: CustomPaint(painter: _RibPainter(c))),
          Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
            Icon(widget.icon, color: down ? Colors.white : c, size: widget.width * 0.38),
            const SizedBox(height: 4),
            Text(widget.label,
                style: TextStyle(color: down ? Colors.white : c, fontWeight: FontWeight.w900, fontSize: widget.width * 0.19, letterSpacing: 1.4)),
            if (widget.sub.isNotEmpty)
              Text(widget.sub, style: TextStyle(color: withA(c, 0.8), fontWeight: FontWeight.w800, fontSize: widget.width * 0.14, letterSpacing: 1.2)),
          ]),
        ]),
      ),
    );
  }
}

class NitroButton extends StatefulWidget {
  final GameEngine engine;
  final double size;
  final ValueChanged<bool> onChanged;
  const NitroButton({super.key, required this.engine, required this.size, required this.onChanged});
  @override
  State<NitroButton> createState() => _NitroButtonState();
}

class _NitroButtonState extends State<NitroButton> {
  bool down = false;

  void _set(bool v) {
    if (down == v) return;
    setState(() => down = v);
    widget.onChanged(v);
  }

  @override
  void dispose() {
    widget.onChanged(false);
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Listener(
      behavior: HitTestBehavior.opaque,
      onPointerDown: (_) => _set(true),
      onPointerUp: (_) => _set(false),
      onPointerCancel: (_) => _set(false),
      child: AnimatedBuilder(
        animation: widget.engine,
        builder: (BuildContext context, Widget? child) {
          return SizedBox(
            width: widget.size,
            height: widget.size,
            child: CustomPaint(
              painter: _NitroPainter(widget.engine.nitroFrac, widget.engine.nitroActive, down, widget.engine.clock),
              child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
                  Icon(Icons.bolt, size: widget.size * 0.36, color: down ? Colors.white : Neon.cyan),
                  Text('NITRO',
                      style: TextStyle(color: down ? Colors.white : Neon.cyan, fontWeight: FontWeight.w900, fontSize: widget.size * 0.14, letterSpacing: 1.2)),
                ]),
              ),
            ),
          );
        },
      ),
    );
  }
}

class _NitroPainter extends CustomPainter {
  final double frac;
  final bool active;
  final bool down;
  final double clock;
  _NitroPainter(this.frac, this.active, this.down, this.clock);

  @override
  void paint(Canvas canvas, Size size) {
    final Offset c = size.center(Offset.zero);
    final double r = size.width / 2 - 4;
    final Paint p = Paint();
    if (active) {
      drawGlow(canvas, c, r * (1.5 + 0.1 * math.sin(clock * 30)), Neon.blue, 0.9);
    }
    p.shader = RadialGradient(colors: <Color>[withA(Neon.blue, down ? 0.8 : 0.35), withA(Colors.black, 0.75)]).createShader(Rect.fromCircle(center: c, radius: r));
    canvas.drawCircle(c, r, p);
    p.shader = null;
    final Paint sp = Paint()
      ..style = PaintingStyle.stroke
      ..strokeWidth = 5
      ..color = withA(Colors.white, 0.12);
    canvas.drawCircle(c, r, sp);
    sp
      ..strokeCap = StrokeCap.round
      ..color = frac < 0.2 ? Neon.red : Neon.cyan;
    canvas.drawArc(Rect.fromCircle(center: c, radius: r), -math.pi / 2, math.pi * 2 * frac, false, sp);
  }

  @override
  bool shouldRepaint(covariant _NitroPainter old) => true;
}

// ---------------------------------------------------------------------------
// HUD OVERLAY
// ---------------------------------------------------------------------------

class HudOverlay extends StatelessWidget {
  final GameEngine engine;
  final Color modeColor;
  const HudOverlay({super.key, required this.engine, required this.modeColor});

  Widget _label(String t, Color c, double size, {FontWeight w = FontWeight.w900, double spacing = 1.2}) {
    return Text(
      t,
      style: TextStyle(
        color: c,
        fontSize: size,
        fontWeight: w,
        letterSpacing: spacing,
        decoration: TextDecoration.none,
        shadows: <Shadow>[Shadow(color: withA(c, 0.7), blurRadius: 10), const Shadow(color: Colors.black, blurRadius: 3)],
      ),
    );
  }

  Widget _bar(double frac, Color c, double width) {
    return Container(
      width: width,
      height: 6,
      decoration: BoxDecoration(color: withA(Colors.white, 0.12), borderRadius: BorderRadius.circular(3)),
      alignment: Alignment.centerLeft,
      child: FractionallySizedBox(
        widthFactor: cl(frac, 0, 1),
        child: Container(
          decoration: BoxDecoration(
            color: c,
            borderRadius: BorderRadius.circular(3),
            boxShadow: <BoxShadow>[BoxShadow(color: withA(c, 0.7), blurRadius: 6)],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    return LayoutBuilder(builder: (BuildContext context, BoxConstraints cons) {
      final double w = cons.maxWidth;
      final double h = cons.maxHeight;
      return ValueListenableBuilder<int>(
        valueListenable: engine.hudTick,
        builder: (BuildContext context, int _, Widget? child) {
          final GameEngine e = engine;
          final Color hullC = e.hull < 35 ? Neon.red : (e.hull < 65 ? Neon.orange : Neon.green);
          final List<Widget> kids = <Widget>[];

          // left block: cash + distance + hull
          kids.add(Positioned(
            left: w * 0.108,
            top: 8,
            child: Column(crossAxisAlignment: CrossAxisAlignment.start, children: <Widget>[
              _label('\$ ${fmtInt(e.cash.round())}', Neon.yellow, 22),
              const SizedBox(height: 2),
              _label('${(e.distance / 180000.0).toStringAsFixed(2)} KM', Neon.white, 12, w: FontWeight.w700),
              const SizedBox(height: 5),
              Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
                _label('HULL', hullC, 9),
                const SizedBox(width: 5),
                _bar(e.hull / 100, hullC, 80),
              ]),
            ]),
          ));

          // right block: mode specific
          final List<Widget> right = <Widget>[];
          switch (e.mode) {
            case GameMode.endless:
              right.add(_label('ENDLESS', Neon.cyan, 11, spacing: 3));
              right.add(_label('x${e.multiplier} COMBO', e.streak > 0 ? Neon.magenta : withA(Colors.white, 0.5), 18));
              right.add(_label('NEAR MISSES ${e.nearMisses}', Neon.white, 10, w: FontWeight.w700));
              break;
            case GameMode.timeAttack:
              right.add(_label('STAGE ${e.stageIndex + 1}/4', Neon.yellow, 11, spacing: 3));
              right.add(_label(fmtTime(e.timeLeft), e.timeLeft < 10 ? Neon.red : Neon.white, 24));
              right.add(const SizedBox(height: 3));
              right.add(_bar(e.stageProgress, Neon.green, 96));
              right.add(const SizedBox(height: 2));
              right.add(_label('GATE ${(math.max(0, e.nextCheckpointDist - e.distance) / 180000.0).toStringAsFixed(2)} KM', Neon.green, 10, w: FontWeight.w700));
              break;
            case GameMode.policeEscape:
              right.add(_label('ESCAPE IN', Neon.red, 11, spacing: 3));
              right.add(_label(fmtTime(e.escapeLeft), Neon.white, 22));
              right.add(const SizedBox(height: 3));
              right.add(Row(mainAxisSize: MainAxisSize.min, children: <Widget>[
                _label('BUST', e.bust > 60 ? Neon.red : Neon.orange, 9),
                const SizedBox(width: 5),
                _bar(e.bust / 100, e.bust > 60 ? Neon.red : Neon.orange, 90),
              ]));
              right.add(const SizedBox(height: 2));
              right.add(_label('${e.policeCount} UNITS', Neon.blue, 10, w: FontWeight.w700));
              break;
          }
          kids.add(Positioned(
            right: w * 0.108 + 52,
            top: 8,
            child: Column(crossAxisAlignment: CrossAxisAlignment.end, children: right),
          ));

          // combo timer under the mirror
          if (e.streak >= 1 && e.comboTimer > 0) {
            kids.add(Positioned(
              top: h * 0.205,
              left: 0,
              right: 0,
              child: Center(
                child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
                  _label('COMBO x${e.multiplier}  (${e.streak})', e.multiplier >= 5 ? Neon.magenta : Neon.cyan, 13, spacing: 2),
                  const SizedBox(height: 2),
                  _bar(e.comboTimer / 3.8, e.multiplier >= 5 ? Neon.magenta : Neon.cyan, 110),
                ]),
              ),
            ));
          }

          // popups
          kids.add(Positioned(
            top: h * 0.29,
            left: 0,
            right: 0,
            child: Column(
              mainAxisSize: MainAxisSize.min,
              children: e.popups.map((Popup p) {
                final double op = cl(p.life / (p.maxLife * 0.45), 0, 1);
                return Opacity(
                  opacity: op,
                  child: Padding(
                    padding: const EdgeInsets.only(bottom: 2),
                    child: _label(p.text, p.color, p.size, spacing: 1.5),
                  ),
                );
              }).toList(),
            ),
          ));

          // status flags
          if (e.drifting) {
            kids.add(Positioned(left: w * 0.12, top: h * 0.30, child: _label('DRIFT  +NITRO', Neon.orange, 16, spacing: 2)));
          }
          if (e.boxedIn && !e.finished && ((e.clock * 5) % 1.0) > 0.3) {
            kids.add(Positioned(
              top: h * 0.205,
              left: 0,
              right: 0,
              child: Center(child: _label('!! BOXED IN !!', Neon.red, 24, spacing: 4)),
            ));
          }
          if (e.offroad && !e.finished) {
            kids.add(Positioned(right: w * 0.12, top: h * 0.30, child: _label('OFF ROAD', Neon.orange, 14, spacing: 2)));
          }
          if (e.nitroActive) {
            kids.add(Positioned(right: w * 0.12, top: h * 0.38, child: _label('NITRO ACTIVE', Neon.blue, 14, spacing: 2)));
          }
          // countdown
          if (e.countdown > 0) {
            final String t = e.goFlag > 0 ? '${e.goFlag}' : 'GO';
            kids.add(Positioned.fill(
              child: Center(
                child: Padding(
                  padding: EdgeInsets.only(bottom: h * 0.22),
                  child: _label(t, e.goFlag > 0 ? Neon.cyan : Neon.green, 74, spacing: 4),
                ),
              ),
            ));
          }
          return Stack(children: kids);
        },
      );
    });
  }
}

// ---------------------------------------------------------------------------
// RESULTS OVERLAY
// ---------------------------------------------------------------------------

class ResultsOverlay extends StatelessWidget {
  final RunResult result;
  final bool newBest;
  final VoidCallback onRetry;
  final VoidCallback onGarage;
  final VoidCallback onMenu;
  const ResultsOverlay({
    super.key,
    required this.result,
    required this.newBest,
    required this.onRetry,
    required this.onGarage,
    required this.onMenu,
  });

  Widget _stat(String k, String v, Color c) {
    return Container(
      width: 118,
      padding: const EdgeInsets.symmetric(vertical: 8, horizontal: 8),
      decoration: BoxDecoration(
        color: withA(Colors.white, 0.05),
        borderRadius: BorderRadius.circular(10),
        border: Border.all(color: withA(c, 0.5)),
      ),
      child: Column(children: <Widget>[
        Text(k, style: TextStyle(color: withA(Colors.white, 0.55), fontSize: 9, letterSpacing: 1.2, fontWeight: FontWeight.w800)),
        const SizedBox(height: 3),
        Text(v, style: TextStyle(color: c, fontSize: 16, fontWeight: FontWeight.w900)),
      ]),
    );
  }

  @override
  Widget build(BuildContext context) {
    final Color tc = result.victory ? Neon.green : Neon.red;
    return Positioned.fill(
      child: Container(
        color: withA(Colors.black, 0.78),
        alignment: Alignment.center,
        child: SingleChildScrollView(
          child: Container(
            width: 440,
            padding: const EdgeInsets.all(18),
            decoration: neonBox(tc, glow: 0.4, radius: 20),
            child: Column(mainAxisSize: MainAxisSize.min, children: <Widget>[
              Text(result.title, style: TextStyle(fontSize: 30, fontWeight: FontWeight.w900, letterSpacing: 5, color: tc)),
              const SizedBox(height: 4),
              Text(result.subtitle, textAlign: TextAlign.center, style: TextStyle(color: withA(Colors.white, 0.7), fontSize: 12)),
              const SizedBox(height: 12),
              Text('+\$${fmtInt(result.cash)}', style: const TextStyle(fontSize: 34, fontWeight: FontWeight.w900, color: Neon.yellow)),
              if (newBest)
                const Padding(
                  padding: EdgeInsets.only(top: 2),
                  child: Text('NEW PERSONAL BEST!', style: TextStyle(color: Neon.magenta, fontWeight: FontWeight.w900, letterSpacing: 3, fontSize: 12)),
                ),
              const SizedBox(height: 12),
              Wrap(spacing: 8, runSpacing: 8, alignment: WrapAlignment.center, children: <Widget>[
                _stat('DISTANCE', '${result.km.toStringAsFixed(2)} km', Neon.cyan),
                _stat('NEAR MISSES', '${result.nearMisses}', Neon.magenta),
                _stat('BEST COMBO', '${result.bestCombo}', Neon.yellow),
                _stat('TOP SPEED', '${result.topKmh.round()} km/h', Neon.orange),
                _stat('TIME', fmtTime(result.seconds), Neon.green),
              ]),
              const SizedBox(height: 16),
              Wrap(spacing: 10, runSpacing: 8, alignment: WrapAlignment.center, children: <Widget>[
                NeonButton(label: 'RETRY', icon: Icons.refresh, color: Neon.green, filled: true, onTap: onRetry),
                NeonButton(label: 'GARAGE', icon: Icons.build, color: Neon.magenta, onTap: onGarage),
                NeonButton(label: 'MENU', icon: Icons.home, color: Neon.cyan, onTap: onMenu),
              ]),
            ]),
          ),
        ),
      ),
    );
  }
}
