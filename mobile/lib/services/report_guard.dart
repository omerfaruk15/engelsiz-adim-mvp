import 'package:geolocator/geolocator.dart';

class _Rec {
  _Rec(this.type, this.lat, this.lon, this.at);
  final String type;
  final double lat;
  final double lon;
  final DateTime at;
}

/// İstemci tarafı spam koruması. (Sunucu tarafında da hız sınırı olmalı.)
class ReportGuard {
  static final List<_Rec> _recs = [];

  /// Engellenmişse kullanıcıya gösterilecek mesajı, izinliyse null döner.
  static String? check(String type, double lat, double lon) {
    final now = DateTime.now();
    _recs.removeWhere((r) => now.difference(r.at) > const Duration(minutes: 10));
    if (_recs.length >= 5) {
      return 'Kısa sürede çok fazla bildirim gönderdin. Birkaç dakika sonra tekrar dene.';
    }
    for (final r in _recs) {
      if (r.type == type &&
          now.difference(r.at) < const Duration(minutes: 5) &&
          Geolocator.distanceBetween(r.lat, r.lon, lat, lon) < 20) {
        return 'Bu engeli az önce zaten bildirdin.';
      }
    }
    _recs.add(_Rec(type, lat, lon, now));
    return null;
  }
}