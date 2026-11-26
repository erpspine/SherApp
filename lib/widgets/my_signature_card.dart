import 'dart:convert';

import 'package:flutter/material.dart';

import '../config/app_config.dart';
import '../services/api_service.dart';
import 'signature_pad.dart';

/// Settings card where the logged-in user saves their signature once. It is
/// applied as "Manager Approval" on the inspection checklists they submit.
class MySignatureCard extends StatefulWidget {
  const MySignatureCard({super.key});

  @override
  State<MySignatureCard> createState() => _MySignatureCardState();
}

class _MySignatureCardState extends State<MySignatureCard> {
  bool _loading = true;
  bool _busy = false;
  String? _url;
  Map<String, String>? _headers;
  String? _error;

  @override
  void initState() {
    super.initState();
    _load();
  }

  /// Builds the image URL from the stored path against the app's backend
  /// origin, the same way inspection photos are loaded.
  String? _resolve(Map<String, dynamic> data) {
    final path = (data['signature'] ?? '').toString().trim();
    if (path.isEmpty) return null;
    final trimmed = path.startsWith('/') ? path.substring(1) : path;
    return '$kBackendOrigin/storage/$trimmed';
  }

  Future<void> _load() async {
    try {
      final token = await ApiService.getToken();
      final data = await ApiService.fetchMySignature();
      if (!mounted) return;
      setState(() {
        _headers = token == null ? null : {'Authorization': 'Bearer $token'};
        _url = _resolve(data);
        _loading = false;
        _error = null;
      });
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _loading = false;
        _error = 'Could not load your signature.';
      });
    }
  }

  Future<void> _draw() async {
    final result = await SignatureCaptureScreen.open(
      context,
      title: 'Your Signature',
      statement:
          'This signature is added as Manager Approval to the checklists '
          'you submit.',
      confirmLabel: 'Save Signature',
    );
    if (result == null || !mounted) return;

    setState(() => _busy = true);
    try {
      final data = await ApiService.saveMySignature(base64Encode(result.png));
      if (!mounted) return;
      setState(() => _url = _resolve(data));
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(const SnackBar(content: Text('Signature saved.')));
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not save signature: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  Future<void> _remove() async {
    final ok = await showDialog<bool>(
      context: context,
      builder: (dialogContext) => AlertDialog(
        title: const Text('Remove signature'),
        content: const Text(
          'New checklists will no longer be signed automatically. Checklists '
          'already signed keep their signature.',
        ),
        actions: [
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, false),
            child: const Text('Cancel'),
          ),
          TextButton(
            onPressed: () => Navigator.pop(dialogContext, true),
            child: const Text('Remove'),
          ),
        ],
      ),
    );
    if (ok != true || !mounted) return;

    setState(() => _busy = true);
    try {
      await ApiService.deleteMySignature();
      if (mounted) setState(() => _url = null);
    } catch (e) {
      if (!mounted) return;
      ScaffoldMessenger.of(
        context,
      ).showSnackBar(SnackBar(content: Text('Could not remove signature: $e')));
    } finally {
      if (mounted) setState(() => _busy = false);
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);

    Widget preview;
    if (_loading) {
      preview = const Center(child: CircularProgressIndicator());
    } else if (_url != null) {
      preview = Image.network(
        _url!,
        key: ValueKey(_url),
        headers: _headers,
        fit: BoxFit.contain,
        errorBuilder: (_, _, _) => Icon(
          Icons.broken_image_outlined,
          color: theme.colorScheme.onSurfaceVariant,
        ),
      );
    } else {
      preview = Center(
        child: Text(
          _error ?? 'No signature saved yet.',
          textAlign: TextAlign.center,
          style: TextStyle(color: theme.colorScheme.onSurfaceVariant),
        ),
      );
    }

    return Container(
      padding: const EdgeInsets.all(16),
      decoration: BoxDecoration(
        color: Colors.white,
        borderRadius: BorderRadius.circular(20),
        border: Border.all(color: const Color(0xFFE7DED0)),
      ),
      child: Column(
        crossAxisAlignment: CrossAxisAlignment.stretch,
        children: [
          Row(
            children: [
              const Icon(Icons.draw_outlined, color: Color(kGoldColor)),
              const SizedBox(width: 8),
              Text(
                'My Signature',
                style: theme.textTheme.titleMedium?.copyWith(
                  fontWeight: FontWeight.w800,
                ),
              ),
            ],
          ),
          const SizedBox(height: 4),
          Text(
            'Used as Manager Approval on the checklists you submit, so you '
            'do not have to sign each time.',
            style: TextStyle(
              color: theme.colorScheme.onSurfaceVariant,
              fontSize: 13,
            ),
          ),
          const SizedBox(height: 12),
          Container(
            height: 120,
            decoration: BoxDecoration(
              color: const Color(0xFFF8FAFC),
              borderRadius: BorderRadius.circular(14),
            ),
            padding: const EdgeInsets.all(8),
            child: preview,
          ),
          const SizedBox(height: 12),
          Row(
            children: [
              Expanded(
                child: ElevatedButton.icon(
                  onPressed: _loading || _busy ? null : _draw,
                  icon: const Icon(Icons.edit_outlined),
                  label: Text(_url == null ? 'Add Signature' : 'Change'),
                  style: ElevatedButton.styleFrom(
                    backgroundColor: const Color(kGoldColor),
                    foregroundColor: Colors.white,
                    padding: const EdgeInsets.symmetric(vertical: 14),
                  ),
                ),
              ),
              if (_url != null) ...[
                const SizedBox(width: 10),
                OutlinedButton.icon(
                  onPressed: _busy ? null : _remove,
                  icon: const Icon(Icons.delete_outline),
                  label: const Text('Remove'),
                  style: OutlinedButton.styleFrom(
                    padding: const EdgeInsets.symmetric(
                      vertical: 14,
                      horizontal: 16,
                    ),
                  ),
                ),
              ],
            ],
          ),
        ],
      ),
    );
  }
}
