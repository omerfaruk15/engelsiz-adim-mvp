/// Haritadaki erişilebilir giriş veya otobüs durağı.
class Place {
  Place({
    required this.id,
    required this.name,
    required this.lat,
    required this.lon,
    required this.kind,
    this.source = 'osm',
  });

  final String id;
  final String name;
  final double lat;
  final double lon;

  /// 'entrance' veya 'bus_stop'
  final String kind;

  /// 'osm' veya 'user'
  final String source;

  Map<String, dynamic> toJson() => {
        'id': id,
        'name': name,
        'lat': lat,
        'lon': lon,
        'kind': kind,
        'source': source,
      };

  factory Place.fromJson(Map<String, dynamic> j) => Place(
        id: j['id'].toString(),
        name: (j['name'] as String?) ?? 'İsimsiz',
        lat: (j['lat'] as num).toDouble(),
        lon: (j['lon'] as num).toDouble(),
        kind: (j['kind'] as String?) ?? 'entrance',
        source: (j['source'] as String?) ?? 'osm',
      );
}