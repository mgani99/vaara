import 'package:flutter/material.dart';
import 'package:my_app/login/service/biometric_service.dart';

import 'package:my_app/theme/app_colors.dart';

/// Shown on app start when biometric sign-in is on. Pops `true` when the
/// person passes, `false` when they choose to use their password instead.
class BiometricLockScreen extends StatefulWidget {
  const BiometricLockScreen({super.key});

  @override
  State<BiometricLockScreen> createState() => _BiometricLockScreenState();
}

class _BiometricLockScreenState extends State<BiometricLockScreen> {
  bool _busy = false;
  bool _failed = false;

  @override
  void initState() {
    super.initState();
    WidgetsBinding.instance.addPostFrameCallback((_) => _try());
  }

  Future<void> _try() async {
    if (_busy) return;
    setState(() {
      _busy = true;
      _failed = false;
    });
    final ok = await BiometricService.instance.authenticate('Unlock the app');
    if (!mounted) return;
    if (ok) {
      BiometricService.instance.unlockedThisRun = true;
      Navigator.of(context).pop(true);
    } else {
      setState(() {
        _busy = false;
        _failed = true;
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    return PopScope(
      canPop: false,
      child: Scaffold(
        backgroundColor: AppColors.bg,
        body: SafeArea(
          child: Center(
            child: Padding(
              padding: const EdgeInsets.all(24),
              child: Column(
                mainAxisSize: MainAxisSize.min,
                children: [
                  const Icon(Icons.fingerprint, size: 72, color: AppColors.primary),
                  const SizedBox(height: 16),
                  const Text('Unlock to continue',
                      style: TextStyle(fontSize: 20, fontWeight: FontWeight.w800)),
                  const SizedBox(height: 6),
                  Text(
                      _failed
                          ? 'That did not work. Try again.'
                          : 'Use your fingerprint or face.',
                      style: const TextStyle(color: AppColors.muted)),
                  const SizedBox(height: 24),
                  FilledButton.icon(
                    style: FilledButton.styleFrom(minimumSize: const Size(200, 48)),
                    onPressed: _busy ? null : _try,
                    icon: const Icon(Icons.lock_open),
                    label: const Text('Unlock'),
                  ),
                  const SizedBox(height: 8),
                  TextButton(
                    onPressed:
                    _busy ? null : () => Navigator.of(context).pop(false),
                    child: const Text('Use password instead'),
                  ),
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}