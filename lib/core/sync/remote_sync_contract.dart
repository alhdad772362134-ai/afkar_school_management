import 'dart:convert';

/// Stable, tenant-scoped contract for remote outbox operations.
///
/// This is the target adapter contract. The existing [RemoteSyncAdapter] used
/// by SyncWorker remains a temporary queue-row bridge until a later step adds
/// tenant metadata to the local outbox and migrates the worker deliberately.
enum RemoteOperationKind { create, update, delete }

enum RemoteApplyDisposition { applied, alreadyApplied }

enum RemoteFailureKind {
  transient,
  ambiguous,
  unauthorized,
  conflict,
  unsupportedOperation,
  validation,
  permanent,
}

/// Immutable operation envelope sent across the remote adapter boundary.
///
/// [operationId] MUST be the original local outbox ID and remain unchanged
/// across retries/recovery. [tenantId] is mandatory; [branchId] narrows scope
/// where the resource is branch-owned. Payloads must contain only the fields
/// required by the allow-listed resource/action.
class RemoteOperationEnvelope {
  RemoteOperationEnvelope({
    required this.operationId,
    required this.tenantId,
    this.branchId,
    required this.resource,
    required this.kind,
    required this.recordId,
    required Map<String, Object?> payload,
    required this.createdAt,
    this.schemaVersion = 1,
  }) : payload = Map.unmodifiable(payload) {
    _requireText(operationId, 'operationId');
    _requireText(tenantId, 'tenantId');
    _requireText(resource, 'resource');
    _requireText(recordId, 'recordId');
    if (branchId != null) _requireText(branchId!, 'branchId');
    if (schemaVersion < 1) {
      throw ArgumentError.value(schemaVersion, 'schemaVersion');
    }
    if (!createdAt.isUtc) {
      throw ArgumentError.value(createdAt, 'createdAt', 'Must be UTC.');
    }
  }

  final String operationId;
  final String tenantId;
  final String? branchId;
  final String resource;
  final RemoteOperationKind kind;
  final String recordId;
  final Map<String, Object?> payload;
  final DateTime createdAt;
  final int schemaVersion;

  static void _requireText(String value, String name) {
    if (value.trim().isEmpty) {
      throw ArgumentError.value(value, name, 'Must not be empty.');
    }
  }

  Map<String, Object?> toCanonicalMap() => {
    'operationId': operationId,
    'tenantId': tenantId,
    'branchId': branchId,
    'resource': resource,
    'kind': kind.name,
    'recordId': recordId,
    'payload': payload,
    'createdAt': createdAt.toIso8601String(),
    'schemaVersion': schemaVersion,
  };

  /// Deterministic JSON input for a server-side cryptographic fingerprint.
  ///
  /// Object keys are sorted recursively; array order is preserved. A server
  /// implementation must use the same canonicalization rules (or a formally
  /// specified equivalent) before hashing the request.
  String get canonicalFingerprintInput =>
      jsonEncode(_canonicalize(toCanonicalMap()));

  static Object? _canonicalize(Object? value) {
    if (value == null || value is String || value is num || value is bool) {
      return value;
    }
    if (value is List) {
      return value.map(_canonicalize).toList(growable: false);
    }
    if (value is Map) {
      final keys = value.keys.toList();
      if (keys.any((key) => key is! String)) {
        throw ArgumentError('Canonical JSON object keys must be strings.');
      }
      keys.sort((a, b) => (a as String).compareTo(b as String));
      return <String, Object?>{
        for (final key in keys)
          (key as String): _canonicalize(value[key]),
      };
    }
    throw ArgumentError(
      'Unsupported canonical JSON value: ${value.runtimeType}.',
    );
  }
}

class RemoteApplyResult {
  const RemoteApplyResult({required this.disposition, this.serverReceipt});

  final RemoteApplyDisposition disposition;
  final String? serverReceipt;
}

/// Typed failure returned by adapters. Raw credentials, tokens, and payload
/// contents must never be copied into [message] or logs.
class RemoteSyncFailure implements Exception {
  const RemoteSyncFailure({
    required this.kind,
    required this.message,
    this.retryAfter,
  });

  final RemoteFailureKind kind;
  final String message;
  final Duration? retryAfter;

  bool get isRetryable =>
      kind == RemoteFailureKind.transient ||
      kind == RemoteFailureKind.ambiguous;

  @override
  String toString() => 'RemoteSyncFailure(${kind.name}: $message)';
}

/// Implementations must enforce tenant scope and server-side idempotency.
///
/// The server must atomically reserve (tenantId, operationId), validate the
/// request fingerprint, apply the side effect, and persist the result. A
/// repeated key with the same fingerprint returns alreadyApplied; the same
/// key with a different fingerprint is a conflict. Client-side deduplication
/// alone is not sufficient.
abstract interface class RemoteOperationAdapter {
  Future<RemoteApplyResult> apply(RemoteOperationEnvelope operation);
}
