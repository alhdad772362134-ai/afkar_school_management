import 'package:supabase_flutter/supabase_flutter.dart';

class SupabaseConfig {
  static const String supabaseUrl = String.fromEnvironment('SUPABASE_URL');
  static const String supabasePublishableKey = String.fromEnvironment(
    'SUPABASE_PUBLISHABLE_KEY',
    defaultValue: String.fromEnvironment('SUPABASE_ANON_KEY'),
  );

  static bool _isInitialized = false;
  static Object? _initializationError;

  static bool get isInitialized => _isInitialized;
  static Object? get initializationError => _initializationError;

  static bool get hasValidConfiguration {
    final uri = Uri.tryParse(supabaseUrl);
    final isSecureRemote =
        uri != null && uri.scheme == 'https' && uri.host.isNotEmpty;
    final localHost =
        uri != null &&
        uri.scheme == 'http' &&
        (uri.host == 'localhost' ||
            uri.host == '127.0.0.1' ||
            uri.host == '10.0.2.2' ||
            uri.host.startsWith('192.168.') ||
            uri.host.startsWith('10.') ||
            uri.host.startsWith('172.'));

    return (isSecureRemote || localHost) &&
        supabasePublishableKey.isNotEmpty &&
        !supabasePublishableKey.startsWith('placeholder');
  }

  static Future<void> initialize() async {
    if (!hasValidConfiguration) {
      _initializationError = StateError(
        'مرر SUPABASE_URL و SUPABASE_PUBLISHABLE_KEY عبر --dart-define لتشغيل الاتصال.',
      );
      throw _initializationError!;
    }

    try {
      await Supabase.initialize(
        url: supabaseUrl,
        publishableKey: supabasePublishableKey,
        authOptions: const FlutterAuthClientOptions(
          authFlowType: AuthFlowType.pkce,
        ),
      );
      _isInitialized = true;
      _initializationError = null;
    } catch (error) {
      _isInitialized = false;
      _initializationError = error;
      rethrow;
    }
  }

  static SupabaseClient get client {
    if (!_isInitialized) {
      throw StateError('Supabase is not initialized: $_initializationError');
    }
    return Supabase.instance.client;
  }
}
