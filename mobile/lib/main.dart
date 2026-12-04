import 'dart:async';
import 'package:flutter/foundation.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'models/obstacle.dart';
import 'services/api_service.dart';
import 'services/offline_queue.dart';
import 'services/privacy_service.dart';
import 'services/report_guard.dart';
import 'screens/map_screen.dart';
import 'screens/more_screen.dart';

void main() {
  runZonedGuarded(() {
    WidgetsFlutterBinding.ensureInitialized();
    FlutterError.onError = (details) {
      FlutterError.presentError(details);
    };
    runApp(const EngelsizAdimApp());
  }, (error, stack) {
    debugPrint('Yakalanmayan hata: $error');
  });
}

class EngelsizAdimApp extends StatelessWidget {
  const EngelsizAdimApp({super.key});

  @override
  Widget build(BuildContext context) {
    return MaterialApp(
      title: 'Engelsiz Adım',
      debugShowCheckedModeBanner: false,
      theme: ThemeData(
        colorScheme: ColorScheme.fromSeed(seedColor: Colors.teal),
        useMaterial3: true,
      ),
      home: const HomeScreen(),
    );
  }
}

enum UserMode { explore, alert }

enum LocState { unknown, ok, serviceOff, denied, deniedForever }

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> with WidgetsBindingObserver {
  final ApiService _api = ApiService();
  final FlutterTts _tts = FlutterTts();
  final OfflineQueue _queue = OfflineQueue();

  StreamSubscription<Position>? _posSub;
  Timer? _retryTimer;

  UserMode? _mode;
  LocState _loc = LocState.unknown;
  bool _isHealthy = false;
  bool _isOfflineCache = false;
  bool _isLoading = false;
  bool _refreshing = false;
  bool _flushing = false;
  bool _inBackground = false;
  bool _voiceEnabled = true;
  bool _vibrationEnabled = true;
  bool _hideExpiredTemporary = true;
  bool _onlyTrusted = false;
  bool _highContrast = false;
  bool _statusWarn = false;
  int _sessionReports = 0;
  int _sessionVerifications = 0;
  String? _statusMessage;
  String? _lastAlertMessage;
  DateTime? _lastSyncedAt;

  List<Obstacle> _obstacles = [];
  List<Obstacle> _cachedObstacles = [];
  final Map<int, double> _distancesM = {};
  final Map<int, double> _previousDistancesM = {};
  final Map<int, DateTime> _lastAlertAt = {};
  final Map<int, DateTime> _temporaryObservedAt = {};

  double _lat = 37.4601;
  double _lon = 30.5901;
  double _fetchLat = 37.4601;
  double _fetchLon = 30.5901;
  double _radiusM = 500;
  double _alertThresholdM = 20;
  final double _minTrustThreshold = 0.25;
  final Duration _alertCooldown = const Duration(seconds: 25);
  final Duration _temporaryTtl = const Duration(hours: 24);

  final List<double> _radiusOptionsM = [250, 500, 1000];
  final List<double> _thresholdOptionsM = [15, 20, 35];

  String? _filterType;
  final List<String> _obstacleTypes = [
    'broken_sidewalk',
    'parked_car',
    'missing_ramp',
    'construction',
  ];

  bool get _alertMode => _mode == UserMode.alert;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addObserver(this);
    _bootstrap();
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _posSub?.cancel();
    _retryTimer?.cancel();
    _tts.stop();
    super.dispose();
  }

  // ---------------------------------------------------------------- yaşam döngüsü

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    if (state == AppLifecycleState.resumed) {
      if (_inBackground) {
        _inBackground = false;
        _startPositionStream();
        _updateLocationOnce().then((_) => _refreshAll(silent: true));
      }
    } else if (state == AppLifecycleState.paused ||
        state == AppLifecycleState.hidden ||
        state == AppLifecycleState.detached) {
      // Arka planda GPS ve yenilemeyi durdur (pil tasarrufu).
      _inBackground = true;
      _posSub?.cancel();
      _posSub = null;
      _tts.stop();
    }
  }

  Future<void> _bootstrap() async {
    await _loadPrefs();
    await _queue.load();
    await _ensureConsent();
    await _initTts();
    if (_mode == null && mounted) {
      await _askMode();
    }
    await _updateLocationOnce();
    _startPositionStream();
    await _refreshAll();
    _retryTimer = Timer.periodic(const Duration(seconds: 30), (_) {
      if (!mounted || _inBackground) return;
      if (!_isHealthy || _queue.length > 0) {
        _refreshAll(silent: true);
      }
    });
  }

  // ---------------------------------------------------------------- ayarlar

  Future<void> _ensureConsent() async {
    if (await PrivacyService.hasConsent() || !mounted) return;
    final accepted = await showDialog<bool>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Gizlilik ve Konum'),
        content: const SingleChildScrollView(
          child: Text(PrivacyService.summary),
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.of(ctx).pop(false),
            child: const Text('Reddet ve Çık'),
          ),
          FilledButton(
            onPressed: () => Navigator.of(ctx).pop(true),
            child: const Text('Kabul Et'),
          ),
        ],
      ),
    );
    if (accepted == true) {
      await PrivacyService.setConsent(true);
    } else {
      SystemNavigator.pop();
    }
  }

  void _openMap() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MapScreen(
          api: _api,
          lat: _lat,
          lon: _lon,
          radiusM: _radiusM,
          obstacles: List<Obstacle>.of(_obstacles),
          typeLabel: _typeLabel,
          highContrast: _highContrast,
          voiceEnabled: _voiceEnabled,
        ),
      ),
    );
  }

  void _openMore() {
    Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => MoreScreen(lat: _lat, lon: _lon),
      ),
    );
  }

  Future<void> _loadPrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final modeStr = prefs.getString('mode');
      final radius = prefs.getDouble('radius');
      final threshold = prefs.getDouble('threshold');
      if (!mounted) return;
      setState(() {
        if (modeStr == 'alert') _mode = UserMode.alert;
        if (modeStr == 'explore') _mode = UserMode.explore;
        _highContrast = prefs.getBool('contrast') ?? false;
        _voiceEnabled = prefs.getBool('voice') ?? true;
        _vibrationEnabled = prefs.getBool('vibration') ?? true;
        _hideExpiredTemporary = prefs.getBool('hideExpired') ?? true;
        if (radius != null && _radiusOptionsM.contains(radius)) {
          _radiusM = radius;
        }
        if (threshold != null && _thresholdOptionsM.contains(threshold)) {
          _alertThresholdM = threshold;
        }
      });
    } catch (_) {}
  }

  Future<void> _savePrefs() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('mode', _alertMode ? 'alert' : 'explore');
      await prefs.setBool('contrast', _highContrast);
      await prefs.setBool('voice', _voiceEnabled);
      await prefs.setBool('vibration', _vibrationEnabled);
      await prefs.setBool('hideExpired', _hideExpiredTemporary);
      await prefs.setDouble('radius', _radiusM);
      await prefs.setDouble('threshold', _alertThresholdM);
    } catch (_) {}
  }

  Future<void> _askMode() async {
    final picked = await showDialog<UserMode>(
      context: context,
      barrierDismissible: false,
      builder: (ctx) => AlertDialog(
        title: const Text('Nasıl kullanmak istersin?'),
        content: SingleChildScrollView(
          child: Column(
            mainAxisSize: MainAxisSize.min,
            children: [
              ListTile(
                leading: const Icon(Icons.explore),
                title: const Text('Keşfet & Bildir'),
                subtitle: const Text(
                    'Sessiz mod. Engelleri listede/haritada gör, bildir ve teyit et.'),
                onTap: () => Navigator.of(ctx).pop(UserMode.explore),
              ),
              const Divider(),
              ListTile(
                leading: const Icon(Icons.record_voice_over),
                title: const Text('Sesli & Titreşimli Uyarı'),
                subtitle: const Text(
                    'Engele yaklaşınca sesli okuma ve titreşim (erişilebilirlik).'),
                onTap: () => Navigator.of(ctx).pop(UserMode.alert),
              ),
            ],
          ),
        ),
      ),
    );
    await _setMode(picked ?? UserMode.explore, speak: false);
  }

  Future<void> _setMode(UserMode mode, {bool speak = true}) async {
    if (!mounted) return;
    setState(() => _mode = mode);
    await _savePrefs();
    _startPositionStream();
    if (mode == UserMode.alert && speak) {
      _speak('Sesli uyarı modu açıldı.');
    } else if (mode == UserMode.explore) {
      _tts.stop();
    }
  }

  // ---------------------------------------------------------------- ses / titreşim

  Future<void> _initTts() async {
    try {
      await _tts.setLanguage('tr-TR');
      await _tts.setSpeechRate(0.5);
      await _tts.setPitch(1.0);
    } catch (_) {}
  }

  Future<void> _speak(String text) async {
    if (!_voiceEnabled) return;
    try {
      await _tts.stop();
      await _tts.speak(text);
    } catch (_) {}
  }

  Future<void> _vibrateAlert() async {
    if (!_vibrationEnabled) return;
    try {
      await HapticFeedback.vibrate();
    } catch (_) {}
  }

  // ---------------------------------------------------------------- konum

  void _setLoc(LocState s) {
    if (!mounted) return;
    if (_loc != s) setState(() => _loc = s);
  }

  Future<bool> _ensureLocation() async {
    try {
      if (!await Geolocator.isLocationServiceEnabled()) {
        _setLoc(LocState.serviceOff);
        return false;
      }
      var p = await Geolocator.checkPermission();
      if (p == LocationPermission.denied) {
        p = await Geolocator.requestPermission();
      }
      if (p == LocationPermission.denied) {
        _setLoc(LocState.denied);
        return false;
      }
      if (p == LocationPermission.deniedForever) {
        _setLoc(LocState.deniedForever);
        return false;
      }
      _setLoc(LocState.ok);
      return true;
    } catch (_) {
      _setLoc(LocState.unknown);
      return false;
    }
  }

  Future<bool> _updateLocationOnce() async {
    if (!await _ensureLocation()) return false;
    try {
      final p = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          timeLimit: Duration(seconds: 10),
        ),
      );
      _applyPosition(p.latitude, p.longitude);
      return true;
    } catch (_) {
      return false;
    }
  }

  void _applyPosition(double lat, double lon) {
    if (!mounted) return;
    setState(() {
      _lat = lat;
      _lon = lon;
      _recalculateDistances();
    });
  }

  /// Pil dostu konum akışı: yalnızca belli bir mesafe hareket edilince tetiklenir.
  /// Hareketsizken GPS olay üretmez; arka planda tamamen durdurulur.
  void _startPositionStream() {
    _posSub?.cancel();
    _posSub = null;
    if (_loc != LocState.ok || _inBackground) return;
    final settings = LocationSettings(
      accuracy: _alertMode ? LocationAccuracy.high : LocationAccuracy.medium,
      distanceFilter: _alertMode ? 8 : 25,
    );
    try {
      _posSub = Geolocator.getPositionStream(locationSettings: settings).listen(
        _onPosition,
        onError: (_) {},
      );
    } catch (_) {}
  }

  void _onPosition(Position p) {
    if (!mounted || _inBackground) return;
    final moved =
        Geolocator.distanceBetween(_lat, _lon, p.latitude, p.longitude);
    if (moved < 5) return; // anlamsız değişimde yeniden çizme
    _applyPosition(p.latitude, p.longitude);
    _announceNearbyObstacles();
    final sinceFetch = Geolocator.distanceBetween(
        _fetchLat, _fetchLon, p.latitude, p.longitude);
    if (sinceFetch > _radiusM / 3 && !_refreshing) {
      _refreshAll(silent: true);
    }
  }

  Future<void> _openLocationHelp() async {
    try {
      if (_loc == LocState.serviceOff) {
        await Geolocator.openLocationSettings();
      } else if (_loc == LocState.deniedForever) {
        await Geolocator.openAppSettings();
      } else {
        await _updateLocationOnce();
        _startPositionStream();
      }
    } catch (_) {}
  }

  // ---------------------------------------------------------------- mesafe / güven

  double _distanceFor(Obstacle item) {
    final cached = _distancesM[item.id];
    if (cached != null) return cached;
    return Geolocator.distanceBetween(
        _lat, _lon, item.latitude, item.longitude);
  }

  void _recalculateDistances() {
    if (_distancesM.isNotEmpty) {
      _previousDistancesM
        ..clear()
        ..addAll(_distancesM);
    }
    final next = <int, double>{};
    for (final item in _obstacles) {
      next[item.id] = Geolocator.distanceBetween(
          _lat, _lon, item.latitude, item.longitude);
    }
    final sorted = List<Obstacle>.from(_obstacles)
      ..sort((a, b) => (next[a.id] ?? 0).compareTo(next[b.id] ?? 0));
    _distancesM
      ..clear()
      ..addAll(next);
    _obstacles = sorted;
  }

  String _approachTrend(int id) {
    final c = _distancesM[id];
    final p = _previousDistancesM[id];
    if (c == null || p == null) return 'Sabit';
    final d = c - p;
    if (d < -1.0) return 'Yaklaşıyorsun';
    if (d > 1.0) return 'Uzaklaşıyorsun';
    return 'Sabit';
  }

  double _priorityScore(Obstacle item) {
    final dist = _distanceFor(item);
    final near = dist <= _alertThresholdM ? 1000.0 : 0.0;
    final approaching = _approachTrend(item.id) == 'Yaklaşıyorsun' ? 50.0 : 0.0;
    return near + approaching + item.trustScore * 20.0 - dist;
  }

  void _syncTemporaryLifecycles(DateTime now) {
    final ids = _obstacles.map((e) => e.id).toSet();
    _temporaryObservedAt.removeWhere((id, _) => !ids.contains(id));
    for (final item in _obstacles) {
      if (item.isTemporary) {
        _temporaryObservedAt.putIfAbsent(item.id, () => now);
      } else {
        _temporaryObservedAt.remove(item.id);
      }
    }
  }

  bool _isExpiredTemporary(Obstacle item, DateTime now) {
    if (!item.isTemporary) return false;
    final s = item.status.toLowerCase();
    if (s == 'expired' || s == 'cleared') return true;
    final observed = _temporaryObservedAt[item.id];
    if (observed == null) return false;
    return now.difference(observed) >= _temporaryTtl;
  }

  String _ttlSummary(Obstacle item, DateTime now) {
    if (!item.isTemporary) return 'Kalıcı';
    if (_isExpiredTemporary(item, now)) return 'Süresi doldu';
    final observed = _temporaryObservedAt[item.id];
    if (observed == null) return 'Geçici';
    final remaining = _temporaryTtl - now.difference(observed);
    return 'Geçici (${remaining.inHours}s ${remaining.inMinutes.remainder(60)}dk kaldı)';
  }

  String _trustLabel(double t) {
    if (t >= 0.75) return 'Yüksek güven';
    if (t >= _minTrustThreshold) return 'Orta güven';
    return 'Düşük güven';
  }

  String _formatTime(DateTime? dt) {
    if (dt == null) return 'Henüz yok';
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    return '$hh:$mm';
  }

  String _typeLabel(String type) {
    switch (type) {
      case 'broken_sidewalk':
        return 'Kırık Kaldırım';
      case 'parked_car':
        return 'Park İhlali';
      case 'missing_ramp':
        return 'Rampa Eksikliği';
      case 'construction':
        return 'Yol Çalışması';
      default:
        return type;
    }
  }

  String _outcomeLabel(String o) {
    switch (o) {
      case 'still_there':
        return 'Hâlâ Orada';
      case 'cleared':
        return 'Engel Kalktı';
      default:
        return o;
    }
  }

  List<Obstacle> get _visibleObstacles {
    final now = DateTime.now();
    final list = _obstacles.where((item) {
      if (_filterType != null && item.obstacleType != _filterType) {
        return false;
      }
      if (_hideExpiredTemporary && _isExpiredTemporary(item, now)) {
        return false;
      }
      if (_onlyTrusted && item.trustScore < _minTrustThreshold) {
        return false;
      }
      return true;
    }).toList();
    list.sort((a, b) => _priorityScore(b).compareTo(_priorityScore(a)));
    return list;
  }

  // ---------------------------------------------------------------- uyarı (yalnızca uyarı modu)

  Future<void> _announceNearbyObstacles() async {
    if (!_alertMode || _inBackground) return;
    final now = DateTime.now();
    _lastAlertAt.removeWhere(
      (id, _) =>
          (_distancesM[id] ?? (_alertThresholdM + 1)) > (_alertThresholdM * 2),
    );
    for (final item in _visibleObstacles) {
      if (item.trustScore < _minTrustThreshold) continue;
      final dist = _distanceFor(item);
      if (dist > _alertThresholdM) continue;
      final last = _lastAlertAt[item.id];
      if (last != null && now.difference(last) < _alertCooldown) continue;
      _lastAlertAt[item.id] = now;
      await _vibrateAlert();
      final trend = _approachTrend(item.id) == 'Yaklaşıyorsun'
          ? 'Yaklaşıyorsun, '
          : '';
      final message =
          'Dikkat, $trend${dist.round()} metre ileride ${_typeLabel(item.obstacleType)} var.';
      if (mounted) setState(() => _lastAlertMessage = message);
      await _speak(message);
      break;
    }
  }

  // ---------------------------------------------------------------- veri / senkronizasyon

  void _setStatus(String? msg, {bool warn = false}) {
    if (!mounted) return;
    setState(() {
      _statusMessage = msg;
      _statusWarn = warn;
    });
  }

  Future<void> _refreshAll({bool silent = false}) async {
    if (_refreshing) return;
    _refreshing = true;
    if (!silent && mounted) {
      setState(() => _isLoading = true);
    }
    try {
      var healthy = false;
      try {
        healthy = await _api.checkHealth();
      } catch (_) {
        healthy = false;
      }
      if (healthy) {
        await _flushQueue();
      }
      final items = await _api.fetchNearby(
        lat: _lat,
        lon: _lon,
        radiusM: _radiusM,
      );
      if (!mounted) return;
      final now = DateTime.now();
      _cachedObstacles = List<Obstacle>.from(items);
      _lastSyncedAt = now;
      _fetchLat = _lat;
      _fetchLon = _lon;
      setState(() {
        _isHealthy = true;
        _isOfflineCache = false;
        _obstacles = items;
        _syncTemporaryLifecycles(now);
        _recalculateDistances();
      });
      await _announceNearbyObstacles();
    } catch (_) {
      if (!mounted) return;
      setState(() {
        _isHealthy = false;
        _isOfflineCache = _cachedObstacles.isNotEmpty;
        if (_isOfflineCache) {
          _obstacles = List<Obstacle>.from(_cachedObstacles);
          _recalculateDistances();
        }
      });
    } finally {
      _refreshing = false;
      if (mounted && _isLoading) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<int> _flushQueue() async {
    if (_flushing || _queue.length == 0) return 0;
    _flushing = true;
    var sent = 0;
    try {
      for (final a in _queue.items) {
        try {
          if (a.kind == 'report') {
            await _api.createObstacle(
              obstacleType: a.data['type'] as String,
              latitude: (a.data['lat'] as num).toDouble(),
              longitude: (a.data['lon'] as num).toDouble(),
              isTemporary: a.data['temp'] as bool,
              description: a.data['desc'] as String?,
            );
          } else {
            await _api.verifyObstacle(
              obstacleId: (a.data['id'] as num).toInt(),
              outcome: a.data['outcome'] as String,
            );
          }
          await _queue.remove(a);
          sent++;
        } catch (_) {
          a.attempts++;
          if (a.attempts >= 20) {
            await _queue.remove(a);
          } else {
            await _queue.save();
          }
          break;
        }
      }
    } finally {
      _flushing = false;
    }
    if (sent > 0 && mounted) {
      setState(() {});
      _setStatus('$sent bekleyen işlem gönderildi.');
    }
    return sent;
  }

  Future<void> _submitObstacle(
    String type, {
    String? description,
    bool temporary = false,
  }) async {
    if (_isLoading) return;
    final blocked = ReportGuard.check(type, _lat, _lon);
    if (blocked != null) {
      _setStatus(blocked, warn: true);
      return;
    }
    setState(() => _isLoading = true);
    _setStatus(null);
    final gotFix = await _updateLocationOnce();
    final eff = temporary || type == 'parked_car' || type == 'construction';
    final desc =
        (description == null || description.trim().isEmpty) ? null : description.trim();
    try {
      await _api.createObstacle(
        obstacleType: type,
        latitude: _lat,
        longitude: _lon,
        isTemporary: eff,
        description: desc,
      );
      if (mounted) _sessionReports++;
      _setStatus(
          '${_typeLabel(type)} bildirildi${gotFix ? '' : ' (son bilinen konum)'}. Teşekkürler!');
      await _refreshAll(silent: true);
    } catch (_) {
      await _queue.add(PendingAction(kind: 'report', data: {
        'type': type,
        'lat': _lat,
        'lon': _lon,
        'temp': eff,
        'desc': desc,
      }));
      _setStatus(
          'İnternet yok: bildirimin cihaza kaydedildi, bağlantı gelince otomatik gönderilecek.',
          warn: true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  Future<void> _sendVerify(int id, String outcome) async {
    if (_isLoading) return;
    setState(() => _isLoading = true);
    _setStatus(null);
    try {
      await _api.verifyObstacle(obstacleId: id, outcome: outcome);
      if (mounted) _sessionVerifications++;
      _setStatus('Teyit kaydedildi: ${_outcomeLabel(outcome)}.');
      await _refreshAll(silent: true);
    } catch (_) {
      await _queue.add(PendingAction(
        kind: 'verify',
        data: {'id': id, 'outcome': outcome},
      ));
      _setStatus(
          'İnternet yok: teyidin cihaza kaydedildi, bağlantı gelince gönderilecek.',
          warn: true);
    } finally {
      if (mounted) setState(() => _isLoading = false);
    }
  }

  // ---------------------------------------------------------------- alt sayfalar

  Future<void> _openDetailSheet() async {
    final result = await showModalBottomSheet<Map<String, dynamic>>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => _DetailSheet(
        types: _obstacleTypes,
        typeLabel: _typeLabel,
      ),
    );
    if (result == null) return;
    await _submitObstacle(
      result['type'] as String,
      description: result['desc'] as String?,
      temporary: result['temp'] as bool,
    );
  }

  Future<void> _openSettingsSheet() async {
    await showModalBottomSheet<void>(
      context: context,
      isScrollControlled: true,
      useSafeArea: true,
      builder: (ctx) => StatefulBuilder(
        builder: (ctx, setSheet) {
          void both(VoidCallback fn) {
            setState(fn);
            setSheet(() {});
            _savePrefs();
          }

          return SingleChildScrollView(
            padding: const EdgeInsets.all(16),
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text('Ayarlar', style: Theme.of(ctx).textTheme.titleLarge),
                const SizedBox(height: 12),
                const Text('Tarama yarıçapı',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: _radiusOptionsM
                      .map((r) => ChoiceChip(
                            label: Text('${r.toInt()} m'),
                            selected: _radiusM == r,
                            onSelected: (_) {
                              both(() => _radiusM = r);
                              _refreshAll(silent: true);
                            },
                          ))
                      .toList(),
                ),
                const SizedBox(height: 12),
                const Text('Uyarı yakınlık eşiği',
                    style: TextStyle(fontWeight: FontWeight.bold)),
                const SizedBox(height: 6),
                Wrap(
                  spacing: 8,
                  children: _thresholdOptionsM
                      .map((t) => ChoiceChip(
                            label: Text('${t.toInt()} m'),
                            selected: _alertThresholdM == t,
                            onSelected: (_) =>
                                both(() => _alertThresholdM = t),
                          ))
                      .toList(),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Sesli okuma (uyarı modu)'),
                  value: _voiceEnabled,
                  onChanged: (v) => both(() => _voiceEnabled = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Titreşim (uyarı modu)'),
                  value: _vibrationEnabled,
                  onChanged: (v) => both(() => _vibrationEnabled = v),
                ),
                SwitchListTile(
                  contentPadding: EdgeInsets.zero,
                  title: const Text('Süresi dolan geçici engelleri gizle'),
                  value: _hideExpiredTemporary,
                  onChanged: (v) => both(() => _hideExpiredTemporary = v),
                ),
                const SizedBox(height: 8),
                Text(
                  'Oturum: $_sessionReports bildirim • $_sessionVerifications teyit • '
                  'Bekleyen: ${_queue.length}\n'
                  'Son senkron: ${_formatTime(_lastSyncedAt)}',
                  style: Theme.of(ctx).textTheme.bodySmall,
                ),
              ],
            ),
          );
        },
      ),
    );
  }

  // ---------------------------------------------------------------- arayüz parçaları

  Widget _banner({
    required IconData icon,
    required String text,
    String? actionLabel,
    VoidCallback? onAction,
  }) {
    return Card(
      margin: const EdgeInsets.only(top: 8),
      color: _highContrast ? const Color(0xFF3B2300) : Colors.amber.shade100,
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 8, 8),
        child: Row(
          children: [
            Icon(icon,
                color: _highContrast ? Colors.amber : Colors.amber.shade900),
            const SizedBox(width: 8),
            Expanded(
              child: Text(
                text,
                style: TextStyle(
                  color: _highContrast ? Colors.white : Colors.black87,
                ),
              ),
            ),
            if (actionLabel != null)
              TextButton(onPressed: onAction, child: Text(actionLabel)),
          ],
        ),
      ),
    );
  }

  Widget _buildHeader(List<Obstacle> visible) {
    final nearest = visible.isEmpty
        ? null
        : visible.map(_distanceFor).reduce((a, b) => a < b ? a : b);
    final nearbyCount =
        visible.where((e) => _distanceFor(e) <= _alertThresholdM).length;

    String locText;
    switch (_loc) {
      case LocState.ok:
        locText = 'Konum aktif';
        break;
      case LocState.serviceOff:
        locText = 'Konum servisi kapalı';
        break;
      case LocState.denied:
        locText = 'Konum izni verilmedi';
        break;
      case LocState.deniedForever:
        locText = 'Konum izni kapalı';
        break;
      default:
        locText = 'Konum aranıyor';
    }

    return Column(
      crossAxisAlignment: CrossAxisAlignment.start,
      children: [
        Row(
          children: [
            Icon(
              _loc == LocState.ok ? Icons.my_location : Icons.location_off,
              size: 18,
            ),
            const SizedBox(width: 6),
            Expanded(
              child: Text(
                '$locText • ${visible.length} engel'
                '${nearest == null ? '' : ' • en yakın ${nearest.toStringAsFixed(0)} m'}'
                '${nearbyCount > 0 ? ' • $nearbyCount çok yakın' : ''}',
                style: const TextStyle(fontWeight: FontWeight.w600),
              ),
            ),
          ],
        ),
        const SizedBox(height: 8),
        SizedBox(
          width: double.infinity,
          child: SegmentedButton<UserMode>(
            showSelectedIcon: false,
            segments: const [
              ButtonSegment(
                value: UserMode.explore,
                icon: Icon(Icons.explore),
                label: Text('Keşfet & Bildir'),
              ),
              ButtonSegment(
                value: UserMode.alert,
                icon: Icon(Icons.record_voice_over),
                label: Text('Sesli Uyarı'),
              ),
            ],
            selected: {_mode ?? UserMode.explore},
            onSelectionChanged: (s) => _setMode(s.first),
          ),
        ),
        if (!_isHealthy)
          _banner(
            icon: _isOfflineCache ? Icons.cloud_off : Icons.wifi_off,
            text: _queue.length > 0
                ? 'Şu an çevrimdışısın. ${_queue.length} işlem bekliyor, bağlantı gelince gönderilecek.'
                : (_isOfflineCache
                    ? 'Çevrimdışısın, son kaydedilen liste gösteriliyor (${_formatTime(_lastSyncedAt)}).'
                    : 'Sunucuya şu an ulaşılamıyor.'),
            actionLabel: 'Tekrar Dene',
            onAction: _isLoading ? null : () => _refreshAll(),
          ),
        if (_loc == LocState.serviceOff ||
            _loc == LocState.denied ||
            _loc == LocState.deniedForever)
          _banner(
            icon: Icons.location_off,
            text: _loc == LocState.serviceOff
                ? 'Yakındaki engelleri görmek için konumu aç.'
                : (_loc == LocState.denied
                    ? 'Yakındaki engelleri görmek için konum izni gerekli.'
                    : 'Konum izni kapalı. Ayarlardan izin verebilirsin.'),
            actionLabel: _loc == LocState.denied ? 'İzin Ver' : 'Ayarlar',
            onAction: _openLocationHelp,
          ),
        if (_alertMode && _lastAlertMessage != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Row(
              children: [
                Expanded(
                  child: Text(
                    'Son uyarı: $_lastAlertMessage',
                    style: Theme.of(context)
                        .textTheme
                        .bodySmall
                        ?.copyWith(fontWeight: FontWeight.w600),
                  ),
                ),
                IconButton(
                  tooltip: 'Son Uyarıyı Tekrar Oku',
                  icon: const Icon(Icons.replay),
                  onPressed: () {
                    _vibrateAlert();
                    _speak(_lastAlertMessage!);
                  },
                ),
              ],
            ),
          ),
        const SizedBox(height: 8),
        SingleChildScrollView(
          scrollDirection: Axis.horizontal,
          child: Row(
            children: [
              ChoiceChip(
                label: const Text('Tümü'),
                selected: _filterType == null,
                onSelected: (_) => setState(() => _filterType = null),
              ),
              const SizedBox(width: 8),
              ..._obstacleTypes.map(
                (type) => Padding(
                  padding: const EdgeInsets.only(right: 8),
                  child: ChoiceChip(
                    label: Text(_typeLabel(type)),
                    selected: _filterType == type,
                    onSelected: (_) => setState(
                        () => _filterType = _filterType == type ? null : type),
                  ),
                ),
              ),
              FilterChip(
                label: const Text('Güvenilir'),
                selected: _onlyTrusted,
                onSelected: (v) => setState(() => _onlyTrusted = v),
              ),
            ],
          ),
        ),
        if (_statusMessage != null)
          Padding(
            padding: const EdgeInsets.only(top: 8),
            child: Text(
              _statusMessage!,
              style: TextStyle(
                color: _statusWarn
                    ? (_highContrast ? Colors.amber : Colors.amber.shade900)
                    : (_highContrast ? Colors.tealAccent : Colors.teal.shade800),
              ),
            ),
          ),
        const SizedBox(height: 8),
      ],
    );
  }

  Widget _buildObstacleCard(Obstacle item, DateTime now) {
    final dist = _distanceFor(item);
    final isNear = dist <= _alertThresholdM;
    final isExpired = _isExpiredTemporary(item, now);
    final trend = _approachTrend(item.id);
    final Color? color = isExpired
        ? (_highContrast ? const Color(0xFF262626) : Colors.grey.shade200)
        : (isNear
            ? (_highContrast ? const Color(0xFF3B2300) : Colors.orange.shade50)
            : (_highContrast ? const Color(0xFF1A1A1A) : null));

    return Card(
      margin: const EdgeInsets.only(bottom: 10),
      color: color,
      child: Padding(
        padding: const EdgeInsets.all(12),
        child: Column(
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Row(
              children: [
                Expanded(
                  child: Text(
                    _typeLabel(item.obstacleType),
                    style: const TextStyle(
                        fontWeight: FontWeight.bold, fontSize: 16),
                  ),
                ),
                if (isNear && !isExpired)
                  const Icon(Icons.warning_amber_rounded, color: Colors.orange),
              ],
            ),
            if (item.description != null &&
                item.description!.trim().isNotEmpty) ...[
              const SizedBox(height: 4),
              Text(item.description!),
            ],
            const SizedBox(height: 4),
            Text(
              '${dist.toStringAsFixed(0)} m • $trend • ${_trustLabel(item.trustScore)} • ${_ttlSummary(item, now)}',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            const SizedBox(height: 8),
            Wrap(
              spacing: 8,
              children: [
                FilledButton.tonal(
                  onPressed:
                      _isLoading ? null : () => _sendVerify(item.id, 'still_there'),
                  child: const Text('Hâlâ Orada'),
                ),
                OutlinedButton(
                  onPressed:
                      _isLoading ? null : () => _sendVerify(item.id, 'cleared'),
                  child: const Text('Kalkmış'),
                ),
              ],
            ),
          ],
        ),
      ),
    );
  }

  Widget _buildQuickBar() {
    return Material(
      elevation: 8,
      color: _highContrast ? const Color(0xFF1A1A1A) : null,
      child: SafeArea(
        top: false,
        child: Padding(
          padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
          child: Column(
            mainAxisSize: MainAxisSize.min,
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              const Text('Hızlı Bildirim',
                  style: TextStyle(fontWeight: FontWeight.bold)),
              const SizedBox(height: 6),
              Wrap(
                spacing: 8,
                runSpacing: 6,
                children: [
                  ..._obstacleTypes.map(
                    (type) => FilledButton.tonal(
                      onPressed: _isLoading ? null : () => _submitObstacle(type),
                      child: Text(_typeLabel(type)),
                    ),
                  ),
                  TextButton.icon(
                    onPressed: _isLoading ? null : _openDetailSheet,
                    icon: const Icon(Icons.edit_note),
                    label: const Text('Detaylı'),
                  ),
                ],
              ),
            ],
          ),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final visible = _visibleObstacles;
    final base = Theme.of(context);

    return Theme(
      data: base.copyWith(
        scaffoldBackgroundColor: _highContrast ? Colors.black : null,
        colorScheme: _highContrast
            ? base.colorScheme.copyWith(
                brightness: Brightness.dark,
                primary: Colors.amber,
                onPrimary: Colors.black,
                surface: const Color(0xFF1A1A1A),
                onSurface: Colors.white,
              )
            : base.colorScheme,
        textTheme: base.textTheme.apply(
          bodyColor: _highContrast ? Colors.white : null,
          displayColor: _highContrast ? Colors.white : null,
          fontSizeFactor: _highContrast ? 1.12 : 1.0,
        ),
      ),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Engelsiz Adım'),
          actions: [
            IconButton(
              tooltip: 'Harita',
              icon: const Icon(Icons.map),
              onPressed: _openMap,
            ),
            IconButton(
              tooltip: 'Acil Durum ve Gizlilik',
              icon: const Icon(Icons.sos),
              onPressed: _openMore,
            ),
            IconButton(
              tooltip: _highContrast
                  ? 'Yüksek Kontrastı Kapat'
                  : 'Yüksek Kontrastı Aç',
              icon: Icon(
                  _highContrast ? Icons.contrast : Icons.accessibility_new),
              onPressed: () {
                setState(() => _highContrast = !_highContrast);
                _savePrefs();
              },
            ),
            IconButton(
              tooltip: 'Yenile',
              icon: const Icon(Icons.refresh),
              onPressed: _isLoading
                  ? null
                  : () async {
                      await _updateLocationOnce();
                      await _refreshAll();
                    },
            ),
            IconButton(
              tooltip: 'Ayarlar',
              icon: const Icon(Icons.tune),
              onPressed: _openSettingsSheet,
            ),
          ],
        ),
        body: SafeArea(
          bottom: false,
          child: RefreshIndicator(
            onRefresh: () async {
              await _updateLocationOnce();
              await _refreshAll(silent: true);
            },
            child: CustomScrollView(
              physics: const AlwaysScrollableScrollPhysics(),
              slivers: [
                SliverPadding(
                  padding: const EdgeInsets.fromLTRB(16, 12, 16, 0),
                  sliver: SliverToBoxAdapter(child: _buildHeader(visible)),
                ),
                if (_isLoading)
                  const SliverToBoxAdapter(child: LinearProgressIndicator()),
                if (visible.isEmpty)
                  const SliverFillRemaining(
                    hasScrollBody: false,
                    child: Center(
                      child: Padding(
                        padding: EdgeInsets.all(24),
                        child: Text(
                          'Yakında listelenecek engel yok. Bir engel görürsen aşağıdan bildirebilirsin.',
                          textAlign: TextAlign.center,
                        ),
                      ),
                    ),
                  )
                else
                  SliverPadding(
                    padding: const EdgeInsets.fromLTRB(16, 0, 16, 16),
                    sliver: SliverList(
                      delegate: SliverChildBuilderDelegate(
                        (context, index) =>
                            _buildObstacleCard(visible[index], now),
                        childCount: visible.length,
                      ),
                    ),
                  ),
              ],
            ),
          ),
        ),
        bottomNavigationBar: _buildQuickBar(),
      ),
    );
  }
}

/// Klavye açılınca taşmayan detaylı bildirim formu.
class _DetailSheet extends StatefulWidget {
  const _DetailSheet({required this.types, required this.typeLabel});

  final List<String> types;
  final String Function(String type) typeLabel;

  @override
  State<_DetailSheet> createState() => _DetailSheetState();
}

class _DetailSheetState extends State<_DetailSheet> {
  final TextEditingController _desc = TextEditingController();
  late String _type;
  bool _temporary = false;

  @override
  void initState() {
    super.initState();
    _type = widget.types.first;
  }

  @override
  void dispose() {
    _desc.dispose();
    super.dispose();
  }

  @override
  Widget build(BuildContext context) {
    return Padding(
      padding: EdgeInsets.only(bottom: MediaQuery.of(context).viewInsets.bottom),
      child: SingleChildScrollView(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text('Detaylı Bildirim',
                style: Theme.of(context).textTheme.titleLarge),
            const SizedBox(height: 12),
            DropdownButtonFormField<String>(
              initialValue: _type,
              decoration: const InputDecoration(
                labelText: 'Engel Tipi',
                border: OutlineInputBorder(),
              ),
              items: widget.types
                  .map((t) => DropdownMenuItem<String>(
                        value: t,
                        child: Text(widget.typeLabel(t)),
                      ))
                  .toList(),
              onChanged: (v) {
                if (v != null) setState(() => _type = v);
              },
            ),
            const SizedBox(height: 10),
            TextField(
              controller: _desc,
              maxLines: 2,
              textInputAction: TextInputAction.done,
              decoration: const InputDecoration(
                labelText: 'Açıklama (opsiyonel)',
                border: OutlineInputBorder(),
              ),
            ),
            SwitchListTile(
              contentPadding: EdgeInsets.zero,
              title: const Text('Geçici engel'),
              value: _temporary,
              onChanged: (v) => setState(() => _temporary = v),
            ),
            FilledButton.icon(
              icon: const Icon(Icons.send),
              label: const Text('Kaydet'),
              onPressed: () => Navigator.of(context).pop(<String, dynamic>{
                'type': _type,
                'desc': _desc.text,
                'temp': _temporary,
              }),
            ),
          ],
        ),
      ),
    );
  }
}