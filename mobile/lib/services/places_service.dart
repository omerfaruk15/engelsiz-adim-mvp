import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:shared_preferences/shared_preferences.dart';
import '../models/places.dart';

/// OpenStreetMap (Overpass) üzerinden erişilebilir giriş ve otobüs durağı verisi.
/// Kullanıcının eklediği girişler cihazda saklanır.
class PlacesService {
  static const String _endpoint = 'https://overpass-api.de/api/interpreter';
  static const String _userKey = 'user_places_v1';

  Future<List<Place>> fetchEntrances(double lat, double lon, double r) {
    final a = 'around:${r.toInt()},$lat,$lon';
    final filter = 'node($a)["entrance"]["wheelchair"="yes"];'
        'node($a)["amenity"~"hospital|townhall|clinic|school|post_office|bank"]["wheelchair"="yes"];'
        'node($a)["ramp"="yes"];';
    return _fetch('entrance', filter);
  }

  Future<List<Place>> fetchBusStops(double lat, double lon, double r) {
    final a = 'around:${r.toInt()},$lat,$lon';
    return _fetch('bus_stop', 'node($a)["highway"="bus_stop"];');
  }

  Future<List<Place>> _fetch(String kind, String filter) async {
    final cacheKey = 'places_cache_$kind';
    final query = '[out:json][timeout:25];($filter);out body;';
    try {
      final res = await http
          .post(Uri.parse(_endpoint), body: {'data': query})
          .timeout(const Duration(seconds: 30));
      if (res.statusCode != 200) throw Exception('HTTP ${res.statusCode}');
      final data = jsonDecode(res.body) as Map<String, dynamic>;
      final list = <Place>[];
      for (final e in (data['elements'] as List<dynamic>)) {
        final m = e as Map<String, dynamic>;
        final tags = (m['tags'] as Map<String, dynamic>?) ?? {};
        final name = (tags['name'] as String?) ??
            (kind == 'bus_stop' ? 'İsimsiz durak' : 'Erişilebilir giriş');
        list.add(Place(
          id: '${kind}_${m['id']}',
          name: name,
          lat: (m['lat'] as num).toDouble(),
          lon: (m['lon'] as num).toDouble(),
          kind: kind,
        ));
      }
      try {
        final prefs = await SharedPreferences.getInstance();
        await prefs.setString(
            cacheKey, jsonEncode(list.map((p) => p.toJson()).toList()));
      } catch (_) {}
      return list;
    } catch (_) {
      return _cached(cacheKey);
    }
  }

  Future<List<Place>> _cached(String key) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      final raw = prefs.getString(key);
      if (raw == null) return [];
      return (jsonDecode(raw) as List<dynamic>)
          .map((e) => Place.fromJson(Map<String, dynamic>.from(e as Map)))
          .toList();
    } catch (_) {
      return [];
    }
  }

  Future<List<Place>> loadUserPlaces() => _cached(_userKey);

  Future<void> addUserPlace(Place p) async {
    try {
      final all = await loadUserPlaces();
      all.add(p);
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString(
          _userKey, jsonEncode(all.map((e) => e.toJson()).toList()));
    } catch (_) {}
  }
}