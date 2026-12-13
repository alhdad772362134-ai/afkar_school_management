import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:afkar_school_management/main.dart';

void main() {
  testWidgets('School Management App startup test', (WidgetTester tester) async {
    // Build our app and trigger a frame.
    await tester.pumpWidget(
      const ProviderScope(
        child: SchoolManagementApp(),
      ),
    );

    // Verify that dashboard title is shown
    expect(find.text('نظام إدارة المدارس والمعاهد - أفكار'), findsOneWidget);
  });
}
