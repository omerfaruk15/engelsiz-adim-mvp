import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:url_launcher/url_launcher.dart';
import '../services/privacy_service.dart';

/// Acil durum kişisi, gizlilik ve veri silme.
class MoreScreen extends StatefulWidget {
  const MoreScreen({super.key, required this.lat, required this.lon});

  final double lat;
  final double lon;

  @override
  State<MoreScreen> createState() => _MoreScreenState();
}

class _MoreScreenState extends State<MoreScreen> {
  final TextEditingController _phone = TextEditingController();

  @override
  void initState() {
    super.initState();
    _load();
  }

  @override
  void dispose() {
    _phone.dispose();
    super.dispose();
  }

  Future<void> _load() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      _phone.text = prefs.getString('emergency_phone') ?? '';
    } catch (_) {}
  }

  Future<void> _save() async {
    try {
      final prefs = await SharedPreferences.getInstance();
      await prefs.setString('emergency_phone', _phone.text.trim());
      _toast('Acil durum numarası kaydedildi.');
    } catch (_) {
      _toast('Kaydedilemedi.');
    }
  }

  void _toast(String m) {
    if (!mounted) return;
    ScaffoldMessenger.of(context)
        .showSnackBar(SnackBar(content: Text(m)));
  }

  String get _number => _phone.text.trim();

  Future<void> _sendSms() async {
    if (_number.isEmpty) {
      _toast('Önce acil durum numarasını gir ve kaydet.');
      return;
    }
    final text =
        'Yardıma ihtiyacım var. Konumum: https://maps.google.com/?q=${widget.lat},${widget.lon}';
    try {
      final ok = await launchUrl(
          Uri.parse('sms:$_number?body=${Uri.encodeComponent(text)}'));
      if (!ok) _toast('Mesaj uygulaması açılamadı.');
    } catch (_) {
      _toast('Mesaj uygulaması açılamadı.');
    }
  }

  Future<void> _call() async {
    if (_number.isEmpty) {
      _toast('Önce acil durum numarasını gir ve kaydet.');
      return;
    }
    try {
      await launchUrl(Uri.parse('tel:$_number'));
    } catch (_) {
      _toast('Arama başlatılamadı.');
    }
  }

  Future<void> _deleteData() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (ctx) => AlertDialog(
        title: const Text('Verilerim silinsin mi?'),
        content: const Text(
            'Bu cihazdaki ayarlar, bekleyen işlemler ve acil durum numarası silinir.'),
        actions: [
          TextButton(
              onPressed: () => Navigator.of(ctx).pop(false),
              child: const Text('Vazgeç')),
          FilledButton(
              onPressed: () => Navigator.of(ctx).pop(true),
              child: const Text('Sil')),
        ],
      ),
    );
    if (ok == true) {
      await PrivacyService.clearAll();
      _phone.clear();
      _toast('Silindi. Uygulama yeniden açılınca onay tekrar istenecek.');
    }
  }

  @override
  Widget build(BuildContext context) {
    return Scaffold(
      appBar: AppBar(title: const Text('Acil Durum ve Gizlilik')),
      body: SafeArea(
        child: SingleChildScrollView(
          padding: const EdgeInsets.all(16),
          child: Column(
            crossAxisAlignment: CrossAxisAlignment.stretch,
            children: [
              Text('Acil Durum Kişisi',
                  style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              TextField(
                controller: _phone,
                keyboardType: TextInputType.phone,
                decoration: const InputDecoration(
                  labelText: 'Acil durum kişisinin telefonu',
                  border: OutlineInputBorder(),
                ),
              ),
              const SizedBox(height: 8),
              OutlinedButton(onPressed: _save, child: const Text('Numarayı Kaydet')),
              const SizedBox(height: 12),
              FilledButton.icon(
                style: FilledButton.styleFrom(backgroundColor: Colors.red.shade700),
                onPressed: _sendSms,
                icon: const Icon(Icons.sos),
                label: const Text('Acil Durum Mesajı Gönder (Konumumla)'),
              ),
              const SizedBox(height: 8),
              OutlinedButton.icon(
                onPressed: _call,
                icon: const Icon(Icons.call),
                label: const Text('Acil Durum Kişisini Ara'),
              ),
              const Divider(height: 32),
              Text('Gizlilik', style: Theme.of(context).textTheme.titleLarge),
              const SizedBox(height: 8),
              const Text(PrivacyService.summary),
              const SizedBox(height: 12),
              OutlinedButton.icon(
                onPressed: _deleteData,
                icon: const Icon(Icons.delete_outline),
                label: const Text('Cihazdaki Verilerimi Sil'),
              ),
            ],
          ),
        ),
      ),
    );
  }
}