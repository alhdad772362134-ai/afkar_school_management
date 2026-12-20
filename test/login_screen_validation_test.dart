// ignore_for_file: deprecated_member_use

import 'package:flutter/material.dart';
import 'package:flutter_riverpod/flutter_riverpod.dart';
import 'package:flutter_test/flutter_test.dart';

import 'package:afkar_school_management/features/auth/presentation/login_screen.dart';

void main() {
  testWidgets('login form requires an email and password', (tester) async {
    await tester.pumpWidget(
      const ProviderScope(child: MaterialApp(home: LoginScreen())),
    );

    await tester.tap(find.text('دخول'));
    await tester.pumpAndSettle();

    expect(find.text('يرجى إدخال البريد الإلكتروني'), findsOneWidget);
    expect(find.text('يرجى إدخال كلمة المرور'), findsOneWidget);
    expect(
      find.text(
        'تعذر تسجيل الدخول. تحقق من بيانات الدخول واتصالك ثم حاول مجدداً.',
      ),
      findsNothing,
    );
  });
}
