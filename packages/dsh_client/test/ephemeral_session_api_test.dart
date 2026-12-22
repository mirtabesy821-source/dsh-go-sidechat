import 'dart:async';

import 'package:dsh_client/dsh_client.dart';
import 'package:test/test.dart';

class _RecordingCarrier extends DshCarrier {
  _RecordingCarrier(this.reply);

  final Future<RpcResult> Function(String endpoint, Map<String, Object?> args) reply;
  final calls = <({String endpoint, Map<String, Object?> args})>[];

  @override
  String get kind => 'ephemeral-fixture';

  @override
  DshTracer? get tracer => null;

  @override
  Future<RpcResult> call(String endpoint, Map<String, Object?> args, {Duration? timeout}) {
    calls.add((endpoint: endpoint, args: args));
    return reply(endpoint, args);
  }

  @override
  Future<DshMuxLink> openLink(MuxOptions options) => throw StateError('unexpected link');

  @override
  Future<void> close() async {}
}

DshClient _client(_RecordingCarrier carrier) => DshClient.withCarrier(carrier);

void main() {
  test('createSession sends ephemeral only when requested and keeps old call shape', () async {
    final carrier = _RecordingCarrier((endpoint, args) async => const RpcOk({'sessionId': 's1', 'agentPreset': 'p'}));
    final client = _client(carrier);
    addTearDown(client.close);
    final created = await client.createSession(cwd: '/work', ephemeral: true);
    expect(created.sessionId, 's1');
    expect(carrier.calls.single.endpoint, 'session/create');
    expect(carrier.calls.single.args, {
      'request': {'cwd': '/work', 'ephemeral': true},
    });

    carrier.calls.clear();
    await client.createSession(cwd: '/work');
    expect(carrier.calls.single.args, {
      'request': {'cwd': '/work'},
    });
  });

  test('cancel forwards dispose only when requested', () async {
    final carrier = _RecordingCarrier((endpoint, args) async => const RpcOk({'accepted': true}));
    final client = _client(carrier);
    addTearDown(client.close);
    await client.cancel('s1', dispose: true);
    await client.cancel('s1');
    expect(carrier.calls.map((c) => c.endpoint), ['session/cancel', 'session/cancel']);
    expect(carrier.calls[0].args, {
      'request': {'sessionId': 's1', 'dispose': true},
    });
    expect(carrier.calls[1].args, {
      'request': {'sessionId': 's1'},
    });
  });

  test('ephemeral capability probe is side-effect free and distinguishes old and new Hosts', () async {
    RpcResult? next;
    final carrier = _RecordingCarrier((endpoint, args) async => next!);
    final client = _client(carrier);
    addTearDown(client.close);

    next = RpcError(DshRemoteException('session/ephemeral-options-conflict', 'conflict'));
    expect(await client.supportsEphemeralSessions(), isTrue);
    final probe = carrier.calls.single;
    expect(probe.endpoint, 'session/create');
    final request = probe.args['request']! as Map<String, Object?>;
    expect(request['ephemeral'], isTrue);
    expect(request['workspaceId'], startsWith('__dsh_go_ephemeral_probe_'));
    expect(request.containsKey('cwd'), isFalse);
    expect(request.containsKey('sessionId'), isFalse);

    next = RpcError(DshRemoteException('workspace/not-found', 'missing probe workspace'));
    expect(await client.supportsEphemeralSessions(), isFalse);

    next = RpcError(DshRemoteException('gateway/internal', 'secret host detail'));
    await expectLater(
      client.supportsEphemeralSessions(),
      throwsA(isA<DshRemoteException>().having((e) => e.code, 'code', 'gateway/internal')),
    );

    next = const RpcOk({'sessionId': 'unexpected'});
    await expectLater(client.supportsEphemeralSessions(), throwsA(isA<DshProtocolException>()));
  });

  test('dispose on a routed subagent is refused locally', () async {
    final carrier = _RecordingCarrier((endpoint, args) async => const RpcOk({}));
    final client = _client(carrier);
    addTearDown(client.close);
    client.routeSubagent(const SubagentAddress(parentSessionId: 'parent', childSessionId: 'child'));
    await expectLater(client.cancel('child', dispose: true), throwsA(isA<ArgumentError>()));
    expect(carrier.calls, isEmpty);
  });
}
