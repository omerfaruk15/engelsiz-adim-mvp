import 'dart:async';
import 'dart:math' as math;
import 'package:flutter/material.dart';
import 'package:flutter_map/flutter_map.dart';
import 'package:flutter_tts/flutter_tts.dart';
import 'package:geolocator/geolocator.dart';
import 'package:latlong2/latlong.dart';
import '../models/obstacle.dart';
import '../models/places.dart';
import '../services/api_service.dart';
import '../services/places_service.dart';
import '../services/route_service.dart';

class MapScreen extends StatefulWidget {
  const MapScreen({
    super.key,
    required this.api,
    required this.lat,
    required this.lon,
    required this.radiusM,
    required this.obstacles,
    required this.typeLabel,
    required this.highContrast,
    required this.voiceEnabled,
  });

  final ApiService api;
  final double lat;
  final double lon;
  final double radiusM;
  final List<Obstacle> obstacles;
  final String Function(String type) typeLabel;
  final bool highContrast;
  final bool voiceEnabled;

  @override
  State<MapScreen> createState() => _MapScreenState();
}

class _MapScreenState extends State<MapScreen> {
  final MapController _map = MapController();
  final FlutterTts _tts = FlutterTts();
  final PlacesService _places = PlacesService();
  StreamSubscription<Position>? _sub;

  late double _lat;
  late double _lon;
  late double _placesLat;
  late double _placesLon;
  Position? _prev;
  double? _heading;
  late List<Obstacle> _obstacles;
  List<Place> _entrances = [];
  List<Place> _stops = [];
  List<Place> _mine = [];
  bool _showObstacles = true;
  bool _showEntrances = true;
  bool _showStops = true;
  bool _loadingPlaces = false;
  String? _msg;

  RouteResult? _route;
  Place? _dest;
  int _manIdx = 1;
  final Set<int> _spoken = {};
  DateTime _lastReroute = DateTime.fromMillisecondsSinceEpoch(0);
  bool _routing = false;

  bool _busMode = false;
  String? _targetStopId;
  String? _autoStopId;
  String? _busText;
  final Map<String, int> _stopLevel = {};
  static const List<double> _ladder = [500, 300, 150, 50];

  @override
  void initState() {
    super.initState();
    _lat = widget.lat;
    _lon = widget.lon;
    _placesLat = widget.lat;
    _placesLon = widget.lon;
    _obstacles = List<Obstacle>.of(widget.obstacles);
    _initTts();
    try {
      _sub = Geolocator.getPositionStream(
        locationSettings: const LocationSettings(
          accuracy: LocationAccuracy.high,
          distanceFilter: 8,
        ),
      ).listen(_onPos, onError: (_) {});
    } catch (_) {}
    _init();
  }

  @override
  void dispose() {
    _sub?.cancel();
    _tts.stop();
    super.dispose();
  }

  Future<void> _initTts() async {
    try {
      await _tts.setLanguage('tr-TR');
      await _tts.setSpeechRate(0.5);
    } catch (_) {}
  }

  Future<void> _speak(String t) async {
    if (!widget.voiceEnabled) return;
    try {
      await _tts.stop();
      await _tts.speak(t);
    } catch (_) {}
  }

  Future<void> _init() async {
    await _loadPlaces();
    try {
      final items = await widget.api
          .fetchNearby(lat: _lat, lon: _lon, radiusM: widget.radiusM);
      if (mounted) setState(() => _obstacles = items);
    } catch (_) {}
  }

  Future<void> _loadPlaces() async {
    if (_loadingPlaces) return;
    setState(() => _loadingPlaces = true);
    try {
      final r = await Future.wait<List<Place>>([
        _places.fetchEntrances(_lat, _lon, 1000),
        _places.fetchBusStops(_lat, _lon, 1000),
        _places.loadUserPlaces(),
      ]);
      if (!mounted) return;
      setState(() {
        _entrances = r[0];
        _stops = r[1];
        _mine = r[2];
        _placesLat = _lat;
        _placesLon = _lon;
      });
    } catch (_) {
    } finally {
      if (mounted) setState(() => _loadingPlaces = false);
    }
  }

  double _d(double lat, double lon) =>
      Geolocator.distanceBetween(_lat, _lon, lat, lon);

  double _angleDiff(double a, double b) =>
      (((a - b + 540) % 360) - 180).abs();

  Place? _stopById(String id) {
    for (final s in _stops) {
      if (s.id == id) return s;
    }
    return null;
  }

  // ------------------------------------------------------------ konum akışı

  void _onPos(Position p) {
    if (!mounted) return;
    if (_prev == null) {
      _prev = p;
    } else {
      final moved = Geolocator.distanceBetween(
          _prev!.latitude, _prev!.longitude, p.latitude, p.longitude);
      if (moved >= 5) {
        _heading = (Geolocator.bearingBetween(
                    _prev!.latitude, _prev!.longitude, p.latitude, p.longitude) +
                360) %
            360;
        _prev = p;
      }
    }
    setState(() {
      _lat = p.latitude;
      _lon = p.longitude;
    });
    if (_busMode) _busTick();
    if (_route != null) _navTick();
    if (Geolocator.distanceBetween(_placesLat, _placesLon, _lat, _lon) > 500) {
      _loadPlaces();
    }
  }

  // ------------------------------------------------------------ otobüs modu

  int _ladderIndex(double d) {
    var idx = -1;
    for (var i = 0; i < _ladder.length; i++) {
      if (d <= _ladder[i]) idx = i;
    }
    return idx;
  }

  void _busTick() {
    if (_stops.isEmpty) return;
    Place? stop;
    if (_targetStopId != null) {
      stop = _stopById(_targetStopId!);
    } else {
      var best = double.infinity;
      for (final s in _stops) {
        final d = _d(s.lat, s.lon);
        if (d > 800) continue;
        if (_heading != null) {
          final b =
              (Geolocator.bearingBetween(_lat, _lon, s.lat, s.lon) + 360) % 360;
          if (_angleDiff(b, _heading!) > 70) continue;
        }
        if (d < best) {
          best = d;
          stop = s;
        }
      }
    }
    if (stop == null) {
      if (_busText != null) setState(() => _busText = null);
      return;
    }
    final d = _d(stop.lat, stop.lon);
    final idx = _ladderIndex(d);
    final prevIdx = _stopLevel[stop.id];
    final isNewAuto = _targetStopId == null && _autoStopId != stop.id;
    if (isNewAuto) {
      _autoStopId = stop.id;
      _stopLevel[stop.id] = idx;
      _speak('Sonraki durak ${stop.name}, ${d.round()} metre.');
    } else if (idx > (prevIdx ?? -1)) {
      _stopLevel[stop.id] = idx;
      _speak(idx == 3
          ? '${stop.name} durağındasınız. İnmeye hazırlanın.'
          : '${stop.name} durağına ${d.round()} metre kaldı.');
    }
    setState(() => _busText = '${stop!.name} • ${d.round()} m');
  }

  void _setBusMode(bool v) {
    setState(() {
      _busMode = v;
      if (!v) {
        _targetStopId = null;
        _autoStopId = null;
        _stopLevel.clear();
        _busText = null;
      }
    });
    if (v) _speak('Otobüs modu açıldı.');
  }

  // ------------------------------------------------------------ rota

  List<LatLng> _avoidList(Place dest) {
    final straight = _d(dest.lat, dest.lon);
    final list = _obstacles.where((o) {
      final s = o.status.toLowerCase();
      if (s == 'cleared' || s == 'expired') return false;
      if (o.trustScore < 0.25) return false;
      return _d(o.latitude, o.longitude) <= straight + 200;
    }).toList()
      ..sort((a, b) => _d(a.latitude, a.longitude)
          .compareTo(_d(b.latitude, b.longitude)));
    return list.take(25).map((o) => LatLng(o.latitude, o.longitude)).toList();
  }

  Future<void> _startRoute(Place dest, {bool reroute = false}) async {
    if (_routing) return;
    _routing = true;
    if (!reroute) setState(() => _msg = 'Rota hesaplanıyor...');
    try {
      final avoid = _avoidList(dest);
      var res = await RouteService.route(_lat, _lon, dest.lat, dest.lon,
          avoid: avoid);
      var avoided = avoid.isNotEmpty;
      if (res == null && avoid.isNotEmpty) {
        res = await RouteService.route(_lat, _lon, dest.lat, dest.lon);
        avoided = false;
      }
      if (!mounted) return;
      if (res == null) {
        setState(() => _msg = 'Rota alınamadı. İnternet bağlantını kontrol et.');
        return;
      }
      final r = res;
      setState(() {
        _route = r;
        _dest = dest;
        _manIdx = 1;
        _spoken.clear();
        _msg = avoided
            ? 'Bildirilen engellerden kaçınan rota hazır.'
            : (avail(avoid)
                ? 'Rota hazır (engellerden kaçınılamadı, dikkatli ol).'
                : 'Rota hazır.');
      });
      if (!reroute) {
        try {
          _map.fitCamera(CameraFit.bounds(
            bounds: LatLngBounds.fromPoints(r.points),
            padding: const EdgeInsets.all(48),
          ));
        } catch (_) {}
        final minutes = (r.durationS / 60).ceil();
        _speak(
            'Rota hazır. ${r.distanceM.round()} metre, yaklaşık $minutes dakika. ${r.maneuvers.isNotEmpty ? r.maneuvers.first.instruction : ''}');
      }
    } finally {
      _routing = false;
    }
  }

  bool avail(List<LatLng> avoid) => avoid.isNotEmpty;

  void _stopRoute({String? msg}) {
    setState(() {
      _route = null;
      _dest = null;
      _msg = msg;
    });
  }

  void _navTick() {
    final r = _route;
    final dest = _dest;
    if (r == null || dest == null) return;
    if (_d(dest.lat, dest.lon) <= 20) {
      _speak('Hedefe ulaştınız.');
      _stopRoute(msg: 'Hedefe ulaştınız.');
      return;
    }
    if (_manIdx < r.maneuvers.length) {
      final m = r.maneuvers[_manIdx];
      final md = _d(m.point.latitude, m.point.longitude);
      if (md <= 20) {
        _manIdx++;
      } else if (md <= 60 && !_spoken.contains(_manIdx)) {
        _spoken.add(_manIdx);
        _speak('${md.round()} metre sonra, ${m.instruction}');
      }
    }
    var minD = double.infinity;
    for (final pt in r.points) {
      final x = _d(pt.latitude, pt.longitude);
      if (x < minD) minD = x;
    }
    if (minD > 60 &&
        !_routing &&
        DateTime.now().difference(_lastReroute).inSeconds > 20) {
      _lastReroute = DateTime.now();
      _speak('Rotadan çıktınız, yeni rota hesaplanıyor.');
      _startRoute(dest, reroute: true);
    }
  }

  void _goNearestEntrance() {
    final all = [..._entrances, ..._mine];
    if (all.isEmpty) {
      setState(() => _msg = 'Yakında kayıtlı erişilebilir giriş bulunamadı.');
      return;
    }
    all.sort((a, b) => _d(a.lat, a.lon).compareTo(_d(b.lat, b.lon)));
    _startRoute(all.first);
  }

  // ------------------------------------------------------------ giriş ekleme

  Future<void> _addPlaceDialog(LatLng point) async {
    final c = TextEditingController();
    final name = await showDialog<String>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Erişilebilir giriş ekle'),
        content: TextField(
          controller: c,
          autofocus: true,
          decoration: const InputDecoration(
            labelText: 'Yerin adı (örn. Devlet Hastanesi rampası)',
          ),
        ),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(),
              child: const Text('Vazgeç')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(c.text.trim()),
              child: const Text('Ekle')),
        ],
      ),
    );
    c.dispose();
    if (name == null || name.isEmpty) return;
    await _places.addUserPlace(Place(
      id: 'user_${DateTime.now().millisecondsSinceEpoch}',
      name: name,
      lat: point.latitude,
      lon: point.longitude,
      kind: 'entrance',
      source: 'user',
    ));
    final mine = await _places.loadUserPlaces();
    if (mounted) {
      setState(() {
        _mine = mine;
        _msg = 'Giriş cihazına eklendi.';
      });
    }
  }

  // ------------------------------------------------------------ alt sayfalar

  void _placeSheet(Place p) {
    final d = _d(p.lat, p.lon).round();
    final isStop = p.kind == 'bus_stop';
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.stretch,
          children: [
            Text(p.name, style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text(
              '${isStop ? 'Otobüs durağı' : 'Erişilebilir giriş'} • $d m'
              '${p.source == 'user' ? ' • senin eklediğin' : ''}',
            ),
            const SizedBox(height: 12),
            FilledButton.icon(
              onPressed: () {
                Navigator.of(ctx).pop();
                _startRoute(p);
              },
              icon: const Icon(Icons.directions_walk),
              label: const Text('Yürüyüş Yol Tarifi Al'),
            ),
            if (isStop) ...[
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: () {
                  Navigator.of(ctx).pop();
                  setState(() {
                    _targetStopId = p.id;
                    _stopLevel.remove(p.id);
                  });
                  _setBusMode(true);
                  _speak('${p.name} durağı hedef olarak seçildi.');
                },
                icon: const Icon(Icons.flag),
                label: const Text('İneceğim Durak Olarak Seç'),
              ),
            ],
          ],
        ),
      ),
    );
  }

  void _obstacleSheet(Obstacle o) {
    final d = _d(o.latitude, o.longitude).round();
    showModalBottomSheet<void>(
      context: context,
      useSafeArea: true,
      builder: (ctx) => Padding(
        padding: const EdgeInsets.all(16),
        child: Column(
          mainAxisSize: MainAxisSize.min,
          crossAxisAlignment: CrossAxisAlignment.start,
          children: [
            Text(widget.typeLabel(o.obstacleType),
                style: Theme.of(ctx).textTheme.titleLarge),
            const SizedBox(height: 4),
            Text('$d m • Güven: ${o.trustScore.toStringAsFixed(2)} • Durum: ${o.status}'),
            if (o.description != null && o.description!.trim().isNotEmpty) ...[
              const SizedBox(height: 6),
              Text(o.description!),
            ],
          ],
        ),
      ),
    );
  }

  // ------------------------------------------------------------ arayüz

  Marker _mk(LatLng p, IconData icon, Color color, String label,
      VoidCallback onTap) {
    return Marker(
      point: p,
      width: 48,
      height: 48,
      child: Semantics(
        button: true,
        label: label,
        child: GestureDetector(
          onTap: onTap,
          child: Icon(icon, color: color, size: 36),
        ),
      ),
    );
  }

  List<Marker> _markers() {
    final m = <Marker>[];
    if (_showObstacles) {
      for (final o in _obstacles) {
        m.add(_mk(
          LatLng(o.latitude, o.longitude),
          Icons.warning_amber_rounded,
          Colors.orange.shade800,
          '${widget.typeLabel(o.obstacleType)}, ${_d(o.latitude, o.longitude).round()} metre',
          () => _obstacleSheet(o),
        ));
      }
    }
    if (_showEntrances) {
      for (final p in [..._entrances, ..._mine]) {
        m.add(_mk(LatLng(p.lat, p.lon), Icons.accessible, Colors.green.shade700,
            'Erişilebilir giriş: ${p.name}', () => _placeSheet(p)));
      }
    }
    if (_showStops) {
      for (final p in _stops) {
        m.add(_mk(
            LatLng(p.lat, p.lon),
            Icons.directions_bus,
            p.id == _targetStopId ? Colors.red : Colors.blue.shade700,
            'Otobüs durağı: ${p.name}',
            () => _placeSheet(p)));
      }
    }
    if (_dest != null) {
      m.add(_mk(LatLng(_dest!.lat, _dest!.lon), Icons.flag, Colors.red,
          'Hedef: ${_dest!.name}', () => _placeSheet(_dest!)));
    }
    m.add(Marker(
      point: LatLng(_lat, _lon),
      width: 28,
      height: 28,
      child: Semantics(
        label: 'Konumun',
        child: Container(
          decoration: BoxDecoration(
            color: Colors.blue,
            shape: BoxShape.circle,
            border: Border.all(color: Colors.white, width: 3),
          ),
        ),
      ),
    ));
    return m;
  }

  Widget _navCard() {
    final r = _route!;
    final dest = _dest!;
    final i = math.min(_manIdx, r.maneuvers.length - 1);
    final instr = r.maneuvers.isEmpty ? '' : r.maneuvers[i].instruction;
    final remaining = _d(dest.lat, dest.lon).round();
    return Card(
      margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
      child: Padding(
        padding: const EdgeInsets.fromLTRB(12, 8, 4, 8),
        child: Row(
          children: [
            const Icon(Icons.navigation),
            const SizedBox(width: 8),
            Expanded(
              child: Semantics(
                liveRegion: true,
                child: Text(
                  '$instr\n${dest.name} • $remaining m kaldı',
                  style: const TextStyle(fontWeight: FontWeight.w600),
                ),
              ),
            ),
            IconButton(
              tooltip: 'Yönlendirmeyi Bitir',
              icon: const Icon(Icons.close),
              onPressed: () => _stopRoute(),
            ),
          ],
        ),
      ),
    );
  }

  @override
  Widget build(BuildContext context) {
    final base = Theme.of(context);
    final theme = widget.highContrast
        ? ThemeData.dark(useMaterial3: true)
        : base;
    return Theme(
      data: theme,
      child: Scaffold(
        appBar: AppBar(
          title: const Text('Harita'),
          actions: [
            IconButton(
              tooltip: 'Girişleri ve durakları yenile',
              icon: _loadingPlaces
                  ? const SizedBox(
                      width: 20,
                      height: 20,
                      child: CircularProgressIndicator(strokeWidth: 2))
                  : const Icon(Icons.refresh),
              onPressed: _loadingPlaces ? null : _loadPlaces,
            ),
          ],
        ),
        body: Column(
          children: [
            Expanded(
              child: Stack(
                children: [
                  FlutterMap(
                    mapController: _map,
                    options: MapOptions(
                      initialCenter: LatLng(widget.lat, widget.lon),
                      initialZoom: 16,
                      onLongPress: (tapPos, point) => _addPlaceDialog(point),
                    ),
                    children: [
                      TileLayer(
                        urlTemplate:
                            'https://tile.openstreetmap.org/{z}/{x}/{y}.png',
                        userAgentPackageName: 'com.example.mobile',
                      ),
                      if (_route != null)
                        PolylineLayer(
                          polylines: [
                            Polyline(
                              points: _route!.points,
                              strokeWidth: 6,
                              color: Colors.indigo,
                            ),
                          ],
                        ),
                      MarkerLayer(markers: _markers()),
                      const RichAttributionWidget(
                        attributions: [
                          TextSourceAttribution('© OpenStreetMap katkıda bulunanlar'),
                        ],
                      ),
                    ],
                  ),
                  Positioned(
                    top: 0,
                    left: 0,
                    right: 0,
                    child: Column(
                      children: [
                        if (_route != null) _navCard(),
                        if (_msg != null)
                          Card(
                            margin: const EdgeInsets.fromLTRB(8, 8, 8, 0),
                            child: Padding(
                              padding: const EdgeInsets.all(10),
                              child: Row(
                                children: [
                                  Expanded(child: Text(_msg!)),
                                  GestureDetector(
                                    onTap: () => setState(() => _msg = null),
                                    child: const Icon(Icons.close, size: 18),
                                  ),
                                ],
                              ),
                            ),
                          ),
                      ],
                    ),
                  ),
                  Positioned(
                    right: 12,
                    bottom: 12,
                    child: FloatingActionButton.small(
                      tooltip: 'Konumuma git',
                      onPressed: () {
                        try {
                          _map.move(LatLng(_lat, _lon), 17);
                        } catch (_) {}
                      },
                      child: const Icon(Icons.my_location),
                    ),
                  ),
                ],
              ),
            ),
            Material(
              elevation: 8,
              child: SafeArea(
                top: false,
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(12, 8, 12, 8),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    crossAxisAlignment: CrossAxisAlignment.stretch,
                    children: [
                      Wrap(
                        spacing: 8,
                        children: [
                          FilterChip(
                            label: const Text('Engeller'),
                            selected: _showObstacles,
                            onSelected: (v) => setState(() => _showObstacles = v),
                          ),
                          FilterChip(
                            label: const Text('Girişler'),
                            selected: _showEntrances,
                            onSelected: (v) => setState(() => _showEntrances = v),
                          ),
                          FilterChip(
                            label: const Text('Duraklar'),
                            selected: _showStops,
                            onSelected: (v) => setState(() => _showStops = v),
                          ),
                        ],
                      ),
                      SwitchListTile(
                        dense: true,
                        contentPadding: EdgeInsets.zero,
                        title: const Text('Otobüs modu (durak anonsu)'),
                        subtitle: Text(_busText ??
                            (_targetStopId != null
                                ? 'Hedef durak seçili'
                                : 'Otobüsteyken aç; sonraki durağı söyler')),
                        value: _busMode,
                        onChanged: _setBusMode,
                      ),
                      FilledButton.icon(
                        onPressed: _goNearestEntrance,
                        icon: const Icon(Icons.accessible),
                        label: const Text('En Yakın Erişilebilir Girişe Git'),
                      ),
                      const SizedBox(height: 4),
                      Text(
                        'İpucu: Haritaya uzun basarak erişilebilir giriş ekleyebilirsin.',
                        style: Theme.of(context).textTheme.bodySmall,
                      ),
                    ],
                  ),
                ),
              ),
            ),
          ],
        ),
      ),
    );
  }
}