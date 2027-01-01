import 'dart:async';

import 'package:flutter_test/flutter_test.dart';
import 'package:afkar_school_management/core/sync/remote_sync_contract.dart';

/// Test-only server model. Its serialized critical section represents one
/// atomic server transaction covering key reservation, effect, and receipt.
class _AtomicDeduplicationTestServer implements RemoteOperationAdapter {
  final Map<String, ({String fingerprint, String receipt})> _committed = {};
  Future<void> _tail = Future<void>.value();
  int sideEffectCount = 0;
  bool loseNextResponseAfterCommit = false;

  Future<T> _transaction<T>(Future<T> Function() action) async {
    final previous = _tail;
    final release = Completer<void>();
    _tail = release.future;
    await previous;
    try {
      return await action();
    } finally {
      release.complete();
    }
  }

  @override
  Future<RemoteApplyResult> apply(RemoteOperationEnvelope operation) {
    return _transaction(() async {
      final key = '${operation.tenantId}:${operation.operationId}';
      final fingerprint = operation.canonicalFingerprintInput;
      final existing = _committed[key];

      if (existing != null) {
        if (existing.fingerprint != fingerprint) {
          throw const RemoteSyncFailure(
            kind: RemoteFailureKind.conflict,
            message: 'Idempotency key reused with a different request.',
          );
        }
        return RemoteApplyResult(
          disposition: RemoteApplyDisposition.alreadyApplied,
          serverReceipt: existing.receipt,
        );
      }

      // In a real server this mutation and the side effect are committed by
      // one database transaction with a unique (tenant_id, operation_id) key.
      sideEffectCount++;
      const receipt = 'receipt-${1}';
      _committed[key] = (fingerprint: fingerprint, receipt: receipt);

      if (loseNextResponseAfterCommit) {
        loseNextResponseAfterCommit = false;
        throw const RemoteSyncFailure(
          kind: RemoteFailureKind.ambiguous,
          message: 'Response lost after server commit.',
        );
      }

      return const RemoteApplyResult(
        disposition: RemoteApplyDisposition.applied,
        serverReceipt: receipt,
      );
    });
  }
}

RemoteOperationEnvelope _operation({
  String operationId = 'outbox-1',
  String tenantId = 'tenant-1',
  Map<String, Object?> payload = const {
    'name': 'School',
    'settings': {'locale': 'ar', 'enabled': true},
  },
}) => RemoteOperationEnvelope(
  operationId: operationId,
  tenantId: tenantId,
  branchId: 'branch-1',
  resource: 'organizations',
  kind: RemoteOperationKind.create,
  recordId: 'record-1',
  payload: payload,
  createdAt: DateTime.utc(2027, 1, 1),
);

void main() {
  group('atomic idempotency protocol', () {
    test('concurrent duplicate requests apply the side effect once', () async {
      final server = _AtomicDeduplicationTestServer();

      final results = await Future.wait([
        server.apply(_operation()),
        server.apply(_operation()),
        server.apply(_operation()),
      ]);

      expect(server.sideEffectCount, 1);
      expect(results.map((result) => result.disposition).toSet(), {
        RemoteApplyDisposition.applied,
        RemoteApplyDisposition.alreadyApplied,
      });
      expect(
        results.where(
          (result) =>
              result.disposition == RemoteApplyDisposition.alreadyApplied,
        ),
        hasLength(2),
      );
    });

    test(
      'lost response after commit can be retried without duplicate effect',
      () async {
        final server = _AtomicDeduplicationTestServer()
          ..loseNextResponseAfterCommit = true;

        await expectLater(
          server.apply(_operation()),
          throwsA(
            isA<RemoteSyncFailure>().having(
              (failure) => failure.kind,
              'kind',
              RemoteFailureKind.ambiguous,
            ),
          ),
        );

        final retry = await server.apply(_operation());

        expect(retry.disposition, RemoteApplyDisposition.alreadyApplied);
        expect(retry.serverReceipt, isNotEmpty);
        expect(server.sideEffectCount, 1);
      },
    );

    test('same key with different canonical request is rejected', () async {
      final server = _AtomicDeduplicationTestServer();
      await server.apply(_operation());

      await expectLater(
        server.apply(
          _operation(
            payload: const {
              'name': 'Changed',
              'settings': {'locale': 'ar', 'enabled': true},
            },
          ),
        ),
        throwsA(
          isA<RemoteSyncFailure>().having(
            (failure) => failure.kind,
            'kind',
            RemoteFailureKind.conflict,
          ),
        ),
      );
      expect(server.sideEffectCount, 1);
    });

    test('deduplication key is isolated by tenant', () async {
      final server = _AtomicDeduplicationTestServer();
      await server.apply(_operation(tenantId: 'tenant-a'));
      final otherTenant = await server.apply(_operation(tenantId: 'tenant-b'));

      expect(otherTenant.disposition, RemoteApplyDisposition.applied);
      expect(server.sideEffectCount, 2);
    });

    test('canonical fingerprint ignores JSON object key order recursively', () {
      final first = _operation(
        payload: const {
          'name': 'School',
          'settings': {'locale': 'ar', 'enabled': true},
        },
      );
      final reordered = _operation(
        payload: const {
          'settings': {'enabled': true, 'locale': 'ar'},
          'name': 'School',
        },
      );

      expect(
        first.canonicalFingerprintInput,
        reordered.canonicalFingerprintInput,
      );
    });
  });
}
