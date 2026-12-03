import 'dart:async';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'models/obstacle.dart';
import 'services/api_service.dart';

void main() {
  runApp(const EngelsizAdimApp());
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

class HomeScreen extends StatefulWidget {
  const HomeScreen({super.key});

  @override
  State<HomeScreen> createState() => _HomeScreenState();
}

class _HomeScreenState extends State<HomeScreen> {
  final ApiService _api = ApiService();
  final FlutterTts _tts = FlutterTts();
  final TextEditingController _descController = TextEditingController();

  Timer? _trackingTimer;

  bool _isHealthy = false;
  bool _isOfflineCache = false;
  bool _isLoading = false;
  bool _isLocating = false;
  bool _isTemporary = false;
  bool _refreshLocationOnSubmit = true;
  bool _voiceEnabled = true;
  bool _vibrationEnabled = true;
  bool _hideExpiredTemporary = true;
  bool _onlyTrustedObstacles = false;
  bool _liveTrackingEnabled = false;
  bool _highContrastMode = false;
  int _sessionReportsCount = 0;
  int _sessionVerificationsCount = 0;
  String? _lastAlertMessage;
  String? _statusMessage;
  String? _locationStatus;
  DateTime? _lastSyncedAt;
  List<Obstacle> _obstacles = [];
  List<Obstacle> _cachedObstacles = [];
  final List<String> _alertHistory = [];
  final Map<int, double> _distancesM = {};
  final Map<int, double> _previousDistancesM = {};
  final Map<int, DateTime> _lastAlertAt = {};
  final Map<int, DateTime> _temporaryObservedAt = {};

  double _lat = 37.4601;
  double _lon = 30.5901;
  double _radiusM = 500;
  double _alertThresholdM = 20;
  final double _minTrustThreshold = 0.25;
  final Duration _alertCooldown = const Duration(seconds: 25);
  final Duration _temporaryTtl = const Duration(hours: 24);
  final Duration _trackingInterval = const Duration(seconds: 10);

  final List<double> _radiusOptionsM = [250, 500, 1000];
  final List<double> _thresholdOptionsM = [15, 20, 35];

  String _selectedType = 'broken_sidewalk';
  String? _filterType;
  final List<String> _obstacleTypes = [
    'broken_sidewalk',
    'parked_car',
    'missing_ramp',
    'construction',
  ];

  @override
  void initState() {
    super.initState();
    _initTts();
    _initScreen();
  }

  @override
  void dispose() {
    _trackingTimer?.cancel();
    _tts.stop();
    _descController.dispose();
    super.dispose();
  }

  void _resetFiltersAndMessages() {
    setState(() {
      _filterType = null;
      _onlyTrustedObstacles = false;
      _hideExpiredTemporary = true;
      _statusMessage = null;
      _locationStatus = null;
    });
  }

  void _setLiveTracking(bool enabled) {
    _trackingTimer?.cancel();
    setState(() => _liveTrackingEnabled = enabled);
    if (enabled) {
      _trackingTimer = Timer.periodic(_trackingInterval, (_) {
        if (!mounted || _isLoading || _isLocating) return;
        _fetchCurrentLocation(refreshAfter: false);
      });
    }
  }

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

  bool _canTriggerAlert(int obstacleId, DateTime now) {
    final last = _lastAlertAt[obstacleId];
    if (last == null) return true;
    return now.difference(last) >= _alertCooldown;
  }

  String _approachTrend(int obstacleId) {
    final current = _distancesM[obstacleId];
    final previous = _previousDistancesM[obstacleId];
    if (current == null || previous == null) return 'Sabit';
    final diff = current - previous;
    if (diff < -1.0) return 'Yaklaşıyorsun';
    if (diff > 1.0) return 'Uzaklaşıyorsun';
    return 'Sabit';
  }

  double _priorityScore(Obstacle item) {
    final dist = _distanceFor(item);
    final nearBonus = dist <= _alertThresholdM ? 1000.0 : 0.0;
    final approachingBonus = _approachTrend(item.id) == 'Yaklaşıyorsun' ? 50.0 : 0.0;
    final trustBonus = item.trustScore * 20.0;
    return nearBonus + approachingBonus + trustBonus - dist;
  }

  void _syncTemporaryLifecycles(DateTime now) {
    final activeIds = _obstacles.map((item) => item.id).toSet();
    _temporaryObservedAt.removeWhere((id, _) => !activeIds.contains(id));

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
    final statusLower = item.status.toLowerCase();
    if (statusLower == 'expired' || statusLower == 'cleared') return true;
    final observed = _temporaryObservedAt[item.id];
    if (observed == null) return false;
    return now.difference(observed) >= _temporaryTtl;
  }

  String _ttlSummary(Obstacle item, DateTime now) {
    if (!item.isTemporary) return 'Kalıcı';
    if (_isExpiredTemporary(item, now)) return 'Süresi Doldu';
    final observed = _temporaryObservedAt[item.id];
    if (observed == null) return 'Geçici (Ömür: ${_temporaryTtl.inHours} sa)';
    final remaining = _temporaryTtl - now.difference(observed);
    final hours = remaining.inHours;
    final minutes = remaining.inMinutes.remainder(60);
    return 'Geçici (${hours}s ${minutes}dk kaldı)';
  }

  String _trustLabel(double trustScore) {
    if (trustScore >= 0.75) return 'Yüksek Güven';
    if (trustScore >= _minTrustThreshold) return 'Orta Güven';
    return 'Düşük Güven';
  }

  double _previewTrustAfter(double current, String outcome) {
    final delta = outcome == 'still_there' ? 0.15 : -0.25;
    return (current + delta).clamp(0.0, 1.0);
  }

  String _formatSyncTime(DateTime? dt) {
    if (dt == null) return 'Henüz yok';
    final hh = dt.hour.toString().padLeft(2, '0');
    final mm = dt.minute.toString().padLeft(2, '0');
    final ss = dt.second.toString().padLeft(2, '0');
    return '$hh:$mm:$ss';
  }

  List<Obstacle> get _visibleObstacles {
    final now = DateTime.now();
    final filtered = _obstacles.where((item) {
      if (_filterType != null && item.obstacleType != _filterType) {
        return false;
      }
      if (_hideExpiredTemporary && _isExpiredTemporary(item, now)) {
        return false;
      }
      if (_onlyTrustedObstacles && item.trustScore < _minTrustThreshold) {
        return false;
      }
      return true;
    }).toList();
    filtered.sort((a, b) => _priorityScore(b).compareTo(_priorityScore(a)));
    return filtered;
  }

  Future<void> _announceNearbyObstacles() async {
    final now = DateTime.now();
    _lastAlertAt.removeWhere(
      (id, _) => (_distancesM[id] ?? (_alertThresholdM + 1)) > (_alertThresholdM * 2),
    );

    for (final item in _visibleObstacles) {
      if (item.trustScore < _minTrustThreshold) continue;
      final dist = _distanceFor(item);
      if (dist <= _alertThresholdM && _canTriggerAlert(item.id, now)) {
        _lastAlertAt[item.id] = now;
        await _vibrateAlert();
        final meters = dist.round();
        final trend = _approachTrend(item.id);
        final trendText = trend == 'Yaklaşıyorsun' ? 'Yaklaşıyorsun, ' : '';
        final message =
            'Dikkat, ${trendText}$meters metre ileride ${_typeLabel(item.obstacleType)} var.';
        if (mounted) {
          setState(() {
            _lastAlertMessage = message;
            _alertHistory.insert(0, '${_formatSyncTime(now)} • $message');
            if (_alertHistory.length > 5) {
              _alertHistory.removeLast();
            }
          });
        }
        await _speak(message);
        break;
      }
    }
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

  String _outcomeLabel(String outcome) {
    switch (outcome) {
      case 'still_there':
        return 'Hâlâ Orada';
      case 'cleared':
        return 'Engel Kalktı';
      default:
        return outcome;
    }
  }

  double _distanceFor(Obstacle item) {
    if (_distancesM.containsKey(item.id)) {
      return _distancesM[item.id]!;
    }
    return Geolocator.distanceBetween(
      _lat,
      _lon,
      item.latitude,
      item.longitude,
    );
  }

  void _recalculateDistances() {
    if (_distancesM.isNotEmpty) {
      _previousDistancesM
        ..clear()
        ..addAll(_distancesM);
    }
    final nextMap = <int, double>{};
    for (final item in _obstacles) {
      nextMap[item.id] = Geolocator.distanceBetween(
        _lat,
        _lon,
        item.latitude,
        item.longitude,
      );
    }
    final sorted = List<Obstacle>.from(_obstacles)
      ..sort((a, b) => (nextMap[a.id] ?? 0).compareTo(nextMap[b.id] ?? 0));
    _distancesM
      ..clear()
      ..addAll(nextMap);
    _obstacles = sorted;
  }

  Future<void> _initScreen() async {
    await _fetchCurrentLocation(refreshAfter: false);
    await _refreshAll();
  }

  Future<void> _fetchCurrentLocation({bool refreshAfter = true}) async {
    setState(() {
      _isLocating = true;
      _locationStatus = null;
    });

    try {
      final serviceEnabled = await Geolocator.isLocationServiceEnabled();
      if (!serviceEnabled) {
        if (mounted) {
          setState(() {
            _locationStatus = 'Konum servisi kapalı; varsayılan konum kullanılıyor.';
            _recalculateDistances();
          });
          await _announceNearbyObstacles();
        }
        return;
      }

      var permission = await Geolocator.checkPermission();
      if (permission == LocationPermission.denied) {
        permission = await Geolocator.requestPermission();
      }

      if (permission == LocationPermission.denied) {
        if (mounted) {
          setState(() {
            _locationStatus = 'Konum izni reddedildi; varsayılan konum kullanılıyor.';
            _recalculateDistances();
          });
          await _announceNearbyObstacles();
        }
        return;
      }

      if (permission == LocationPermission.deniedForever) {
        if (mounted) {
          setState(() {
            _locationStatus = 'Konum izni kalıcı reddedildi; ayarlardan izin verin.';
            _recalculateDistances();
          });
          await _announceNearbyObstacles();
        }
        return;
      }

      final position = await Geolocator.getCurrentPosition(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
        ),
      );

      if (mounted) {
        setState(() {
          _lat = position.latitude;
          _lon = position.longitude;
          _locationStatus = 'Canlı GPS konumu alındı.';
          _recalculateDistances();
        });
        await _announceNearbyObstacles();
      }

      if (refreshAfter) {
        await _refreshAll();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _locationStatus = 'GPS alınamadı: $e';
          _recalculateDistances();
        });
        await _announceNearbyObstacles();
      }
    } finally {
      if (mounted) {
        setState(() => _isLocating = false);
      }
    }
  }

  Future<void> _refreshAll() async {
    setState(() {
      _isLoading = true;
      _statusMessage = null;
    });

    try {
      final healthy = await _api.checkHealth();
      final items = await _api.fetchNearby(
        lat: _lat,
        lon: _lon,
        radiusM: _radiusM,
      );
      if (mounted) {
        final now = DateTime.now();
        _cachedObstacles = List<Obstacle>.from(items);
        _lastSyncedAt = now;
        setState(() {
          _isHealthy = healthy;
          _isOfflineCache = false;
          _obstacles = items;
          _syncTemporaryLifecycles(now);
          _recalculateDistances();
        });
        await _announceNearbyObstacles();
      }
    } catch (e) {
      if (mounted) {
        final hasCache = _cachedObstacles.isNotEmpty;
        setState(() {
          _isHealthy = false;
          _isOfflineCache = hasCache;
          if (hasCache) {
            _obstacles = List<Obstacle>.from(_cachedObstacles);
            _recalculateDistances();
            _statusMessage =
                'Sunucuya ulaşılamadı; son önbellek gösteriliyor (${_formatSyncTime(_lastSyncedAt)}).';
          } else {
            _statusMessage = 'Bağlantı hatası (önbellek boş): $e';
          }
        });
        if (hasCache) {
          await _announceNearbyObstacles();
        }
      }
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _submitObstacle({String? overrideType}) async {
    final typeToSend = overrideType ?? _selectedType;
    setState(() {
      _selectedType = typeToSend;
      _isLoading = true;
      _statusMessage = null;
    });

    if (_refreshLocationOnSubmit) {
      await _fetchCurrentLocation(refreshAfter: false);
    }

    final trimmedDesc = _descController.text.trim();
    final effectiveTemporary =
        _isTemporary || typeToSend == 'parked_car' || typeToSend == 'construction';

    try {
      await _api.createObstacle(
        obstacleType: typeToSend,
        latitude: _lat,
        longitude: _lon,
        isTemporary: effectiveTemporary,
        description: trimmedDesc.isEmpty ? null : trimmedDesc,
      );
      _descController.clear();
      await _refreshAll();
      if (mounted) {
        setState(() {
          _sessionReportsCount += 1;
          _statusMessage =
              'PostgreSQL kaydı tamam (${_typeLabel(typeToSend)} • ${_lat.toStringAsFixed(5)}, ${_lon.toStringAsFixed(5)}).';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _statusMessage =
              'Bağlantı kesintisi nedeniyle kayıt gönderilemedi (POST /obstacles): $e';
        });
      }
    }
  }

  Future<void> _sendVerify(int obstacleId, String outcome) async {
    setState(() {
      _isLoading = true;
      _statusMessage = null;
    });

    try {
      await _api.verifyObstacle(obstacleId: obstacleId, outcome: outcome);
      await _refreshAll();
      if (mounted) {
        setState(() {
          _sessionVerificationsCount += 1;
          _statusMessage = 'Teyit kaydedildi: ${_outcomeLabel(outcome)}.';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _statusMessage =
              'Bağlantı kesintisi nedeniyle teyit iletilemedi: $e';
        });
      }
    }
  }

  Future<void> _openVerifyScreen({Obstacle? initialObstacle}) async {
    final candidates = _visibleObstacles;
    if (candidates.isEmpty) return;

    await Navigator.of(context).push(
      MaterialPageRoute<void>(
        builder: (_) => VerifyScreen(
          obstacles: candidates,
          initialObstacleId: initialObstacle?.id,
          typeLabel: _typeLabel,
          distanceFor: _distanceFor,
          alertThresholdM: _alertThresholdM,
          trustLabel: _trustLabel,
          previewTrustAfter: _previewTrustAfter,
          highContrastMode: _highContrastMode,
          onVerify: (obstacleId, outcome) => _sendVerify(obstacleId, outcome),
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final now = DateTime.now();
    final visibleList = _visibleObstacles;
    final expiredCount = _obstacles
        .where((item) => _isExpiredTemporary(item, now))
        .length;
    final lowTrustCount = _obstacles
        .where((item) => item.trustScore < _minTrustThreshold)
        .length;
    final highTrustCount = _obstacles
        .where((item) => item.trustScore >= 0.75)
        .length;
    final nearbyCount = visibleList
        .where((item) => _distanceFor(item) <= _alertThresholdM)
        .length;
    final nearestDist = visibleList.isEmpty
        ? null
        : visibleList
            .map(_distanceFor)
            .reduce((a, b) => a < b ? a : b);

    final bgColor = _highContrastMode ? Colors.black : null;
    final fgColor = _highContrastMode ? Colors.white : null;
    final cardColor = _highContrastMode ? const Color(0xFF1A1A1A) : null;
    final nearCardColor =
        _highContrastMode ? const Color(0xFF3B2300) : Colors.orange.shade50;
    final expiredCardColor =
        _highContrastMode ? const Color(0xFF262626) : Colors.grey.shade200;

    return Theme(
      data: Theme.of(context).copyWith(
        scaffoldBackgroundColor: bgColor,
        colorScheme: _highContrastMode
            ? Theme.of(context).colorScheme.copyWith(
                  brightness: Brightness.dark,
                  primary: Colors.amber,
                  onPrimary: Colors.black,
                  surface: const Color(0xFF1A1A1A),
                  onSurface: Colors.white,
                )
            : Theme.of(context).colorScheme,
        textTheme: Theme.of(context).textTheme.apply(
              bodyColor: fgColor,
              displayColor: fgColor,
              fontSizeFactor: _highContrastMode ? 1.12 : 1.0,
            ),
      ),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Engelsiz Adım — 30. Gün'),
          actions: [
            IconButton(
              onPressed: _resetFiltersAndMessages,
              icon: const Icon(Icons.filter_alt_off),
              tooltip: 'Filtreleri Sıfırla',
            ),
            IconButton(
              onPressed: _lastAlertMessage == null
                  ? null
                  : () {
                      _vibrateAlert();
                      _speak(_lastAlertMessage!);
                    },
              icon: const Icon(Icons.replay),
              tooltip: 'Son Uyarıyı Tekrar Oku',
            ),
            IconButton(
              onPressed: () {
                final next = !_highContrastMode;
                setState(() => _highContrastMode = next);
                if (next && _voiceEnabled) {
                  _speak('Yüksek kontrast modu açıldı.');
                }
              },
              icon: Icon(
                _highContrastMode ? Icons.contrast : Icons.accessibility_new,
              ),
              tooltip: _highContrastMode
                  ? 'Yüksek Kontrastı Kapat'
                  : 'Yüksek Kontrastı Aç',
            ),
            IconButton(
              onPressed: () => _setLiveTracking(!_liveTrackingEnabled),
              icon: Icon(
                _liveTrackingEnabled ? Icons.radar : Icons.location_searching,
              ),
              tooltip: _liveTrackingEnabled
                  ? 'Canlı Takibi Kapat (${_trackingInterval.inSeconds}sn)'
                  : 'Canlı Takibi Aç (${_trackingInterval.inSeconds}sn)',
            ),
            IconButton(
              onPressed:
                  visibleList.isEmpty ? null : () => _openVerifyScreen(),
              icon: const Icon(Icons.fact_check),
              tooltip: 'Teyit Ekranı',
            ),
            IconButton(
              onPressed: () {
                setState(() => _vibrationEnabled = !_vibrationEnabled);
                if (_vibrationEnabled) {
                  _vibrateAlert();
                }
              },
              icon: Icon(
                _vibrationEnabled ? Icons.vibration : Icons.mobile_off,
              ),
              tooltip: _vibrationEnabled ? 'Titreşimi Kapat' : 'Titreşimi Aç',
            ),
            IconButton(
              onPressed: () {
                final next = !_voiceEnabled;
                setState(() => _voiceEnabled = next);
                if (next) {
                  _speak('Sesli uyarı aktif.');
                } else {
                  _tts.stop();
                }
              },
              icon: Icon(_voiceEnabled ? Icons.volume_up : Icons.volume_off),
              tooltip: _voiceEnabled ? 'Sesli Uyarıyı Kapat' : 'Sesli Uyarıyı Aç',
            ),
            IconButton(
              onPressed: (_isLoading || _isLocating)
                  ? null
                  : () => _fetchCurrentLocation(refreshAfter: true),
              icon: const Icon(Icons.my_location),
              tooltip: 'Konumu Güncelle',
            ),
            IconButton(
              onPressed: _isLoading ? null : _refreshAll,
              icon: const Icon(Icons.refresh),
              tooltip: 'Yenile',
            ),
          ],
        ),
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.start,
            children: [
              Row(
                children: [
                  Icon(
                    _isHealthy
                        ? Icons.check_circle
                        : (_isOfflineCache ? Icons.cloud_off : Icons.error),
                    color: _isHealthy
                        ? Colors.green
                        : (_isOfflineCache
                            ? (_highContrastMode ? Colors.amber : Colors.amber.shade800)
                            : (_highContrastMode ? Colors.redAccent : Colors.red)),
                  ),
                  const SizedBox(width: 8),
                  Expanded(
                    child: Text(
                      _isHealthy
                          ? 'Backend & PostgreSQL Bağlı (Son: ${_formatSyncTime(_lastSyncedAt)})'
                          : (_isOfflineCache
                              ? 'Çevrimdışı Önbellek (Son: ${_formatSyncTime(_lastSyncedAt)})'
                              : 'Backend Bağlantısı Yok'),
                      style: const TextStyle(fontWeight: FontWeight.bold),
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 6),
              Text(
                'Enlem: ${_lat.toStringAsFixed(6)} | Boylam: ${_lon.toStringAsFixed(6)} | '
                'Yarıçap: ${_radiusM.toInt()} m | Eşik: ${_alertThresholdM.toInt()} m',
                style: Theme.of(context).textTheme.bodySmall,
              ),
              if (_locationStatus != null) ...[
                const SizedBox(height: 4),
                Text(
                  _locationStatus!,
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              if (_lastAlertMessage != null) ...[
                const SizedBox(height: 4),
                Text(
                  'Son Uyarı: $_lastAlertMessage',
                  style: Theme.of(context).textTheme.bodySmall?.copyWith(
                        fontWeight: FontWeight.w600,
                      ),
                ),
              ],
              const SizedBox(height: 6),
              SingleChildScrollView(
                scrollDirection: Axis.horizontal,
                child: Row(
                  children: [
                    const Text('Yarıçap: '),
                    ..._radiusOptionsM.map(
                      (r) => Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text('${r.toInt()} m'),
                          selected: _radiusM == r,
                          onSelected: _isLoading
                              ? null
                              : (_) async {
                                  setState(() => _radiusM = r);
                                  await _refreshAll();
                                },
                        ),
                      ),
                    ),
                    const SizedBox(width: 8),
                    const Text('Eşik: '),
                    ..._thresholdOptionsM.map(
                      (t) => Padding(
                        padding: const EdgeInsets.only(right: 6),
                        child: ChoiceChip(
                          label: Text('${t.toInt()} m'),
                          selected: _alertThresholdM == t,
                          onSelected: (_) async {
                            setState(() => _alertThresholdM = t);
                            await _announceNearbyObstacles();
                          },
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              const SizedBox(height: 6),
              Card(
                margin: EdgeInsets.zero,
                color: cardColor,
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 12, vertical: 8),
                  child: Text(
                    '30. Gün Özet: Toplam ${_obstacles.length} • En Yakın: ${nearestDist == null ? '-' : '${nearestDist.toStringAsFixed(0)} m'} • '
                    'Yüksek Güven: $highTrustCount • Oturum: $_sessionReportsCount kayıt / $_sessionVerificationsCount teyit',
                    style: Theme.of(context).textTheme.bodySmall?.copyWith(
                          fontWeight: FontWeight.w600,
                        ),
                  ),
                ),
              ),
              if (_alertHistory.isNotEmpty) ...[
                const SizedBox(height: 4),
                Text(
                  'Uyarı Geçmişi (${_alertHistory.length}): ${_alertHistory.first}',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ],
              const SizedBox(height: 6),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  Expanded(
                    child: Text(
                      'Öncelikli Liste: ${visibleList.length} | Yakın (${_alertThresholdM.toInt()} m): $nearbyCount | '
                      'Düşük güven: $lowTrustCount | Geçici dolan: $expiredCount',
                      style: TextStyle(
                        fontWeight: FontWeight.w600,
                        color: nearbyCount > 0
                            ? (_highContrastMode
                                ? Colors.amber
                                : Colors.deepOrange.shade800)
                            : (_highContrastMode
                                ? Colors.tealAccent
                                : Colors.teal.shade800),
                      ),
                    ),
                  ),
                  const SizedBox(width: 8),
                  OutlinedButton.icon(
                    onPressed:
                        visibleList.isEmpty ? null : () => _openVerifyScreen(),
                    icon: const Icon(Icons.fact_check, size: 18),
                    label: const Text('Hâlâ Orada mı?'),
                  ),
                ],
              ),
              const SizedBox(height: 6),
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
                            () => _filterType = _filterType == type ? null : type,
                          ),
                        ),
                      ),
                    ),
                  ],
                ),
              ),
              Row(
                mainAxisAlignment: MainAxisAlignment.spaceBetween,
                children: [
                  TextButton(
                    onPressed: () => setState(
                      () => _onlyTrustedObstacles = !_onlyTrustedObstacles,
                    ),
                    child: Text(
                      _onlyTrustedObstacles
                          ? 'Tüm Güven Puanlarını Göster'
                          : 'Sadece Güvenilir (${_minTrustThreshold.toStringAsFixed(2)}+)',
                    ),
                  ),
                  TextButton(
                    onPressed: () => setState(
                      () => _hideExpiredTemporary = !_hideExpiredTemporary,
                    ),
                    child: Text(
                      _hideExpiredTemporary
                          ? 'Süresi Dolanları Göster'
                          : 'Süresi Dolanları Gizle',
                    ),
                  ),
                ],
              ),
              const SizedBox(height: 4),
              Card(
                margin: EdgeInsets.zero,
                color: cardColor,
                child: Padding(
                  padding: const EdgeInsets.all(12),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      const Text(
                        'Tek Tuşla Hızlı Bildirim',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      Wrap(
                        spacing: 8,
                        runSpacing: 8,
                        children: _obstacleTypes
                            .map(
                              (type) => FilledButton.tonal(
                                onPressed: (_isLoading || _isLocating)
                                    ? null
                                    : () => _submitObstacle(overrideType: type),
                                child: Text(_typeLabel(type)),
                              ),
                            )
                            .toList(),
                      ),
                      const SizedBox(height: 12),
                      const Text(
                        'Detaylı Bildirim Formu',
                        style: TextStyle(fontWeight: FontWeight.bold),
                      ),
                      const SizedBox(height: 8),
                      DropdownButtonFormField<String>(
                        initialValue: _selectedType,
                        decoration: const InputDecoration(
                          labelText: 'Engel Tipi',
                          border: OutlineInputBorder(),
                        ),
                        items: _obstacleTypes
                            .map(
                              (type) => DropdownMenuItem<String>(
                                value: type,
                                child: Text(_typeLabel(type)),
                              ),
                            )
                            .toList(),
                        onChanged: _isLoading
                            ? null
                            : (value) {
                                if (value != null) {
                                  setState(() => _selectedType = value);
                                }
                              },
                      ),
                      const SizedBox(height: 8),
                      TextField(
                        controller: _descController,
                        decoration: const InputDecoration(
                          labelText: 'Açıklama (opsiyonel)',
                          border: OutlineInputBorder(),
                        ),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Kaydetmeden önce GPS tazele'),
                        value: _refreshLocationOnSubmit,
                        onChanged: _isLoading
                            ? null
                            : (value) =>
                                setState(() => _refreshLocationOnSubmit = value),
                      ),
                      SwitchListTile(
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Geçici engel'),
                        value: _isTemporary,
                        onChanged: _isLoading
                            ? null
                            : (value) => setState(() => _isTemporary = value),
                      ),
                      SizedBox(
                        width: double.infinity,
                        child: FilledButton.icon(
                          onPressed: (_isLoading || _isLocating)
                              ? null
                              : () => _submitObstacle(),
                          icon: const Icon(Icons.send),
                          label: const Text('Formdan Kaydet'),
                        ),
                      ),
                    ],
                  ),
                ),
              ),
              if (_statusMessage != null) ...[
                const SizedBox(height: 8),
                Text(
                  _statusMessage!,
                  style: TextStyle(
                    color: _statusMessage!.contains('hatası') ||
                            _statusMessage!.contains('gönderilemedi') ||
                            _statusMessage!.contains('iletilemedi')
                        ? (_highContrastMode ? Colors.redAccent : Colors.red.shade700)
                        : (_isOfflineCache
                            ? (_highContrastMode ? Colors.amber : Colors.amber.shade900)
                            : (_highContrastMode
                                ? Colors.tealAccent
                                : Colors.teal.shade800)),
                  ),
                ),
              ],
              const SizedBox(height: 10),
              if (_isLoading || _isLocating) const LinearProgressIndicator(),
              const SizedBox(height: 8),
              Expanded(
                child: visibleList.isEmpty
                    ? const Center(
                        child: Text('Seçili filtreye uygun engel bulunamadı.'),
                      )
                    : ListView.builder(
                        itemCount: visibleList.length,
                        itemBuilder: (context, index) {
                          final item = visibleList[index];
                          final dist = _distanceFor(item);
                          final isNear = dist <= _alertThresholdM;
                          final isExpired = _isExpiredTemporary(item, now);
                          final isLowTrust = item.trustScore < _minTrustThreshold;
                          final trend = _approachTrend(item.id);
                          return Card(
                            margin: const EdgeInsets.only(bottom: 10),
                            color: isExpired
                                ? expiredCardColor
                                : (isNear ? nearCardColor : cardColor),
                            child: ListTile(
                              onTap: () =>
                                  _openVerifyScreen(initialObstacle: item),
                              title: Text(
                                '#${item.id} • ${_typeLabel(item.obstacleType)}'
                                '${isNear ? ' [YAKIN]' : ''}'
                                '${isLowTrust ? ' [DÜŞÜK GÜVEN]' : ''}'
                                '${isExpired ? ' [SÜRESİ DOLDU]' : ''}',
                                style: const TextStyle(fontWeight: FontWeight.bold),
                              ),
                              subtitle: Column(
                                crossAxisAlignment: CrossAxisAlignment.start,
                                children: [
                                  if (item.description != null)
                                    Text(item.description!),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Mesafe: ${dist.toStringAsFixed(1)} m ($trend) | '
                                    'Güven: ${item.trustScore.toStringAsFixed(2)} (${_trustLabel(item.trustScore)}) | '
                                    '${_ttlSummary(item, now)}',
                                  ),
                                  const SizedBox(height: 4),
                                  Text(
                                    'Durum: ${item.status} | '
                                    'Konum: ${item.latitude.toStringAsFixed(5)}, ${item.longitude.toStringAsFixed(5)}',
                                    style: Theme.of(context).textTheme.bodySmall,
                                  ),
                                  const SizedBox(height: 8),
                                  Wrap(
                                    spacing: 8,
                                    children: [
                                      FilledButton.tonal(
                                        onPressed: _isLoading
                                            ? null
                                            : () => _sendVerify(
                                                item.id, 'still_there'),
                                        child: const Text('Hâlâ Orada'),
                                      ),
                                      OutlinedButton(
                                        onPressed: _isLoading
                                            ? null
                                            : () =>
                                                _sendVerify(item.id, 'cleared'),
                                        child: const Text('Kalkmış'),
                                      ),
                                    ],
                                  ),
                                ],
                              ),
                            ),
                          );
                        },
                      ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}

class VerifyScreen extends StatefulWidget {
  const VerifyScreen({
    super.key,
    required this.obstacles,
    required this.initialObstacleId,
    required this.typeLabel,
    required this.distanceFor,
    required this.alertThresholdM,
    required this.trustLabel,
    required this.previewTrustAfter,
    required this.highContrastMode,
    required this.onVerify,
  });

  final List<Obstacle> obstacles;
  final int? initialObstacleId;
  final String Function(String type) typeLabel;
  final double Function(Obstacle item) distanceFor;
  final double alertThresholdM;
  final String Function(double trustScore) trustLabel;
  final double Function(double current, String outcome) previewTrustAfter;
  final bool highContrastMode;
  final Future<void> Function(int obstacleId, String outcome) onVerify;

  @override
  State<VerifyScreen> createState() => _VerifyScreenState();
}

class _VerifyScreenState extends State<VerifyScreen> {
  late int _selectedId;
  bool _submitting = false;

  @override
  void initState() {
    super.initState();
    _selectedId = widget.initialObstacleId ?? widget.obstacles.first.id;
  }

  Obstacle get _selectedObstacle {
    return widget.obstacles.firstWhere(
      (item) => item.id == _selectedId,
      orElse: () => widget.obstacles.first,
    );
  }

  Future<void> _submit(String outcome) async {
    setState(() => _submitting = true);
    try {
      await widget.onVerify(_selectedObstacle.id, outcome);
      if (mounted) {
        Navigator.of(context).pop();
      }
    } finally {
      if (mounted) {
        setState(() => _submitting = false);
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final target = _selectedObstacle;
    final dist = widget.distanceFor(target);
    final isNear = dist <= widget.alertThresholdM;
    final afterStillThere = widget.previewTrustAfter(target.trustScore, 'still_there');
    final afterCleared = widget.previewTrustAfter(target.trustScore, 'cleared');

    return Theme(
      data: Theme.of(context).copyWith(
        scaffoldBackgroundColor: widget.highContrastMode ? Colors.black : null,
        textTheme: Theme.of(context).textTheme.apply(
              bodyColor: widget.highContrastMode ? Colors.white : null,
              displayColor: widget.highContrastMode ? Colors.white : null,
              fontSizeFactor: widget.highContrastMode ? 1.12 : 1.0,
            ),
      ),
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Engel Teyidi — Hâlâ Orada mı?'),
        ),
        body: Padding(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              DropdownButtonFormField<int>(
                initialValue: target.id,
                decoration: const InputDecoration(
                  labelText: 'Teyit Edilecek Engel',
                  border: OutlineInputBorder(),
                ),
                items: widget.obstacles
                    .map(
                      (item) => DropdownMenuItem<int>(
                        value: item.id,
                        child: Text(
                          '#${item.id} • ${widget.typeLabel(item.obstacleType)} (${widget.distanceFor(item).toStringAsFixed(0)} m)',
                        ),
                      ),
                    )
                    .toList(),
                onChanged: _submitting
                    ? null
                    : (value) {
                        if (value != null) {
                          setState(() => _selectedId = value);
                        }
                      },
              ),
              const SizedBox(height: 16),
              Card(
                color: widget.highContrastMode
                    ? (isNear ? const Color(0xFF3B2300) : const Color(0xFF1A1A1A))
                    : (isNear ? Colors.orange.shade50 : null),
                child: Padding(
                  padding: const EdgeInsets.all(16),
                  child: Column(
                    crossAxisAlignment: CrossAxisAlignment.start,
                    children: [
                      Text(
                        '#${target.id} • ${widget.typeLabel(target.obstacleType)}',
                        style: Theme.of(context).textTheme.titleMedium?.copyWith(
                              fontWeight: FontWeight.bold,
                            ),
                      ),
                      const SizedBox(height: 6),
                      Text('Mesafe: ${dist.toStringAsFixed(1)} m'),
                      Text(
                        'Güven Puanı: ${target.trustScore.toStringAsFixed(2)} (${widget.trustLabel(target.trustScore)})',
                      ),
                      Text(
                        'Tahmini Puan — Hâlâ Orada: ${afterStillThere.toStringAsFixed(2)} | Kalkmış: ${afterCleared.toStringAsFixed(2)}',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                      Text('Mevcut Durum: ${target.status}'),
                      if (target.description != null &&
                          target.description!.trim().isNotEmpty) ...[
                        const SizedBox(height: 6),
                        Text('Açıklama: ${target.description!}'),
                      ],
                    ],
                  ),
                ),
              ),
              const Spacer(),
              FilledButton.icon(
                onPressed: _submitting ? null : () => _submit('still_there'),
                icon: const Icon(Icons.warning_amber_rounded),
                label: Text(
                  'Hâlâ Orada (Tahmini Güven: ${afterStillThere.toStringAsFixed(2)})',
                ),
              ),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _submitting ? null : () => _submit('cleared'),
                icon: const Icon(Icons.check_circle_outline),
                label: Text(
                  'Engel Kalktı (Tahmini Güven: ${afterCleared.toStringAsFixed(2)})',
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }
}