import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';

import 'package:afkar_school_management/main.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('School Management App redirects to login when unauthenticated', (WidgetTester tester) async {
    // Build our app and trigger a frame.
    await tester.pumpWidget(
      const ProviderScope(
        child: SchoolManagementApp(),
      ),
    );
    await tester.pumpAndSettle();

    // Verify that login screen is shown when unauthenticated
    expect(find.text('تسجيل الدخول للنظام'), findsOneWidget);
  });
}
