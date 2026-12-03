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
  final TextEditingController _descController = TextEditingController();

  bool _isHealthy = false;
  bool _isLoading = false;
  String? _statusMessage;
  List<Obstacle> _obstacles = [];

  final double _lat = 37.4601;
  final double _lon = 30.5901;
  final double _radiusM = 500;

  String _selectedType = 'broken_sidewalk';
  final List<String> _obstacleTypes = [
    'broken_sidewalk',
    'construction',
    'parked_car',
    'steep_slope',
  ];

  @override
  void initState() {
    super.initState();
    _refreshAll();
  }

  @override
  void dispose() {
    _descController.dispose();
    super.dispose();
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

  Future<void> _submitObstacle() async {
    setState(() {
      _isLoading = true;
      _statusMessage = null;
    });

    final trimmedDesc = _descController.text.trim();

    try {
      await _api.createObstacle(
        obstacleType: _selectedType,
        latitude: _lat,
        longitude: _lon,
        isTemporary: false,
        description: trimmedDesc.isEmpty ? null : trimmedDesc,
      );
      _descController.clear();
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
        title: const Text('Engelsiz Adım — 7. Gün'),
        actions: [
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
              'Konum: $_lat, $_lon | Yarıçap: ${_radiusM.toInt()} m',
              style: Theme.of(context).textTheme.bodySmall,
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
                      'Yeni Engel Bildir',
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
                              child: Text(type),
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
                    const SizedBox(height: 10),
                    SizedBox(
                      width: double.infinity,
                      child: FilledButton.icon(
                        onPressed: _isLoading ? null : _submitObstacle,
                        icon: const Icon(Icons.send),
                        label: const Text('Engeli Kaydet'),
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
                  color: _statusMessage!.contains('hata')
                      ? Colors.red.shade700
                      : Colors.teal.shade800,
                ),
              ),
            ],
            const SizedBox(height: 10),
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