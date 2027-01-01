import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:afkar_school_management/core/sync/remote_sync_contract.dart';

class _ContractFakeAdapter implements RemoteOperationAdapter {
  final Map<String, String> _completed = {};
  int sideEffectCount = 0;

  @override
  Future<RemoteApplyResult> apply(RemoteOperationEnvelope operation) async {
    final key = '${operation.tenantId}:${operation.operationId}';
    final fingerprint = jsonEncode(operation.toCanonicalMap());
    final previous = _completed[key];
    if (previous != null) {
      if (previous != fingerprint) {
        throw const RemoteSyncFailure(
          kind: RemoteFailureKind.conflict,
          message: 'Idempotency key reused with a different request.',
        );
      }
      return const RemoteApplyResult(
        disposition: RemoteApplyDisposition.alreadyApplied,
      );
    }

    // Controlled fake only: a real implementation must make this reservation
    // and side effect atomic on the server.
    _completed[key] = fingerprint;
    sideEffectCount++;
    return const RemoteApplyResult(
      disposition: RemoteApplyDisposition.applied,
      serverReceipt: 'fake-receipt',
    );
  }
}

RemoteOperationEnvelope _operation({
  String operationId = 'outbox-1',
  String tenantId = 'tenant-1',
  Map<String, Object?> payload = const {'name': 'School'},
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
  group('RemoteOperationEnvelope', () {
    test('keeps payload immutable and preserves stable operation identity', () {
      final source = <String, Object?>{'name': 'School'};
      final envelope = _operation(payload: source);
      source['name'] = 'Changed';

      expect(envelope.operationId, 'outbox-1');
      expect(envelope.payload['name'], 'School');
      expect(
        () => envelope.payload['name'] = 'Changed',
        throwsUnsupportedError,
      );
    });

    test('rejects missing tenant scope and non-UTC timestamps', () {
      expect(
        () => RemoteOperationEnvelope(
          operationId: 'outbox-1',
          tenantId: ' ',
          resource: 'organizations',
          kind: RemoteOperationKind.create,
          recordId: 'record-1',
          payload: const {},
          createdAt: DateTime.utc(2027),
        ),
        throwsArgumentError,
      );

      expect(
        () => RemoteOperationEnvelope(
          operationId: 'outbox-1',
          tenantId: 'tenant-1',
          resource: 'organizations',
          kind: RemoteOperationKind.create,
          recordId: 'record-1',
          payload: const {},
          createdAt: DateTime(2027),
        ),
        throwsArgumentError,
      );
    });
  });

  group('RemoteOperationAdapter contract', () {
    test(
      'duplicate delivery returns alreadyApplied without repeating effect',
      () async {
        final adapter = _ContractFakeAdapter();
        final first = await adapter.apply(_operation());
        final replay = await adapter.apply(_operation());

        expect(first.disposition, RemoteApplyDisposition.applied);
        expect(replay.disposition, RemoteApplyDisposition.alreadyApplied);
        expect(adapter.sideEffectCount, 1);
      },
    );

    test('same key with different payload is a conflict', () async {
      final adapter = _ContractFakeAdapter();
      await adapter.apply(_operation());

      await expectLater(
        adapter.apply(_operation(payload: const {'name': 'Different'})),
        throwsA(
          isA<RemoteSyncFailure>().having(
            (failure) => failure.kind,
            'kind',
            RemoteFailureKind.conflict,
          ),
        ),
      );
      expect(adapter.sideEffectCount, 1);
    });

    test('tenant is part of the deduplication namespace', () async {
      final adapter = _ContractFakeAdapter();
      await adapter.apply(_operation(tenantId: 'tenant-a'));
      final otherTenant = await adapter.apply(_operation(tenantId: 'tenant-b'));

      expect(otherTenant.disposition, RemoteApplyDisposition.applied);
      expect(adapter.sideEffectCount, 2);
    });
  });

  test('only transient and ambiguous failures are automatically retryable', () {
    for (final kind in RemoteFailureKind.values) {
      final failure = RemoteSyncFailure(kind: kind, message: 'test');
      expect(
        failure.isRetryable,
        kind == RemoteFailureKind.transient ||
            kind == RemoteFailureKind.ambiguous,
      );
    }
  });
}
