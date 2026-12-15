import 'package:flutter/material.dart';
import '../core/language.dart';
import '../core/session.dart';
import '../core/theme.dart';
import '../shared/ui.dart';

enum OrderStage {
  details('flowDetails', Icons.description_outlined),
  quotation('quote', Icons.request_quote_outlined),
  plan('flowWork', Icons.groups_outlined),
  production('flowMake', Icons.handyman_outlined),
  delivery('deliver', Icons.local_shipping_outlined),
  settlement('flowSettle', Icons.account_balance_wallet_outlined);

  final String label;
  final IconData icon;
  const OrderStage(this.label, this.icon);
}

enum OrderDestination {
  draft,
  feasibility,
  changes,
  plan,
  production,
  accounts,
  repeat,
}

/// The primary action navigates to an existing review step. It never writes or
/// approves on its own. Server-side checks remain authoritative after refresh.
class OrderFlow {
  const OrderFlow(
    this.stage,
    this.label,
    this.destination, {
    this.complete = false,
  });
  final OrderStage stage;
  final String label;
  final OrderDestination destination;
  final bool complete;

  static OrderFlow? forOrder(Json order) {
    final status = order['status'];
    if (status == 'cancelled') return null;
    if (status == 'draft' || status == 'clarifying') {
      return const OrderFlow(
        OrderStage.details,
        'reviewFields',
        OrderDestination.draft,
      );
    }
    final fields = order['spec']?['fields'];
    if (fields == null) return null;
    final revision = order['revision'];
    final approvals = (order['approvals'] as List? ?? const []).where(
      (a) => a['subject'] == 'delivery' && a['version'] == revision,
    );
    if (status == 'closed') {
      return const OrderFlow(
        OrderStage.settlement,
        'flowRepeat',
        OrderDestination.repeat,
        complete: true,
      );
    }
    if (status == 'settlement_pending' ||
        status == 'delivered' ||
        (status == 'paused' &&
            approvals.any((a) => a['decision'] == 'decline'))) {
      final delivered = approvals.any((a) => a['decision'] == 'approve');
      if ((order['corrections'] as List? ?? const []).any(
        (item) => item['status'] == 'pending',
      )) {
        return OrderFlow(
          delivered ? OrderStage.settlement : OrderStage.delivery,
          'resolve',
          OrderDestination.accounts,
        );
      }
      if (delivered || status == 'settlement_pending') {
        return const OrderFlow(
          OrderStage.settlement,
          'flowCloseReview',
          OrderDestination.accounts,
        );
      }
      return const OrderFlow(
        OrderStage.delivery,
        'flowCheckDelivery',
        OrderDestination.accounts,
      );
    }
    final inProgress = status == 'in_production';
    if (hasOpenChange(order)) {
      return OrderFlow(
        inProgress ? OrderStage.production : OrderStage.plan,
        'flowReviewChange',
        OrderDestination.changes,
      );
    }
    if (!inProgress && status != 'agreed') {
      final quote = order['quote'];
      final action = quote == null
          ? 'flowQuote'
          : quote['status'] == 'awaiting_approval'
          ? 'flowQuoteReady'
          : 'reviseQuote';
      return OrderFlow(
        OrderStage.quotation,
        action,
        OrderDestination.feasibility,
      );
    }
    if (order['sample_issue'] != null) {
      return OrderFlow(
        inProgress ? OrderStage.production : OrderStage.plan,
        'sampleReview',
        OrderDestination.plan,
      );
    }
    if (inProgress) {
      final inspect = (order['progress'] as List? ?? const []).any(
        (row) =>
            row['revision'] == revision &&
            row['delta'] > row['accepted'] + row['rejected'],
      );
      return OrderFlow(
        OrderStage.production,
        inspect ? 'flowInspect' : 'track',
        OrderDestination.production,
      );
    }

    // Match release eligibility per lot, including units carried to a new
    // revision. A confirmed cash plan alone does not imply a staffed order.
    final operation = fields['bottleneck'] ?? 'stitch';
    final offers = (order['assignments'] as List? ?? const []).where(
      (a) => a['revision'] == revision && a['operation'] == operation,
    );
    final lots = order['batches'] as List? ?? const [];
    final committed =
        lots.isNotEmpty &&
        lots.every((lot) {
          final accepted = offers
              .where(
                (a) =>
                    a['status'] == 'accepted' &&
                    (a['batch_id'] == null || a['batch_id'] == lot['id']),
              )
              .fold<int>(0, (sum, a) => sum + (a['quantity'] as int));
          return accepted >=
              lot['quantity'] - (lot['counts']?['carried']?[operation] ?? 0);
        });
    if (!committed) {
      return OrderFlow(
        OrderStage.plan,
        offers.any((a) => a['status'] == 'proposed')
            ? 'flowReviewWork'
            : 'proposeWork',
        OrderDestination.plan,
      );
    }
    if (order['plan']?['result']?['status'] != 'confirmed' ||
        order['quote']?['status'] != 'approved') {
      return const OrderFlow(
        OrderStage.plan,
        'checkPlan',
        OrderDestination.feasibility,
      );
    }
    return const OrderFlow(
      OrderStage.plan,
      'flowStart',
      OrderDestination.production,
    );
  }

  static bool hasOpenChange(Json order) =>
      (order['changes'] as List? ?? const []).any(
        (change) => const [
          'investigating',
          'awaiting_approval',
          'approved',
          'declined_pending_review',
        ].contains(change['status']),
      );
}

class OrderMilestones extends StatelessWidget {
  final OrderFlow flow;
  final VoidCallback? onNext;
  final bool simple;
  const OrderMilestones({
    required this.flow,
    required this.onNext,
    required this.simple,
    super.key,
  });

  @override
  Widget build(BuildContext c) {
    final step = tr(c, 'flowStage')
        .replaceFirst('{current}', (flow.stage.index + 1).toString())
        .replaceFirst('{count}', OrderStage.values.length.toString());
    final stageTitle = flow.complete
        ? tr(c, 'flowComplete')
        : tr(c, flow.stage.label);
    return Panel(
      StackList([
        if (flow.complete)
          TweenAnimationBuilder<double>(
            duration: MediaQuery.disableAnimationsOf(c)
                ? Duration.zero
                : const Duration(milliseconds: 420),
            tween: Tween(begin: .9, end: 1),
            curve: Curves.easeOutBack,
            builder: (_, scale, child) =>
                Transform.scale(scale: scale, child: child),
            child: const WorkflowArt(ArtScene.delivery, height: 88),
          ),
        Row(
          children: [
            Icon(
              flow.complete ? Icons.check_circle : flow.stage.icon,
              color: KoottuColors.green,
            ),
            const SizedBox(width: 10),
            Expanded(
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.start,
                children: [
                  if (!flow.complete)
                    Text(
                      step,
                      style: const TextStyle(
                        color: KoottuColors.muted,
                        fontSize: 13,
                      ),
                    ),
                  Semantics(
                    header: true,
                    liveRegion: flow.complete,
                    child: Text(
                      stageTitle,
                      style: Theme.of(c).textTheme.titleMedium,
                    ),
                  ),
                ],
              ),
            ),
          ],
        ),
        Semantics(
          label: tr(c, 'flowStages'),
          value: '$step · $stageTitle',
          excludeSemantics: true,
          child: Row(
            children: [
              for (final stage in OrderStage.values) ...[
                if (stage.index > 0)
                  Expanded(
                    child: Container(
                      height: 2,
                      color: stage.index <= flow.stage.index
                          ? KoottuColors.green
                          : KoottuColors.line,
                    ),
                  ),
                _Point(
                  done: flow.complete || stage.index < flow.stage.index,
                  current: stage == flow.stage,
                ),
              ],
            ],
          ),
        ),
        if (flow.complete)
          Text(tr(c, 'flowCompletionNote'))
        else if (flow.destination == OrderDestination.changes)
          Text(tr(c, 'flowCheckChanges'))
        else if (flow.destination == OrderDestination.draft)
          Text(tr(c, 'flowInput')),
        if (!flow.complete && !simple)
          Text(
            tr(c, 'flowNext'),
            style: const TextStyle(
              fontWeight: FontWeight.w600,
              color: KoottuColors.muted,
            ),
          ),
        ActionButton(
          flow.label,
          flow.complete ? Icons.copy_rounded : Icons.arrow_forward_rounded,
          onNext,
        ),
      ], gap: 10),
      color: flow.complete ? KoottuColors.leaf : KoottuColors.paper,
    );
  }
}

class _Point extends StatelessWidget {
  final bool done, current;
  const _Point({required this.done, required this.current});

  @override
  Widget build(BuildContext context) => Container(
    width: 20,
    height: 20,
    decoration: BoxDecoration(
      shape: BoxShape.circle,
      color: done ? KoottuColors.green : KoottuColors.paper,
      border: Border.all(
        color: done || current ? KoottuColors.green : KoottuColors.line,
        width: 2,
      ),
    ),
    alignment: Alignment.center,
    child: done
        ? const Icon(Icons.check_rounded, color: Colors.white, size: 14)
        : current
        ? const Icon(Icons.circle, color: KoottuColors.green, size: 8)
        : null,
  );
}
