import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/notification_route.dart';

void main() {
  test(
    'Work notifications focus an assigned order and reject malformed IDs',
    () {
      const order = '9fac3538-160c-48a2-95d0-df74d1462f47';
      const task = {'kind': 'progress_reported', 'order_id': order};
      for (final data in [
        {...task, 'focus_work': true},
        {...task, 'order_title': 'Lunch boxes'},
      ]) {
        expect(taskDestination('member', data), '/member/work?order=$order');
        expect(taskDestination('leader', data), '/orders/$order/production');
        expect(taskDestination('buyer', data), isNull);
        expect(
          taskDestination('member', {...data, 'order_id': '$order/other'}),
          isNull,
        );
      }
      expect(taskDestination('member', task), '/member/work');
    },
  );

  test('Buyer decisions open the section with the next leader action', () {
    const order = '9fac3538-160c-48a2-95d0-df74d1462f47';
    const sections = {
      'follow_up_buyer': '/feasibility',
      'buyer_rejected': '/feasibility',
      'buyer_approved': '/production',
      'buyer_sample_approve': '/production',
      'buyer_sample_decline': '/production',
      'delivery_approve': '/accounts',
      'buyer_message': '',
      'delivery_decline': '',
    };
    for (final entry in sections.entries) {
      final task = {'kind': entry.key, 'order_id': order};
      expect(
        taskDestination('leader', task),
        '/orders/$order${entry.value}',
        reason: entry.key,
      );
      expect(taskDestination('member', task), '/member/work');
      expect(taskDestination('buyer', task), isNull);
    }
  });
}
