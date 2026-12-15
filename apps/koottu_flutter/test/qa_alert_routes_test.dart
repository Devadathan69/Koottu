import 'package:flutter_test/flutter_test.dart';
import 'package:koottu/core/notification_route.dart';

void main() {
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
