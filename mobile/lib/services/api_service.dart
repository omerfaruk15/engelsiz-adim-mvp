import 'dart:convert';
import 'package:http/http.dart' as http;
import '../models/obstacle.dart';

class ApiService {
  // Windows / Chrome / Edge için 127.0.0.1; Android emülatörde gerekirse 10.0.2.2 kullanılır.
  final String baseUrl;

  ApiService({this.baseUrl = 'https://engelsizadim-api-e0gxe4gth8gcdbbe.spaincentral-01.azurewebsites.net'});

  Future<bool> checkHealth() async {
    final uri = Uri.parse('$baseUrl/health');
    final res = await http.get(uri).timeout(const Duration(seconds: 5));
    if (res.statusCode != 200) {
      throw Exception('Health check failed: ${res.statusCode}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    return data['status'] == 'ok';
  }

  Future<List<Obstacle>> fetchNearby({
    required double lat,
    required double lon,
    double radiusM = 500,
  }) async {
    final uri = Uri.parse(
      '$baseUrl/obstacles/nearby?lat=$lat&lon=$lon&radius_m=$radiusM',
    );
    final res = await http.get(uri).timeout(const Duration(seconds: 8));
    if (res.statusCode != 200) {
      throw Exception('Nearby error (${res.statusCode}): ${res.body}');
    }
    final data = jsonDecode(res.body) as Map<String, dynamic>;
    final list = (data['items'] as List<dynamic>? ?? []);
    return list
        .map((e) => Obstacle.fromJson(e as Map<String, dynamic>))
        .toList();
  }

  Future<void> createObstacle({
    required String obstacleType,
    required double latitude,
    required double longitude,
    bool isTemporary = false,
    String? description,
  }) async {
    final uri = Uri.parse('$baseUrl/obstacles');
    final res = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'obstacle_type': obstacleType,
            'latitude': latitude,
            'longitude': longitude,
            'is_temporary': isTemporary,
            'description': description,
            'reporter_id': null,
          }),
        )
        .timeout(const Duration(seconds: 8));

    if (res.statusCode != 201) {
      throw Exception('Create error (${res.statusCode}): ${res.body}');
    }
  }

  Future<void> verifyObstacle({
    required int obstacleId,
    required String outcome, // 'still_there' veya 'cleared'
  }) async {
    final uri = Uri.parse('$baseUrl/obstacles/$obstacleId/verify');
    final res = await http
        .post(
          uri,
          headers: {'Content-Type': 'application/json'},
          body: jsonEncode({
            'outcome': outcome,
            'user_id': null,
          }),
        )
        .timeout(const Duration(seconds: 8));

    if (res.statusCode != 201) {
      throw Exception('Verify error (${res.statusCode}): ${res.body}');
    }
  }
}