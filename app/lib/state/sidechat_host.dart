// The one place the temporary side chat talks to the ephemeral-session
// client API. Keep these three calls together so an engine-contract rename is
// a one-file edit.

import 'package:dsh_client/dsh_client.dart';

/// Host support for temporary sessions must be probed without side effects
/// before any create: an old host would silently make a persistent session.
abstract final class SideChatHost {
  static Future<bool> supportsEphemeralSessions(DshClient client) async => await client.supportsEphemeralSessions();

  static Future<SessionCreated> createEphemeral(DshClient client, {String? cwd}) =>
      client.createSession(cwd: cwd, ephemeral: true);

  /// Fallback for official/unpatched remote hosts without ephemeral session support.
  static Future<SessionCreated> createStandard(DshClient client, {String? cwd}) =>
      client.createSession(cwd: cwd);

  /// Fences later input, cancels an in-flight turn, and destroys the host-side
  /// temporary session. Used for closing even when no turn is running.
  static Future<void> disposeEphemeral(DshClient client, String sessionId) =>
      client.cancel(sessionId, dispose: true);
}
