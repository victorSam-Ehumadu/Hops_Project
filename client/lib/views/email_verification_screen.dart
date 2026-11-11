import 'dart:convert';
import 'package:crypto/crypto.dart';
import 'package:flutter/material.dart';
import 'package:shared_preferences/shared_preferences.dart';
import 'package:supabase_flutter/supabase_flutter.dart';
import 'package:client/utils/auth_error_messages.dart';
import 'package:client/widgets/hops_background_pattern.dart';

// Shown right after sign-up (and reusable after Account Management >
// Change Email) to confirm the account's email actually belongs to
// whoever's signing up — "a suggested form of email verification" per the
// original ask, implemented as: send a 6-digit code (send-verification-
// email Edge Function), let them enter it (verify_signup_email_otp RPC).
//
// A GATE, not a suggestion. This screen pops true only on a confirmed
// code, and root_gatekeeper.dart refuses to continue into the app on
// anything else — on signup AND on sign-in.
//
// That second half is the point. The account is created BEFORE this screen
// is pushed, so verification used to be trivially skippable: back out of
// the code screen, go to sign in, enter the details you had just typed,
// and you were in. The step existed and enforced nothing.
//
// It is still not hard-blocking, and must not become so. The code is sent
// by an Edge Function with real failure modes of its own — a Resend quota,
// a missing RESEND_API_KEY. Demanding a code our own server never managed
// to send would strand somebody on an account that already exists. So an
// escape appears once sending has actually failed; it returns them to the
// sign-in form rather than into the app, and says why.
class EmailVerificationScreen extends StatefulWidget {
  final String email;
  const EmailVerificationScreen({super.key, required this.email});

  @override
  State<EmailVerificationScreen> createState() => _EmailVerificationScreenState();
}

class _EmailVerificationScreenState extends State<EmailVerificationScreen> {
  final _otpController = TextEditingController();
  bool _busy = false;
  bool _sending = true;
  String? _error;

  @override
  void initState() {
    super.initState();
    _sendCode();
  }

  @override
  void dispose() {
    _otpController.dispose();
    super.dispose();
  }

  String _hashOf(String s) => sha256.convert(utf8.encode(s)).toString();

  Future<String?> _getToken() async {
    final prefs = await SharedPreferences.getInstance();
    return prefs.getString('saved_hops_token');
  }

  Future<void> _sendCode() async {
    setState(() {
      _sending = true;
      _error = null;
    });
    try {
      final token = await _getToken();
      // Guarded, rather than posting {'hops_token': null} and letting the
      // function answer 400. That round trip came back as "Your session has
      // expired — please sign in again", which is the wrong diagnosis AND
      // the wrong advice: there is no session to expire, the token was
      // never written. Signing in again is in fact the right fix here, but
      // only by accident, and the user had no way to know that.
      if (token == null || token.isEmpty) {
        setState(() {
          _sending = false;
          _error = "This device isn't signed in, so the code can't be sent. "
              "Sign in and verify from Account Management.";
        });
        return;
      }
      final res = await Supabase.instance.client.functions.invoke(
        'send-verification-email',
        body: {'hops_token': token},
      );
      // send-verification-email returns HTTP 200 with {ok: false} when the
      // provider call itself fails. functions.invoke() only throws on a
      // non-2xx response, so that {ok: false} body was previously never
      // checked here — the screen just sat on "we sent a code to you"
      // forever with nothing arriving, and no way to tell that apart from
      // a real code taking a moment.
      //
      // The `error` field distinguishes a quota (resolves on its own) from
      // a setup fault (does not) — see describeEmailSendFailure.
      final data = res.data;
      if (mounted && data is Map && data['ok'] == false) {
        setState(() => _error = describeEmailSendFailure(
              data['error'],
              skipHint: " Your account was created — sign in again once "
                  "email is working to finish verifying.",
            ));
      }
    } catch (e) {
      // functions.invoke throws on any non-2xx, so every server-side
      // rejection lands here as text rather than as the {ok:false} body
      // handled above. Nothing logged it, which is why "session expired"
      // could not be traced to which of the function's branches produced
      // it.
      debugPrint('send-verification-email failed: $e');
      if (mounted) setState(() => _error = describeAuthException(e));
    } finally {
      if (mounted) setState(() => _sending = false);
    }
  }

  Future<void> _verify() async {
    final otp = _otpController.text.trim();
    if (otp.length != 6) {
      setState(() => _error = "Enter the 6-digit code from your email.");
      return;
    }
    setState(() {
      _busy = true;
      _error = null;
    });
    try {
      final token = await _getToken();
      final ok = await Supabase.instance.client.rpc('verify_signup_email_otp', params: {
        'p_hops_token': token,
        'p_otp_hash': _hashOf(otp),
      }) as bool;

      if (!mounted) return;
      if (!ok) {
        setState(() {
          _busy = false;
          _error = "That code is incorrect or has expired — try again or resend the code.";
        });
        return;
      }
      Navigator.of(context).pop(true);
    } catch (e) {
      if (!mounted) return;
      setState(() {
        _busy = false;
        _error = describeAuthException(e);
      });
    }
  }

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final colors = theme.colorScheme;

    return Scaffold(
      body: Container(
        decoration: BoxDecoration(
          gradient: RadialGradient(
            center: const Alignment(-0.6, -0.4),
            radius: 1.2,
            colors: [colors.surface, theme.scaffoldBackgroundColor],
          ),
        ),
        child: HopsBackgroundPattern(
          child: SafeArea(
            child: SingleChildScrollView(
              padding: const EdgeInsets.all(24),
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  const SizedBox(height: 24),
                  Icon(Icons.mark_email_read_outlined, size: 56, color: colors.primary),
                  const SizedBox(height: 20),
                  Text("Verify your email", style: TextStyle(fontSize: 24, fontWeight: FontWeight.bold, color: colors.primary)),
                  const SizedBox(height: 10),
                  Text(
                    _sending
                        ? "Sending a code to ${widget.email}…"
                        : "We sent a 6-digit code to ${widget.email}. Enter it below to confirm it's really yours.",
                    style: TextStyle(fontSize: 14, color: colors.onSurface.withValues(alpha: 0.65), height: 1.4),
                  ),
                  const SizedBox(height: 28),
                  if (_error != null) ...[
                    Container(
                      padding: const EdgeInsets.symmetric(horizontal: 16, vertical: 12),
                      decoration: BoxDecoration(color: Colors.red.withValues(alpha: 0.08), borderRadius: BorderRadius.circular(12)),
                      child: Row(
                        children: [
                          const Icon(Icons.error_outline, color: Colors.redAccent, size: 18),
                          const SizedBox(width: 8),
                          Expanded(child: Text(_error!, style: const TextStyle(color: Colors.redAccent, fontSize: 12))),
                        ],
                      ),
                    ),
                    const SizedBox(height: 16),
                  ],
                  TextField(
                    controller: _otpController,
                    keyboardType: TextInputType.number,
                    maxLength: 6,
                    textAlign: TextAlign.center,
                    enabled: !_sending,
                    style: TextStyle(fontSize: 22, letterSpacing: 8, fontWeight: FontWeight.bold, color: colors.primary),
                    decoration: InputDecoration(
                      counterText: "",
                      hintText: "······",
                      filled: true,
                      fillColor: colors.surfaceContainerHighest,
                      border: OutlineInputBorder(borderRadius: BorderRadius.circular(20), borderSide: BorderSide.none),
                      contentPadding: const EdgeInsets.symmetric(vertical: 16),
                    ),
                  ),
                  Align(
                    alignment: Alignment.centerRight,
                    child: TextButton(
                      onPressed: _sending || _busy ? null : _sendCode,
                      child: Text("Resend code", style: TextStyle(color: colors.primary, fontSize: 12, fontWeight: FontWeight.bold)),
                    ),
                  ),
                  const SizedBox(height: 16),
                  SizedBox(
                    width: double.infinity,
                    height: 52,
                    child: ElevatedButton(
                      style: ElevatedButton.styleFrom(
                        backgroundColor: colors.primary,
                        foregroundColor: Colors.white,
                        shape: RoundedRectangleBorder(borderRadius: BorderRadius.circular(100)),
                      ),
                      onPressed: _busy || _sending ? null : _verify,
                      child: _busy
                          ? const SizedBox(width: 22, height: 22, child: CircularProgressIndicator(color: Colors.white, strokeWidth: 2))
                          : const Text("Verify", style: TextStyle(fontWeight: FontWeight.bold)),
                    ),
                  ),
                  // Popping anything other than true no longer continues
                  // into the app — root_gatekeeper treats this screen as a
                  // GATE on both signup and sign-in. So this is no longer
                  // "skip"; it is "come back to it", and the label says so.
                  //
                  // It appears only when sending the code actually failed.
                  // The code goes out via an Edge Function that can hit a
                  // Resend quota or a misconfigured key, and _error is set
                  // when that happens. Leaving somebody on a screen
                  // demanding a code our own server never sent, with no
                  // way off it, would strand them on an account that has
                  // ALREADY been created.
                  if (_error != null) ...[
                    const SizedBox(height: 8),
                    Center(
                      child: TextButton(
                        onPressed: _busy ? null : () => Navigator.of(context).pop(false),
                        child: Text(
                          "Try again later",
                          style: TextStyle(
                              color: colors.onSurface.withValues(alpha: 0.5),
                              fontSize: 13),
                        ),
                      ),
                    ),
                  ],
                ],
              ),
            ),
          ),
        ),
      ),
    );
  }
}
