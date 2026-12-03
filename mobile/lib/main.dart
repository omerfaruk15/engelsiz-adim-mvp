import 'package:flutter/material.dart';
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

  bool _isHealthy = false;
  bool _isLoading = false;
  bool _isLocating = false;
  bool _isTemporary = false;
  bool _refreshLocationOnSubmit = true;
  bool _voiceEnabled = true;
  String? _statusMessage;
  String? _locationStatus;
  List<Obstacle> _obstacles = [];
  final Map<int, double> _distancesM = {};
  final Set<int> _spokenObstacleIds = {};

  double _lat = 37.4601;
  double _lon = 30.5901;
  final double _radiusM = 500;
  final double _alertThresholdM = 20;

  String _selectedType = 'broken_sidewalk';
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
    _tts.stop();
    _descController.dispose();
    super.dispose();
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

  Future<void> _announceNearbyObstacles() async {
    if (!_voiceEnabled) return;
    for (final item in _obstacles) {
      final dist = _distanceFor(item);
      if (dist <= _alertThresholdM && !_spokenObstacleIds.contains(item.id)) {
        _spokenObstacleIds.add(item.id);
        final meters = dist.round();
        await _speak(
          'Dikkat, $meters metre ileride ${_typeLabel(item.obstacleType)} var.',
        );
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
    _spokenObstacleIds.removeWhere(
      (id) => (nextMap[id] ?? (_alertThresholdM + 1)) > _alertThresholdM,
    );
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
        setState(() {
          _isHealthy = healthy;
          _obstacles = items;
          _recalculateDistances();
        });
        await _announceNearbyObstacles();
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isHealthy = false;
          _statusMessage = 'Bağlantı hatası: $e';
        });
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
          _statusMessage =
              'PostgreSQL kaydı tamam (${_typeLabel(typeToSend)} • ${_lat.toStringAsFixed(5)}, ${_lon.toStringAsFixed(5)}).';
        });
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _statusMessage = 'API kayıt hatası (POST /obstacles): $e';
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
        setState(() => _statusMessage = 'Teyit kaydedildi ($outcome).');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _statusMessage = 'Teyit hatası: $e';
        });
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final nearbyCount = _obstacles
        .where((item) => _distanceFor(item) <= _alertThresholdM)
        .length;

    return Scaffold(
      appBar: AppBar(
        title: const Text('Engelsiz Adım — 12. Gün'),
        actions: [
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
                  _isHealthy ? Icons.check_circle : Icons.error,
                  color: _isHealthy ? Colors.green : Colors.red,
                ),
                const SizedBox(width: 8),
                Text(
                  _isHealthy
                      ? 'Backend & PostgreSQL Bağlı'
                      : 'Backend Bağlantısı Yok',
                  style: const TextStyle(fontWeight: FontWeight.bold),
                ),
              ],
            ),
            const SizedBox(height: 6),
            Text(
              'Enlem: ${_lat.toStringAsFixed(6)} | Boylam: ${_lon.toStringAsFixed(6)} | Yarıçap: ${_radiusM.toInt()} m',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (_locationStatus != null) ...[
              const SizedBox(height: 4),
              Text(
                _locationStatus!,
                style: Theme.of(context).textTheme.bodySmall,
              ),
            ],
            const SizedBox(height: 4),
            Text(
              'Yakınlık Eşiği (${_alertThresholdM.toInt()} m): $nearbyCount engel | Sesli Uyarı: ${_voiceEnabled ? 'Açık' : 'Kapalı'}',
              style: TextStyle(
                fontWeight: FontWeight.w600,
                color: nearbyCount > 0 ? Colors.deepOrange.shade800 : Colors.teal.shade800,
              ),
            ),
            const SizedBox(height: 10),
            Card(
              margin: EdgeInsets.zero,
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
                  color: _statusMessage!.contains('hatası')
                      ? Colors.red.shade700
                      : Colors.teal.shade800,
                ),
              ),
            ],
            const SizedBox(height: 10),
            if (_isLoading || _isLocating) const LinearProgressIndicator(),
            const SizedBox(height: 8),
            Expanded(
              child: _obstacles.isEmpty
                  ? const Center(
                      child: Text('Yakında aktif engel bulunamadı.'),
                    )
                  : ListView.builder(
                      itemCount: _obstacles.length,
                      itemBuilder: (context, index) {
                        final item = _obstacles[index];
                        final dist = _distanceFor(item);
                        final isNear = dist <= _alertThresholdM;
                        return Card(
                          margin: const EdgeInsets.only(bottom: 10),
                          color: isNear ? Colors.orange.shade50 : null,
                          child: ListTile(
                            title: Text(
                              '#${item.id} • ${_typeLabel(item.obstacleType)}${isNear ? ' [YAKIN]' : ''}',
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (item.description != null)
                                  Text(item.description!),
                                const SizedBox(height: 4),
                                Text(
                                  'Mesafe: ${dist.toStringAsFixed(1)} m | '
                                  'Güven: ${item.trustScore.toStringAsFixed(2)} | '
                                  'Durum: ${item.status}',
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
    );
  }
}