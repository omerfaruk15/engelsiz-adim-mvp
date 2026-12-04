import 'dart:convert';
import 'package:http/http.dart' as http;
import 'package:latlong2/latlong.dart';

class Maneuver {
  Maneuver(this.instruction, this.lengthM, this.point);
  final String instruction;
  final double lengthM;
  final LatLng point;
}

class RouteResult {
  RouteResult(this.points, this.maneuvers, this.distanceM, this.durationS);
  final List<LatLng> points;
  final List<Maneuver> maneuvers;
  final double distanceM;
  final double durationS;
}

/// Yaya rotası (Valhalla / OpenStreetMap). Bildirilmiş engeller rotadan dışlanır.
class RouteService {
  static const String _endpoint = 'https://valhalla1.openstreetmap.de/route';

  static Future<RouteResult?> route(
    double fromLat,
    double fromLon,
    double toLat,
    double toLon, {
    List<LatLng> avoid = const [],
  }) async {
    final body = <String, dynamic>{
      'locations': [
        {'lat': fromLat, 'lon': fromLon, 'type': 'break'},
        {'lat': toLat, 'lon': toLon, 'type': 'break'},
      ],
      'costing': 'pedestrian',
      'directions_options': {'language': 'tr-TR', 'units': 'kilometers'},
    };
    if (avoid.isNotEmpty) {
      body['exclude_locations'] =
          avoid.map((p) => {'lat': p.latitude, 'lon': p.longitude}).toList();
    }
    try {
      final res = await http
          .post(
            Uri.parse(_endpoint),
            headers: {'Content-Type': 'application/json'},
            body: jsonEncode(body),
          )
          .timeout(const Duration(seconds: 20));
      if (res.statusCode != 200) return null;
      final json = jsonDecode(res.body) as Map<String, dynamic>;
      final trip = json['trip'] as Map<String, dynamic>;
      final leg = (trip['legs'] as List<dynamic>).first as Map<String, dynamic>;
      final shape = _decodePolyline6(leg['shape'] as String);
      if (shape.isEmpty) return null;
      final maneuvers = <Maneuver>[];
      for (final m in (leg['maneuvers'] as List<dynamic>)) {
        final mm = m as Map<String, dynamic>;
        final idx = ((mm['begin_shape_index'] as num?)?.toInt() ?? 0)
            .clamp(0, shape.length - 1);
        maneuvers.add(Maneuver(
          (mm['instruction'] as String?) ?? '',
          ((mm['length'] as num?)?.toDouble() ?? 0) * 1000,
          shape[idx],
        ));
      }
      final summary = trip['summary'] as Map<String, dynamic>;
      return RouteResult(
        shape,
        maneuvers,
        ((summary['length'] as num?)?.toDouble() ?? 0) * 1000,
        (summary['time'] as num?)?.toDouble() ?? 0,
      );
    } catch (_) {
      return null;
    }
  }

  static List<LatLng> _decodePolyline6(String s) {
    final out = <LatLng>[];
    var index = 0, lat = 0, lng = 0;
    while (index < s.length) {
      int b;
      var shift = 0, result = 0;
      do {
        b = s.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      lat += (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
      shift = 0;
      result = 0;
      do {
        b = s.codeUnitAt(index++) - 63;
        result |= (b & 0x1f) << shift;
        shift += 5;
      } while (b >= 0x20);
      lng += (result & 1) != 0 ? ~(result >> 1) : (result >> 1);
      out.add(LatLng(lat / 1e6, lng / 1e6));
    }
    return out;
  }
}