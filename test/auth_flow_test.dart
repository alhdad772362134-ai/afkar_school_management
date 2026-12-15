import 'package:flutter_test/flutter_test.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:afkar_school_management/main.dart';
import 'package:afkar_school_management/core/network/supabase_config.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  testWidgets('App handles unauthenticated state and shows login screen', (WidgetTester tester) async {
    await tester.pumpWidget(
      const ProviderScope(
        child: SchoolManagementApp(),
      ),
    );
    await tester.pumpAndSettle();

    expect(find.text('تسجيل الدخول للنظام'), findsOneWidget);
  });

  test('SupabaseConfig initialization failure handling test', () async {
    // Verify that accessing client before initialization throws StateError
    expect(() => SupabaseConfig.client, throwsA(isA<StateError>()));
  });
}
