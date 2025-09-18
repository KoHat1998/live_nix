import 'dart:ui';
import 'package:flutter/material.dart';
import 'package:supabase_flutter/supabase_flutter.dart';

class AuthPage extends StatefulWidget {
  const AuthPage({super.key});

  @override
  State<AuthPage> createState() => _AuthPageState();
}

class _AuthPageState extends State<AuthPage> {
  final _email = TextEditingController();
  final _password = TextEditingController();
  final _emailFocus = FocusNode();
  final _pwdFocus = FocusNode();

  bool _isLogin = true;
  bool _loading = false;
  bool _obscure = true;

  @override
  void dispose() {
    _email.dispose();
    _password.dispose();
    _emailFocus.dispose();
    _pwdFocus.dispose();
    super.dispose();
  }

  bool get _emailValid {
    final v = _email.text.trim();
    return v.contains('@') && v.contains('.') && v.length >= 5;
  }

  bool get _pwdValid => _password.text.length >= 6;

  Future<void> _submit() async {
    if (_loading) return;
    if (!_emailValid || !_pwdValid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Please enter a valid email and password (min 6).')),
      );
      return;
    }

    setState(() => _loading = true);
    final supa = Supabase.instance.client;

    try {
      if (_isLogin) {
        await supa.auth.signInWithPassword(
          email: _email.text.trim(),
          password: _password.text,
        );
      } else {
        final res = await supa.auth.signUp(
          email: _email.text.trim(),
          password: _password.text,
        );
        if (mounted) {
          ScaffoldMessenger.of(context).showSnackBar(
            SnackBar(
              content: Text(
                res.user == null
                    ? 'Signup success. Check your email to verify, then log in.'
                    : 'Signup success. You can log in now.',
              ),
            ),
          );
          setState(() => _isLogin = true);
        }
      }
    } on AuthException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    } catch (_) {
      if (mounted) {
        ScaffoldMessenger.of(context)
            .showSnackBar(const SnackBar(content: Text('Something went wrong')));
      }
    } finally {
      if (mounted) setState(() => _loading = false);
    }
  }

  Future<void> _forgotPassword() async {
    if (!_emailValid) {
      ScaffoldMessenger.of(context).showSnackBar(
        const SnackBar(content: Text('Enter your email first.')),
      );
      _emailFocus.requestFocus();
      return;
    }
    try {
      await Supabase.instance.client.auth.resetPasswordForEmail(
        _email.text.trim(),
        // redirectTo: 'livenix://password-reset', // if you add a deep link
      );
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(
          const SnackBar(content: Text('Reset link sent. Check your email.')),
        );
      }
    } on AuthException catch (e) {
      if (mounted) {
        ScaffoldMessenger.of(context).showSnackBar(SnackBar(content: Text(e.message)));
      }
    }
  }

  @override
  Widget build(BuildContext context) {
    final canSubmit = _emailValid && _pwdValid && !_loading;

    return Scaffold(
      // Transparent app bar over the gradient
      extendBodyBehindAppBar: true,
      appBar: AppBar(
        backgroundColor: Colors.transparent,
        elevation: 0,
        foregroundColor: Colors.white,
        title: const Text('LiveNix'),
        centerTitle: true,
      ),
      body: Stack(
        children: [
          // Animated gradient background
          const _AnimatedGradientBackground(),
          // Subtle decorative blobs
          const _CornerAccentBlobs(),
          // Content
          SafeArea(
            child: Center(
              child: ConstrainedBox(
                constraints: const BoxConstraints(maxWidth: 420),
                child: Padding(
                  padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 24),
                  child: _GlassCard(
                    child: Column(
                      mainAxisSize: MainAxisSize.min,
                      children: [
                        const SizedBox(height: 8),
                        // Brand / Heading
                        Row(
                          mainAxisAlignment: MainAxisAlignment.center,
                          children: [
                            Icon(Icons.live_tv, color: Colors.white.withOpacity(.95), size: 28),
                            const SizedBox(width: 8),
                            Text(
                              _isLogin ? 'Welcome back' : 'Create account',
                              style: Theme.of(context).textTheme.titleLarge?.copyWith(
                                color: Colors.white,
                                fontWeight: FontWeight.w800,
                              ),
                            ),
                          ],
                        ),
                        const SizedBox(height: 4),
                        Text(
                          _isLogin
                              ? 'Sign in to continue streaming'
                              : 'Join LiveNix to start streaming',
                          style: Theme.of(context).textTheme.bodySmall?.copyWith(
                            color: Colors.white70,
                          ),
                        ),
                        const SizedBox(height: 20),

                        // Toggle
                        Container(
                          decoration: BoxDecoration(
                            color: Colors.white.withOpacity(.08),
                            borderRadius: BorderRadius.circular(12),
                            border: Border.all(color: Colors.white.withOpacity(.15)),
                          ),
                          padding: const EdgeInsets.all(6),
                          child: Row(
                            children: [
                              _SegmentButton(
                                label: 'Login',
                                selected: _isLogin,
                                onTap: () => setState(() => _isLogin = true),
                              ),
                              _SegmentButton(
                                label: 'Signup',
                                selected: !_isLogin,
                                onTap: () => setState(() => _isLogin = false),
                              ),
                            ],
                          ),
                        ),

                        const SizedBox(height: 16),

                        // Email
                        _FrostField(
                          controller: _email,
                          focusNode: _emailFocus,
                          hint: 'email@domain.com',
                          label: 'Email',
                          keyboardType: TextInputType.emailAddress,
                          textInputAction: TextInputAction.next,
                          onSubmitted: (_) => _pwdFocus.requestFocus(),
                          errorText: _email.text.isEmpty || _emailValid ? null : 'Invalid email',
                          prefixIcon: Icons.mail_outline,
                        ),
                        const SizedBox(height: 12),

                        // Password
                        _FrostField(
                          controller: _password,
                          focusNode: _pwdFocus,
                          hint: '••••••••',
                          label: 'Password (min 6)',
                          obscureText: _obscure,
                          textInputAction: TextInputAction.done,
                          onSubmitted: (_) => _submit(),
                          errorText: _password.text.isEmpty || _pwdValid ? null : 'Too short',
                          prefixIcon: Icons.lock_outline,
                          suffix: IconButton(
                            tooltip: _obscure ? 'Show password' : 'Hide password',
                            icon: Icon(_obscure ? Icons.visibility : Icons.visibility_off,
                                color: Colors.white70),
                            onPressed: () => setState(() => _obscure = !_obscure),
                          ),
                        ),

                        if (_isLogin) ...[
                          const SizedBox(height: 8),
                          Align(
                            alignment: Alignment.centerRight,
                            child: TextButton(
                              onPressed: _forgotPassword,
                              style: TextButton.styleFrom(
                                foregroundColor: Colors.white,
                              ),
                              child: const Text('Forgot password?'),
                            ),
                          ),
                        ],

                        const SizedBox(height: 16),

                        // Submit
                        SizedBox(
                          width: double.infinity,
                          height: 48,
                          child: ElevatedButton(
                            onPressed: canSubmit ? _submit : null,
                            style: ElevatedButton.styleFrom(
                              elevation: 0,
                              foregroundColor: Colors.white,
                              backgroundColor: Colors.white.withOpacity(.12),
                              disabledBackgroundColor: Colors.white.withOpacity(.06),
                              shape: RoundedRectangleBorder(
                                borderRadius: BorderRadius.circular(14),
                              ),
                            ).merge(
                              ButtonStyle(
                                overlayColor: MaterialStatePropertyAll(
                                  Colors.white.withOpacity(.12),
                                ),
                              ),
                            ),
                            child: _loading
                                ? const SizedBox(
                              width: 18,
                              height: 18,
                              child: CircularProgressIndicator(
                                color: Colors.white,
                                strokeWidth: 2,
                              ),
                            )
                                : ShaderMask(
                              shaderCallback: (r) => const LinearGradient(
                                colors: [Color(0xFF7DDFF8), Color(0xFF8B5CF6), Color(0xFFF472B6)],
                                begin: Alignment.centerLeft,
                                end: Alignment.centerRight,
                              ).createShader(r),
                              blendMode: BlendMode.srcIn,
                              child: Text(
                                _isLogin ? 'Login' : 'Create account',
                                style: const TextStyle(
                                  fontWeight: FontWeight.w800,
                                  letterSpacing: .3,
                                  fontSize: 16,
                                ),
                              ),
                            ),
                          ),
                        ),

                        const SizedBox(height: 10),

                        // Change mode
                        TextButton(
                          onPressed: () => setState(() => _isLogin = !_isLogin),
                          style: TextButton.styleFrom(foregroundColor: Colors.white),
                          child: Text(
                            _isLogin
                                ? "Don't have an account? Sign up"
                                : 'Already have an account? Log in',
                          ),
                        ),
                      ],
                    ),
                  ),
                ),
              ),
            ),
          ),
        ],
      ),
    );
  }
}

/// ---------- Reusable UI bits ----------

class _AnimatedGradientBackground extends StatelessWidget {
  const _AnimatedGradientBackground();

  @override
  Widget build(BuildContext context) {
    // Subtle animated sweep/linear gradient combo
    return Container(
      decoration: const BoxDecoration(
        gradient: LinearGradient(
          colors: [Color(0xFF0F172A), Color(0xFF1E293B), Color(0xFF111827)],
          begin: Alignment.topLeft,
          end: Alignment.bottomRight,
        ),
      ),
      child: Container(
        decoration: const BoxDecoration(
          gradient: RadialGradient(
            radius: 1.2,
            center: Alignment(-0.6, -0.7),
            colors: [Color(0x3325D2F8), Color(0x00000000)],
          ),
        ),
      ),
    );
  }
}

class _CornerAccentBlobs extends StatelessWidget {
  const _CornerAccentBlobs();

  @override
  Widget build(BuildContext context) {
    return IgnorePointer(
      child: Stack(
        children: [
          Positioned(
            top: -60,
            right: -40,
            child: _GlowBlob(
              size: 220,
              colors: const [Color(0xFF8B5CF6), Color(0xFFF472B6)],
            ),
          ),
          Positioned(
            bottom: -80,
            left: -40,
            child: _GlowBlob(
              size: 240,
              colors: const [Color(0xFF22D3EE), Color(0xFF2563EB)],
            ),
          ),
        ],
      ),
    );
  }
}

class _GlowBlob extends StatelessWidget {
  const _GlowBlob({required this.size, required this.colors});
  final double size;
  final List<Color> colors;

  @override
  Widget build(BuildContext context) {
    return Container(
      width: size, height: size,
      decoration: BoxDecoration(
        shape: BoxShape.circle,
        gradient: RadialGradient(
          colors: colors.map((c) => c.withOpacity(.35)).toList(),
        ),
        boxShadow: [
          BoxShadow(
            color: colors.first.withOpacity(.25),
            blurRadius: 60,
            spreadRadius: 20,
          )
        ],
      ),
    );
  }
}

class _GlassCard extends StatelessWidget {
  const _GlassCard({required this.child});
  final Widget child;

  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(20),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 14, sigmaY: 14),
        child: Container(
          padding: const EdgeInsets.fromLTRB(18, 18, 18, 16),
          decoration: BoxDecoration(
            color: Colors.white.withOpacity(.06),
            borderRadius: BorderRadius.circular(20),
            border: Border.all(color: Colors.white.withOpacity(.15)),
            boxShadow: [
              BoxShadow(
                color: Colors.black.withOpacity(.25),
                blurRadius: 20,
                spreadRadius: 2,
              ),
            ],
          ),
          child: child,
        ),
      ),
    );
  }
}

class _SegmentButton extends StatelessWidget {
  const _SegmentButton({required this.label, required this.selected, this.onTap});
  final String label;
  final bool selected;
  final VoidCallback? onTap;

  @override
  Widget build(BuildContext context) {
    final bg = selected ? Colors.white : Colors.transparent;
    final fg = selected ? Colors.black : Colors.white70;
    return Expanded(
      child: InkWell(
        borderRadius: BorderRadius.circular(10),
        onTap: onTap,
        child: Container(
          height: 42,
          alignment: Alignment.center,
          decoration: BoxDecoration(
            color: bg,
            borderRadius: BorderRadius.circular(10),
          ),
          child: Text(
            label,
            style: TextStyle(
              color: fg,
              fontWeight: FontWeight.w700,
              letterSpacing: .2,
            ),
          ),
        ),
      ),
    );
  }
}

class _FrostField extends StatefulWidget {
  const _FrostField({
    required this.controller,
    required this.label,
    this.hint,
    this.obscureText = false,
    this.textInputAction,
    this.onSubmitted,
    this.keyboardType,
    this.errorText,
    this.prefixIcon,
    this.suffix,
    this.focusNode,
  });

  final TextEditingController controller;
  final String label;
  final String? hint;
  final bool obscureText;
  final TextInputAction? textInputAction;
  final void Function(String)? onSubmitted;
  final TextInputType? keyboardType;
  final String? errorText;
  final IconData? prefixIcon;
  final Widget? suffix;
  final FocusNode? focusNode;

  @override
  State<_FrostField> createState() => _FrostFieldState();
}

class _FrostFieldState extends State<_FrostField> {
  @override
  Widget build(BuildContext context) {
    return ClipRRect(
      borderRadius: BorderRadius.circular(14),
      child: BackdropFilter(
        filter: ImageFilter.blur(sigmaX: 10, sigmaY: 10),
        child: TextField(
          controller: widget.controller,
          focusNode: widget.focusNode,
          obscureText: widget.obscureText,
          keyboardType: widget.keyboardType,
          textInputAction: widget.textInputAction,
          onSubmitted: widget.onSubmitted,
          style: const TextStyle(color: Colors.white, fontWeight: FontWeight.w600),
          decoration: InputDecoration(
            filled: true,
            fillColor: Colors.white.withOpacity(.06),
            labelText: widget.label,
            labelStyle: const TextStyle(color: Colors.white70),
            hintText: widget.hint,
            hintStyle: const TextStyle(color: Colors.white54),
            errorText: widget.errorText,
            errorStyle: const TextStyle(color: Color(0xFFFFB4AB)),
            border: InputBorder.none,
            prefixIcon: widget.prefixIcon != null
                ? Icon(widget.prefixIcon, color: Colors.white70)
                : null,
            suffixIcon: widget.suffix,
            contentPadding: const EdgeInsets.symmetric(horizontal: 14, vertical: 14),
          ),
        ),
      ),
    );
  }
}
