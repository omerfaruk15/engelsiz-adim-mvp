import 'package:shared_preferences/shared_preferences.dart';

class PrivacyService {
  static const String _key = 'privacy_consent_v1';

  static const String summary =
      'Konumun yalnızca yakınındaki engelleri ve yolları göstermek için kullanılır. '
      'Bir engel bildirdiğinde engelin konumu, tipi ve zamanı kaydedilir. '
      'Acil durum numaran yalnızca bu cihazda saklanır. '
      'İstediğin zaman cihazdaki verilerini silebilirsin.';

  static Future<bool> hasConsent() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      return prefs.getBool(_key) ?? false;
    } catch (_) {
      return false;
    }
  }

  static Future<void> setConsent(bool value) async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setBool(_key, value);
    } catch (_) {}
  }

  static Future<void> clearAll() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.clear();
    } catch (_) {}
  }
}