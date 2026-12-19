import 'package:flutter_test/flutter_test.dart';
import 'package:afkar_school_management/core/network/supabase_config.dart';

void main() {
  group('SupabaseConfig.isAllowedLocalHost', () {
    test('accepts localhost and emulator loopback aliases', () {
      expect(SupabaseConfig.isAllowedLocalHost('localhost'), isTrue);
      expect(SupabaseConfig.isAllowedLocalHost('127.0.0.1'), isTrue);
      expect(SupabaseConfig.isAllowedLocalHost('10.0.2.2'), isTrue);
    });

    test('accepts only RFC1918 IPv4 ranges', () {
      expect(SupabaseConfig.isAllowedLocalHost('10.0.0.5'), isTrue);
      expect(SupabaseConfig.isAllowedLocalHost('192.168.1.20'), isTrue);
      expect(SupabaseConfig.isAllowedLocalHost('172.16.0.0'), isTrue);
      expect(SupabaseConfig.isAllowedLocalHost('172.16.0.1'), isTrue);
      expect(SupabaseConfig.isAllowedLocalHost('172.31.255.254'), isTrue);
      expect(SupabaseConfig.isAllowedLocalHost('172.31.255.255'), isTrue);
    });

    test('rejects public, out-of-range, and malformed hosts', () {
      expect(SupabaseConfig.isAllowedLocalHost('172.15.0.1'), isFalse);
      expect(SupabaseConfig.isAllowedLocalHost('172.32.0.1'), isFalse);
      expect(SupabaseConfig.isAllowedLocalHost('172.99.1.2'), isFalse);
      expect(SupabaseConfig.isAllowedLocalHost('8.8.8.8'), isFalse);
      expect(SupabaseConfig.isAllowedLocalHost('10.example'), isFalse);
      expect(SupabaseConfig.isAllowedLocalHost('192.168.'), isFalse);
      expect(SupabaseConfig.isAllowedLocalHost('256.1.1.1'), isFalse);
    });
  });
}
