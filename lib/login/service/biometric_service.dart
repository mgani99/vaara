import 'package:flutter/foundation.dart';
import 'package:local_auth/local_auth.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Biometric (fingerprint / Face ID) app lock.
///
/// This does not store a password. The Firebase session stays signed in on
/// the device; when the app is opened cold and the lock is on, the person
/// must pass the biometric (or the device passcode) before the app continues.
/// Not available on web.
class BiometricService {
  BiometricService._();
  static final instance = BiometricService._();

  static const _key = 'biometric_lock_enabled';
  final _auth = LocalAuthentication();

  /// True once the person has proven themselves in this run of the app
  /// (by biometrics, or by just typing their password).
  bool unlockedThisRun = false;

  Future<bool> get isSupported async {
    if (kIsWeb) return false;
    try {
      return await _auth.isDeviceSupported() &&
          (await _auth.getAvailableBiometrics()).isNotEmpty;
    } catch (_) {
      return false;
    }
  }

  Future<bool> get isEnabled async {
    if (kIsWeb) return false;
    try {
      final p = await SharedPreferences.getInstance();
      return p.getBool(_key) ?? false;
    } catch (_) {
      return false;
    }
  }

  Future<void> _save(bool v) async {
    final p = await SharedPreferences.getInstance();
    await p.setBool(_key, v);
  }

  /// Ask the OS for a biometric / device-credential check.
  Future<bool> authenticate(String reason) async {
    try {
      return await _auth.authenticate(
        localizedReason: reason,
        options: const AuthenticationOptions(
          stickyAuth: true,
          biometricOnly: false, // allow the device passcode as a fallback
        ),
      );
    } catch (_) {
      return false;
    }
  }

  /// Turn the lock on (after one successful check) or off.
  /// Returns the new state.
  Future<bool> setEnabled(bool on) async {
    if (on) {
      if (!await isSupported) return false;
      if (!await authenticate('Confirm to turn on biometric sign-in')) {
        return false;
      }
      await _save(true);
      unlockedThisRun = true;
      return true;
    }
    await _save(false);
    return false;
  }
}