import 'dart:async';

import 'session.dart';

final _uuid = RegExp(
  r'^[0-9a-f]{8}-(?:[0-9a-f]{4}-){3}[0-9a-f]{12}$',
  caseSensitive: false,
);

bool _validId(Object? id) =>
    id is String && id.length == 36 && _uuid.hasMatch(id);

/// No order, account, URL or role from the notification is trusted.
String notificationLocation(Object? id) =>
    _validId(id) ? '/inbox?task=$id' : '/inbox';

/// Both the inbox and notification taps use these fixed destinations.
String? taskDestination(String role, Json task) {
  if (role != 'leader' && role != 'member') return null;
  final kind = task['kind'];
  if (kind == 'join_requested' ||
      kind == 'invite_accept' ||
      kind == 'invite_decline') {
    return role == 'leader' ? '/leader/team' : null;
  }
  if (kind == 'assistance_consent_requested' ||
      kind == 'assisted_draft_prepared') {
    return '/consent';
  }
  final order = task['order_id'];
  if (!_validId(order) || kind == 'daily_leader_digest') return null;
  if (role == 'member') {
    if (kind == 'correction_resolved') return '/member/earnings';
    return task['focus_work'] == true || task['order_title'] is String
        ? '/member/work?order=$order'
        : '/member/work';
  }
  final section = switch (kind) {
    'change_requested' ||
    'change_review_required' ||
    'change_decision' ||
    'change_applied' ||
    'review_paused_work' ||
    'confirm_affected_batches' ||
    'follow_up_change' ||
    'original_terms_retained' => '/changes',
    'follow_up_buyer' ||
    'buyer_rejected' ||
    'review_funding_and_capacity' => '/feasibility',
    'delivery_approve' ||
    'correction_requested' ||
    'settlement_proposed' ||
    'review_payment_followup' ||
    'reconcile_payment_evidence' => '/accounts',
    'buyer_approved' ||
    'buyer_sample_approve' ||
    'buyer_sample_decline' ||
    'progress_reported' ||
    'review_deadline_and_reallocation' ||
    'assignment_accepted' ||
    'assignment_declined' ||
    'assignment_countered' ||
    'follow_up_assignment' => '/production',
    _ => '',
  };
  return '/orders/$order$section';
}

/// Require a live, scoped lookup even if the inbox was previously cached.
/// Never switch the current group or acknowledge a task just by opening it.
Future<String> resolveNotification(Session session, String id) async {
  final epoch = session.generation;
  final owner = session.person;
  final group = session.me?['group']?['id'];
  final role = session.role;
  if (session.token == null ||
      owner.isEmpty ||
      group == null ||
      session.me?['needs_consent'] == true ||
      !const {'leader', 'member', 'operator'}.contains(role)) {
    return '/';
  }
  if (!_validId(id)) return '/inbox';
  Json? task;
  try {
    task = await session
        .request('GET', '/me/tasks/$id')
        .timeout(const Duration(seconds: 8));
  } on ApiIssue {
    // A stale or foreign notification must not expose another account.
  } on TimeoutException {
    // The normal inbox can still show the current account's offline copy.
  }
  if (session.generation != epoch ||
      owner != session.person ||
      group != session.me?['group']?['id'] ||
      role != session.role ||
      session.token == null) {
    return '/';
  }
  if (task == null ||
      task['id'] != id ||
      task['group_id'] != group ||
      task['assignee_id'] != owner ||
      !const {'open', 'overdue', 'needs_attention'}.contains(task['status'])) {
    return '/inbox';
  }
  return taskDestination(role, task) ?? '/inbox';
}
