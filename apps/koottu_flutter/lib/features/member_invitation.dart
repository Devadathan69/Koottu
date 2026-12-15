import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:url_launcher/url_launcher.dart';
import '../core/language.dart';
import '../core/phone.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/forms.dart';
import '../shared/mobile_input.dart';
import '../shared/ui.dart';

Future<String?> showMemberInvitation(
  BuildContext context,
  Session api,
  Json group,
) {
  final generation = api.generation;
  final owner = api.person;
  final groupId = group['id'] as String;
  bool current() =>
      api.token != null &&
      api.generation == generation &&
      api.role == 'leader' &&
      api.person == owner &&
      api.me?['group']?['id'] == groupId &&
      (api.selectedGroup == null || api.selectedGroup == groupId);

  return showModalBottomSheet<String>(
    context: context,
    isScrollControlled: true,
    useSafeArea: true,
    backgroundColor: KoottuColors.paper,
    clipBehavior: Clip.antiAlias,
    constraints: const BoxConstraints(maxWidth: 520),
    shape: const RoundedRectangleBorder(
      borderRadius: BorderRadius.vertical(top: Radius.circular(28)),
    ),
    builder: (c) => ListenableBuilder(
      listenable: api,
      builder: (c, _) => Padding(
        padding: EdgeInsets.only(bottom: MediaQuery.viewInsetsOf(c).bottom),
        child: SafeArea(
          top: false,
          child: SingleChildScrollView(
            padding: const EdgeInsets.fromLTRB(20, 16, 20, 20),
            child: current()
                ? _InviteSheet(api, groupId, group['name'], current)
                : StackList([
                    Notice(tr(c, 'session_changed'), error: true),
                    TextButton(
                      onPressed: () => Navigator.pop(c),
                      child: Text(tr(c, 'done')),
                    ),
                  ]),
          ),
        ),
      ),
    ),
  );
}

class _InviteSheet extends StatefulWidget {
  const _InviteSheet(this.api, this.groupId, this.groupName, this.current);
  final Session api;
  final String groupId, groupName;
  final bool Function() current;

  @override
  State<_InviteSheet> createState() => _InviteSheetState();
}

class _InviteSheetState extends State<_InviteSheet> with ApiActions {
  final phone = TextEditingController(), email = TextEditingController();
  final attempts = <(String, String, String), String>{};
  String role = 'member';
  bool whatsApp = true, bindEmail = false, copied = false;
  String? fieldError, link, recipient;

  bool get usePhone => whatsApp && widget.api.phoneEnabled && !bindEmail;

  @override
  void dispose() {
    phone.dispose();
    email.dispose();
    super.dispose();
  }

  void changeContact({bool? channel}) {
    FocusScope.of(context).unfocus();
    setState(() {
      if (channel == null) {
        bindEmail = !bindEmail;
      } else {
        whatsApp = channel;
      }
      fieldError = error = null;
    });
  }

  Future<void> create() async {
    if (busy || link != null || !widget.current()) return;
    final String contact;
    if (usePhone) {
      try {
        contact = normalizeMobile(normalizeDigits(phone.text));
      } on ApiIssue {
        setState(() => fieldError = tr(context, 'invalid_mobile'));
        return;
      }
    } else {
      final value = normalizeBuyerContact(email.text);
      if (value == null || !value.contains('@')) {
        setState(() => fieldError = tr(context, 'signinEmailInvalid'));
        return;
      }
      contact = value;
    }
    FocusScope.of(context).unfocus();
    final delivery = whatsApp ? 'whatsapp' : 'email';
    // A retry after losing the server's acknowledgement must recover the
    // same invitation. Edited contacts, roles and channels are new requests.
    final key = attempts.putIfAbsent((
      delivery,
      contact,
      role,
    ), () => uuid.v4());
    await act(() async {
      final reply = await widget.api.request(
        'POST',
        '/groups/${widget.groupId}/invites',
        body: {'delivery': delivery, 'email': contact, 'role': role},
        key: key,
      );
      if (!mounted || !widget.current()) return;
      if (!whatsApp) {
        final status = reply['email_status'];
        if (!const {'queued', 'submitted', 'failed'}.contains(status)) {
          throw const ApiIssue('request_failed', 502);
        }
        Navigator.pop(context, status);
        return;
      }
      final url = reply['url'];
      if (url is! String || url.trim().isEmpty) {
        throw const ApiIssue('request_failed', 502);
      }
      setState(() {
        link = url;
        recipient = contact;
      });
    });
  }

  Widget channelButton(bool viaChat) {
    final selected = viaChat == whatsApp;
    return Semantics(
      selected: selected,
      inMutuallyExclusiveGroup: true,
      child: TextButton.icon(
        onPressed: busy
            ? null
            : () {
                if (!selected) changeContact(channel: viaChat);
              },
        style: TextButton.styleFrom(
          minimumSize: const Size(48, 48),
          backgroundColor: selected ? KoottuColors.paper : Colors.transparent,
          foregroundColor: selected ? KoottuColors.green : KoottuColors.muted,
          padding: const EdgeInsets.symmetric(horizontal: 6, vertical: 8),
          shape: RoundedRectangleBorder(
            borderRadius: BorderRadius.circular(12),
          ),
          elevation: selected ? 1 : 0,
          shadowColor: KoottuColors.green.withValues(alpha: .2),
        ),
        icon: Icon(
          viaChat ? Icons.chat_outlined : Icons.mail_outline,
          size: 20,
        ),
        label: Text(
          tr(context, viaChat ? 'inviteViaWhatsApp' : 'inviteViaEmail'),
        ),
      ),
    );
  }

  Widget form(BuildContext c) {
    final channel = DecoratedBox(
      decoration: BoxDecoration(
        color: KoottuColors.lavender,
        borderRadius: BorderRadius.circular(16),
      ),
      child: Padding(
        padding: const EdgeInsets.all(4),
        child: LayoutBuilder(
          builder: (c, box) {
            if (box.maxWidth < 18 * MediaQuery.textScalerOf(c).scale(14)) {
              return StackList([
                channelButton(true),
                channelButton(false),
              ], gap: 0);
            }
            return Row(
              children: [
                Expanded(child: channelButton(true)),
                Expanded(child: channelButton(false)),
              ],
            );
          },
        ),
      ),
    );
    return StackList([
      Semantics(label: tr(c, 'inviteMethod'), container: true, child: channel),
      Column(
        crossAxisAlignment: CrossAxisAlignment.start,
        children: [
          TextFormField(
            key: ValueKey(usePhone),
            controller: usePhone ? phone : email,
            enabled: !busy,
            keyboardType: usePhone
                ? TextInputType.phone
                : TextInputType.emailAddress,
            autocorrect: false,
            enableSuggestions: false,
            textInputAction: TextInputAction.done,
            inputFormatters: usePhone ? const [IndianMobileFormatter()] : null,
            onChanged: (_) {
              if (error != null || fieldError != null) {
                setState(() => fieldError = error = null);
              }
            },
            decoration: InputDecoration(
              labelText: tr(c, usePhone ? 'mobileNumber' : 'email'),
              floatingLabelBehavior: FloatingLabelBehavior.always,
              hintText: tr(c, usePhone ? 'invitePhoneHint' : 'inviteEmailHint'),
              hintMaxLines: 3,
              errorText: fieldError,
              errorMaxLines: 5,
              prefixIcon: usePhone
                  ? const MobilePrefix()
                  : const Icon(Icons.mail_outline),
            ),
          ),
          if (whatsApp && widget.api.phoneEnabled)
            TextButton.icon(
              onPressed: busy ? null : () => changeContact(),
              style: TextButton.styleFrom(padding: EdgeInsets.zero),
              icon: const Icon(Icons.swap_horiz, size: 19),
              label: Text(
                tr(c, usePhone ? 'inviteWhatsAppEmail' : 'inviteWhatsAppPhone'),
              ),
            ),
        ],
      ),
      DropdownButtonFormField<String>(
        isExpanded: true,
        initialValue: role,
        decoration: InputDecoration(
          labelText: tr(c, 'role'),
          prefixIcon: const Icon(Icons.badge_outlined),
        ),
        items: [
          for (final value in ['member', 'operator', 'leader'])
            DropdownMenuItem(value: value, child: Text(tr(c, value))),
        ],
        onChanged: busy
            ? null
            : (value) => setState(() {
                role = value ?? role;
                error = null;
              }),
      ),
      ...feedback,
      StackList([
        ActionButton(
          'createInvitation',
          Icons.person_add_outlined,
          busy ? null : create,
        ),
        if (whatsApp)
          Text(
            tr(c, 'inviteWhatsAppNote'),
            textAlign: TextAlign.center,
            style: const TextStyle(fontSize: 13, color: KoottuColors.muted),
          ),
      ], gap: 8),
    ], gap: 18);
  }

  Widget share(BuildContext c) {
    final text = tr(
      c,
      'whatsAppInvitation',
    ).replaceFirst('{group}', widget.groupName);
    final message = '$text\n\n$link';
    final contact = recipient!;
    final target = Uri.https(
      'wa.me',
      contact.startsWith('+') && !contact.contains('@')
          ? '/${contact.substring(1)}'
          : '/',
      {'text': message},
    );
    return StackList([
      Panel(SelectableText(message), color: KoottuColors.lavender),
      ...feedback,
      ActionButton(
        'openWhatsApp',
        Icons.chat_outlined,
        busy
            ? null
            : () => act(() async {
                if (!widget.current()) return;
                try {
                  if (await launchUrl(
                    target,
                    mode: LaunchMode.externalApplication,
                  )) {
                    return;
                  }
                } catch (_) {
                  // Keep the link available for manual sharing.
                }
                throw const ApiIssue('whatsAppInviteUnavailable', 503);
              }),
      ),
      OutlinedButton.icon(
        onPressed: busy
            ? null
            : () => act(() async {
                if (!widget.current()) return;
                try {
                  await Clipboard.setData(ClipboardData(text: link!));
                  if (mounted) setState(() => copied = true);
                } catch (_) {
                  throw const ApiIssue('selectToCopy', 503);
                }
              }),
        icon: Icon(copied ? Icons.check : Icons.copy_outlined),
        label: Text(tr(c, copied ? 'linkCopied' : 'copyLink')),
      ),
      TextButton(onPressed: () => Navigator.pop(c), child: Text(tr(c, 'done'))),
    ]);
  }

  @override
  Widget build(BuildContext c) => PopScope(
    canPop: !busy,
    child: StackList([
      Row(
        children: [
          CircleAvatar(
            backgroundColor: KoottuColors.lavender,
            foregroundColor: KoottuColors.green,
            radius: 23,
            child: Icon(
              link == null ? Icons.group_add_outlined : Icons.check_rounded,
            ),
          ),
          const SizedBox(width: 12),
          Expanded(
            child: Column(
              crossAxisAlignment: CrossAxisAlignment.start,
              children: [
                Text(
                  tr(c, link == null ? 'invite' : 'inviteViaWhatsApp'),
                  style: Theme.of(c).textTheme.titleLarge,
                ),
                Text(
                  widget.groupName,
                  maxLines: 2,
                  overflow: TextOverflow.ellipsis,
                  style: const TextStyle(color: KoottuColors.muted),
                ),
              ],
            ),
          ),
          IconButton(
            tooltip: MaterialLocalizations.of(c).closeButtonTooltip,
            onPressed: busy ? null : () => Navigator.pop(c),
            icon: const Icon(Icons.close),
          ),
        ],
      ),
      if (link == null) form(c) else share(c),
    ], gap: 20),
  );
}
