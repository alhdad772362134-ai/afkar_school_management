import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:path_provider/path_provider.dart';
import 'package:path/path.dart' as p;

import 'dart:io';

QueryExecutor openConnection() {
  return LazyDatabase(() async {
    final isTest =
        Platform.environment.containsKey('FLUTTER_TEST') ||
        Platform.executable.contains('test');
    if (isTest) {
      return NativeDatabase.memory();
    }
    final dbFolder = await getApplicationDocumentsDirectory();
    final file = File(p.join(dbFolder.path, 'afkar_school.sqlite'));
    return NativeDatabase.createInBackground(file);
  });
}
