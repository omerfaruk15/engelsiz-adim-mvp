import 'package:flutter/material.dart';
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

  bool _isHealthy = false;
  bool _isLoading = false;
  String? _statusMessage;
  List<Obstacle> _obstacles = [];

  final double _lat = 37.4601;
  final double _lon = 30.5901;
  final double _radiusM = 500;

  @override
  void initState() {
    super.initState();
    _refreshAll();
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
      setState(() {
        _isHealthy = healthy;
        _obstacles = items;
      });
    } catch (e) {
      setState(() {
        _isHealthy = false;
        _statusMessage = 'Bağlantı hatası: $e';
      });
    } finally {
      if (mounted) {
        setState(() => _isLoading = false);
      }
    }
  }

  Future<void> _addSampleObstacle() async {
    setState(() {
      _isLoading = true;
      _statusMessage = null;
    });

    try {
      await _api.createObstacle(
        obstacleType: 'broken_sidewalk',
        latitude: _lat,
        longitude: _lon,
        isTemporary: false,
        description: 'Flutter üzerinden eklenen test engeli',
      );
      await _refreshAll();
      if (mounted) {
        setState(() => _statusMessage = 'Yeni engel eklendi.');
      }
    } catch (e) {
      if (mounted) {
        setState(() {
          _isLoading = false;
          _statusMessage = 'Ekleme hatası: $e';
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
    return Scaffold(
      appBar: AppBar(
        title: const Text('Engelsiz Adım — 6. Gün İstemci'),
        actions: [
          IconButton(
            onPressed: _isLoading ? null : _refreshAll,
            icon: const Icon(Icons.refresh),
            tooltip: 'Yenile',
          ),
        ],
      ),
      floatingActionButton: FloatingActionButton.extended(
        onPressed: _isLoading ? null : _addSampleObstacle,
        icon: const Icon(Icons.add_location_alt),
        label: const Text('Test Engel Ekle'),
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
              'Konum: $_lat, $_lon | Yarıçap: ${_radiusM.toInt()} m',
              style: Theme.of(context).textTheme.bodySmall,
            ),
            if (_statusMessage != null) ...[
              const SizedBox(height: 8),
              Text(
                _statusMessage!,
                style: TextStyle(
                  color: _statusMessage!.contains('hata')
                      ? Colors.red.shade700
                      : Colors.teal.shade800,
                ),
              ),
            ],
            const SizedBox(height: 12),
            if (_isLoading) const LinearProgressIndicator(),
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
                        return Card(
                          margin: const EdgeInsets.only(bottom: 10),
                          child: ListTile(
                            title: Text(
                              '#${item.id} • ${item.obstacleType}',
                              style: const TextStyle(fontWeight: FontWeight.bold),
                            ),
                            subtitle: Column(
                              crossAxisAlignment: CrossAxisAlignment.start,
                              children: [
                                if (item.description != null)
                                  Text(item.description!),
                                const SizedBox(height: 4),
                                Text(
                                  'Güven: ${item.trustScore.toStringAsFixed(2)} | '
                                  'Durum: ${item.status}'
                                  '${item.distanceM != null ? ' | Mesafe: ${item.distanceM!.toStringAsFixed(1)} m' : ''}',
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