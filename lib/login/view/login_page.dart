import 'package:my_app/security/biometric_service.dart';
import 'package:firebase_auth/firebase_auth.dart';
import 'package:flutter/material.dart';
import 'package:my_app/login/controller/login_controller.dart';
import 'package:my_app/route/route_constants.dart';
import 'package:provider/provider.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:my_app/theme/app_colors.dart';



class LoginScreen extends StatefulWidget {
  const LoginScreen({super.key});

  @override
  State<LoginScreen> createState() => _LoginScreenState();
}

class _LoginScreenState extends State<LoginScreen> {
  final _formKey = GlobalKey<FormState>();
  final _email = TextEditingController();
  final _password = TextEditingController();

  final _passwordFocus = FocusNode();

  bool _loading = false;
  bool _showPassword = false;
  bool _remember = false;

  static const _kRemember = 'login_remember_email';
  static const _kEmail = 'login_saved_email';

  @override
  void initState() {
    super.initState();
    _loadSaved();
    WidgetsBinding.instance.addPostFrameCallback((_) {
      context.read<LoginController>().reset();
    });
  }

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _passwordFocus.dispose();
    super.dispose();
  }

  /// Only the email is ever remembered, never the password.
  Future<void> _loadSaved() async {
    try {
      final p = await SharedPreferences.getInstance();
      final on = p.getBool(_kRemember) ?? false;
      final saved = p.getString(_kEmail) ?? '';
      if (!mounted || !on) return;
      setState(() {
        _remember = true;
        if (saved.isNotEmpty && _email.text.isEmpty) _email.text = saved;
      });
      if (saved.isNotEmpty) _passwordFocus.requestFocus();
    } catch (_) {}
  }

  Future<void> _saveChoice() async {
    try {
      final p = await SharedPreferences.getInstance();
      await p.setBool(_kRemember, _remember);
      if (_remember) {
        await p.setString(_kEmail, _email.text.trim());
      } else {
        await p.remove(_kEmail);
      }
    } catch (_) {}
  }

  void _submit(LoginController controller) {
    if (_loading || !_formKey.currentState!.validate()) return;
    _saveChoice();
    controller.login(_email.text.trim(), _password.text.trim());
  }

  @override
  Widget build(BuildContext context) {
    final controller = context.watch<LoginController>();
    final state = controller.state;

    _loading = state is LoginLoading;

    // Only a signed-in user moves on: a leftover LoginSuccess after signing
    // out must not. The splash screen does the rest of the sign-in steps
    // (pending invitations, org and role), so a fresh login gets the same
    // treatment as reopening the app.
    if (state is LoginSuccess && FirebaseAuth.instance.currentUser != null) {
      // Typing the password counts as unlocking for this run.
      BiometricService.instance.unlockedThisRun = true;
      WidgetsBinding.instance.addPostFrameCallback((_) {
        Navigator.pushReplacementNamed(context, splashRoute);
      });
    }

    if (state is LoginEmailNotVerified) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text("Please verify your email.")),
        );
      });
    }

    if (state is LoginNotEnrolled) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(
              content: Text("User authenticated but not enrolled. Enrol now.")),
        );
        Navigator.pushReplacementNamed(context, enrollmentRoute);
      });
    }

    if (state is LoginError) {
      WidgetsBinding.instance.addPostFrameCallback((_) {
        ScaffoldMessenger.of(context).showSnackBar(
          SnackBar(content: Text(state.message)),
        );
      });
    }

    return Scaffold(
      backgroundColor: AppColors.bg,
      body: SafeArea(
        child: Stack(
          children: [
            Center(
              child: SingleChildScrollView(
                padding: const EdgeInsets.all(24),
                child: ConstrainedBox(
                  constraints: const BoxConstraints(maxWidth: 420),
                  child: Column(
                    mainAxisSize: MainAxisSize.min,
                    children: [
                      Container(
                        width: 64,
                        height: 64,
                        decoration: BoxDecoration(
                          color: AppColors.primary,
                          borderRadius: BorderRadius.circular(18),
                        ),
                        child: const Icon(Icons.apartment_rounded,
                            color: Colors.white, size: 34),
                      ),
                      const SizedBox(height: 14),
                      const Text(
                        'Rental.AI',
                        style: TextStyle(
                          fontSize: 28,
                          fontWeight: FontWeight.w800,
                          color: AppColors.ink,
                        ),
                      ),
                      const SizedBox(height: 4),
                      const Text('Sign in to your account',
                          style: TextStyle(fontSize: 14.5, color: AppColors.muted)),
                      const SizedBox(height: 22),
                      Container(
                        padding: const EdgeInsets.all(20),
                        decoration: BoxDecoration(
                          color: AppColors.surface,
                          borderRadius: BorderRadius.circular(16),
                          border: Border.all(color: AppColors.border),
                        ),
                        child: Form(
                          key: _formKey,
                          child: AutofillGroup(
                            child: Column(
                              crossAxisAlignment: CrossAxisAlignment.stretch,
                              children: [
                                TextFormField(
                                  controller: _email,
                                  keyboardType: TextInputType.emailAddress,
                                  textInputAction: TextInputAction.next,
                                  autofillHints: const [AutofillHints.username, AutofillHints.email],
                                  autocorrect: false,
                                  enableSuggestions: false,
                                  decoration: const InputDecoration(
                                    labelText: 'Email',
                                    prefixIcon: Icon(Icons.mail_outline),
                                  ),
                                  onFieldSubmitted: (_) => _passwordFocus.requestFocus(),
                                  validator: (v) =>
                                      v == null || v.trim().isEmpty ? 'Enter your email' : null,
                                ),
                                const SizedBox(height: 14),
                                TextFormField(
                                  controller: _password,
                                  focusNode: _passwordFocus,
                                  obscureText: !_showPassword,
                                  textInputAction: TextInputAction.done,
                                  autofillHints: const [AutofillHints.password],
                                  decoration: InputDecoration(
                                    labelText: 'Password',
                                    prefixIcon: const Icon(Icons.lock_outline),
                                    suffixIcon: IconButton(
                                      tooltip: _showPassword ? 'Hide password' : 'Show password',
                                      icon: Icon(_showPassword
                                          ? Icons.visibility_off_outlined
                                          : Icons.visibility_outlined),
                                      onPressed: () =>
                                          setState(() => _showPassword = !_showPassword),
                                    ),
                                  ),
                                  onFieldSubmitted: (_) => _submit(controller),
                                  validator: (v) =>
                                      v == null || v.isEmpty ? 'Enter your password' : null,
                                ),
                                const SizedBox(height: 4),
                                Row(
                                  children: [
                                    Expanded(
                                      child: InkWell(
                                        borderRadius: BorderRadius.circular(8),
                                        onTap: () => setState(() => _remember = !_remember),
                                        child: Padding(
                                          padding: const EdgeInsets.symmetric(vertical: 6),
                                          child: Row(
                                            mainAxisSize: MainAxisSize.min,
                                            children: [
                                              SizedBox(
                                                width: 24,
                                                height: 24,
                                                child: Checkbox(
                                                  value: _remember,
                                                  visualDensity: VisualDensity.compact,
                                                  onChanged: (v) =>
                                                      setState(() => _remember = v ?? false),
                                                ),
                                              ),
                                              const SizedBox(width: 8),
                                              const Flexible(
                                                child: Text('Remember my email',
                                                    style: TextStyle(
                                                        fontSize: 13.5, color: AppColors.body)),
                                              ),
                                            ],
                                          ),
                                        ),
                                      ),
                                    ),
                                    TextButton(
                                      style: TextButton.styleFrom(minimumSize: const Size(0, 36)),
                                      onPressed: () =>
                                          Navigator.pushNamed(context, passwordResetRoute),
                                      child: const Text('Forgot password?'),
                                    ),
                                  ],
                                ),
                                const SizedBox(height: 10),
                                FilledButton(
                                  style: FilledButton.styleFrom(
                                      minimumSize: const Size.fromHeight(48)),
                                  onPressed: _loading ? null : () => _submit(controller),
                                  child: const Text('Sign in',
                                      style: TextStyle(fontSize: 16, fontWeight: FontWeight.w700)),
                                ),
                              ],
                            ),
                          ),
                        ),
                      ),
                      const SizedBox(height: 18),
                      Row(
                        mainAxisAlignment: MainAxisAlignment.center,
                        children: [
                          const Text('New here?',
                              style: TextStyle(color: AppColors.muted)),
                          TextButton(
                            onPressed: () =>
                                Navigator.pushReplacementNamed(context, enrollmentRoute),
                            child: const Text('Create an account'),
                          ),
                        ],
                      ),
                    ],
                  ),
                ),
              ),
            ),
            if (_loading)
              const ColoredBox(
                color: Colors.black26,
                child: Center(child: CircularProgressIndicator()),
              ),
          ],
        ),
      ),
    );
  }
}
