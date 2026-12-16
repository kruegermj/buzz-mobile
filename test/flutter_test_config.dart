import 'dart:async';

import 'package:buzz/features/channels/channels_provider.dart';
import 'package:buzz/features/channels/group_notice_fold.dart';
import 'package:buzz/shared/read_state/read_state_manager.dart';
import 'package:buzz/shared/relay/buzz_v1/activity_client.dart';
import 'package:buzz/shared/relay/relay_provider.dart';

/// Runs every test file as a push-capable build, so a plain `flutter test`
/// needs no `--dart-define=BUZZ_PUSH_GATEWAY_URL`. Tests of a build without a
/// gateway set [Env.debugPushGatewayUrlOverride] to `''` themselves.
/// Activity signature checks, group notice folds, read-state decrypts and `/buzz/v1` response
/// decodes run in place, so fake time can deliver them.
Future<void> testExecutable(FutureOr<void> Function() testMain) async {
  Env.debugPushGatewayUrlOverride = 'https://push.example';
  debugRunActivityChecks = (checks) async => checks();
  debugRunReadStateDecrypts = (decrypts) async => decrypts();
  debugRunGroupNoticeFold = (notices) async => foldGroupNotices(notices);
  debugRunBuzzV1Decode = _inPlace;
  await testMain();
}

Future<T> _inPlace<T>(T Function() decode) async => decode();
