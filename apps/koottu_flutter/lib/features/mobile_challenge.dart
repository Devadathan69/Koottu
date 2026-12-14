import 'dart:async';

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../core/language.dart';
import '../core/phone.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/ui.dart';

/// The same SMS challenge is used for sign-in and for adding a number to an
/// existing account. The caller owns the distinct Supabase operations.
class MobileChallenge extends StatefulWidget {
  final Future<void> Function(String contact) send;
  final Future<void> Function(String contact, String code) verify;
  final ValueChanged<bool>? onBusy;
  final bool active;

  const MobileChallenge({
    super.key,
    required this.send,
    required this.verify,
    this.onBusy,
    this.active = true,
  });

  @override
  State<MobileChallenge> createState() => _MobileChallengeState();
}

class _MobileChallengeState extends State<MobileChallenge> with ApiActions {
  final mobile = TextEditingController(), otp = TextEditingController();
  String? sentTo;
  bool verified = false;
  // Keep this small UX guard in memory only. Supabase enforces server limits.
  final countdowns = <String, Timer>{};

  @override
  void didUpdateWidget(MobileChallenge oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (!widget.active) {
      otp.clear();
      error = null;
    }
  }

  @override
  void dispose() {
    for (final timer in countdowns.values) {
      timer.cancel();
    }
    otp.dispose();
    mobile.dispose();
    super.dispose();
  }

  void startCooldown(String target) {
    countdowns[target] = Timer.periodic(const Duration(seconds: 1), (t) {
      if (t.tick >= 60) {
        t.cancel();
        countdowns.remove(target);
      }
      if (widget.active && current == target) setState(() {});
    });
  }

  String? get current {
    if (sentTo != null) return sentTo;
    try {
      return normalizeMobile(mobile.text);
    } on ApiIssue {
      return null;
    }
  }

  Future<void> submit({bool resend = false}) async {
    if (busy || verified || !widget.active) return;
    widget.onBusy?.call(true);
    try {
      await act(() async {
        final number = sentTo ?? normalizeMobile(mobile.text);
        if (sentTo == null || resend) {
          if (countdowns.containsKey(number)) return;
          // A network failure may follow a successful send.
          startCooldown(number);
          await widget.send(number);
          if (!mounted || !widget.active) return;
          otp.clear();
          setState(() => sentTo = number);
          return;
        }
        await widget.verify(number, smsCode(otp.text));
        verified = true;
      });
    } finally {
      if (mounted) widget.onBusy?.call(false);
    }
  }

  void editNumber() {
    setState(() {
      sentTo = null;
      otp.clear();
      error = null;
    });
  }

  @override
  Widget build(BuildContext c) {
    if (!widget.active) return const SizedBox.shrink();
    final number = sentTo;
    final countdown = countdowns[current];
    final seconds = countdown == null ? 0 : 60 - countdown.tick;
    final wait = tr(c, 'resendSeconds').replaceAll('{seconds}', '$seconds');
    final challenge = StackList([
      if (number == null)
        TextField(
          key: const ValueKey('mobile-input'),
          controller: mobile,
          keyboardType: TextInputType.phone,
          inputFormatters: [
            TextInputFormatter.withFunction((old, value) {
              // The country code is always visible. Strip it from complete
              // pasted or autofilled Indian numbers, never truncate bad input.
              if (!value.composing.isCollapsed || value.text.length <= 10) {
                return value;
              }
              try {
                final local = normalizeMobile(value.text).substring(3);
                return TextEditingValue(
                  text: local,
                  selection: TextSelection.collapsed(offset: local.length),
                );
              } on ApiIssue {
                return value;
              }
            }),
          ],
          autofillHints: const [AutofillHints.telephoneNumberNational],
          textInputAction: TextInputAction.done,
          autocorrect: false,
          enabled: !busy,
          onChanged: (_) => setState(() => error = null),
          onSubmitted: (_) => submit(),
          decoration: InputDecoration(
            labelText: tr(c, 'mobileNumber'),
            floatingLabelBehavior: FloatingLabelBehavior.always,
            hintText: tr(c, 'mobileDigits'),
            prefixIcon: const Padding(
              padding: EdgeInsets.symmetric(horizontal: 12),
              child: Center(
                widthFactor: 1,
                child: DecoratedBox(
                  decoration: BoxDecoration(
                    border: Border(right: BorderSide(color: KoottuColors.line)),
                  ),
                  child: Padding(
                    padding: EdgeInsets.only(right: 12),
                    child: Text(
                      '+91',
                      style: TextStyle(
                        color: KoottuColors.word,
                        fontWeight: FontWeight.w700,
                      ),
                    ),
                  ),
                ),
              ),
            ),
          ),
        )
      else ...[
        Panel(
          StackList([
            Text(tr(c, 'smsSentTo')),
            Wrap(
              alignment: WrapAlignment.spaceBetween,
              crossAxisAlignment: WrapCrossAlignment.center,
              spacing: 8,
              children: [
                Text(
                  '+91 ••••••${number.substring(number.length - 4)}',
                  style: Theme.of(c).textTheme.titleMedium,
                ),
                TextButton(
                  onPressed: busy ? null : editNumber,
                  child: Text(tr(c, 'editNumber')),
                ),
              ],
            ),
          ], gap: 0),
          color: KoottuColors.leaf,
        ),
        TextField(
          key: const ValueKey('sms-code'),
          controller: otp,
          keyboardType: TextInputType.number,
          textInputAction: TextInputAction.done,
          autocorrect: false,
          enableSuggestions: false,
          enabled: !busy,
          autofillHints: const [AutofillHints.oneTimeCode],
          decoration: InputDecoration(labelText: tr(c, 'verificationCode')),
          onSubmitted: (_) => submit(),
          onChanged: (_) {
            if (error != null) setState(() => error = null);
          },
        ),
      ],
      ...feedback,
      ActionButton(
        number == null ? 'sendSmsCode' : 'verifyCode',
        number == null ? Icons.sms_outlined : Icons.lock_outline,
        busy || verified || (number == null && seconds > 0)
            ? null
            : () {
                if (sentTo == number) submit();
              },
      ),
      if (number != null)
        TextButton(
          onPressed: busy || seconds > 0 ? null : () => submit(resend: true),
          child: Text(seconds > 0 ? wait : tr(c, 'resendCode')),
        )
      else if (seconds > 0)
        Text(wait, textAlign: TextAlign.center),
    ]);
    return Semantics(
      container: true,
      explicitChildNodes: true,
      child: challenge,
    );
  }
}
