import 'dart:async';

import 'package:flutter/widgets.dart';

import '../../core/api.dart';
import '../../core/app_state.dart';
import '../../core/contracts.g.dart';
import '../../core/ui_views.dart';
import '../../l10n/l10n.dart';
import '../../widgets/states.dart';
import 'bot_ops.dart';

/// Runs the commands an assistant sends to this window and reports what
/// happened (docs/specs/0061-capability-gateway.md).
class UiCommandInbox {
  UiCommandInbox(this.app, this.views, this.context) {
    _events = app.events.where((e) => e['type'] == 'ui_command').listen((e) {
      if (e['data'] case final Map data) unawaited(_receive(UiCommandEvent.fromJson(data)));
    });
  }

  final AppState app;
  final UiViews views;
  final BuildContext context;
  late final StreamSubscription<Map<String, Object?>> _events;
  final _seen = <String>{};

  Future<void> _receive(UiCommandEvent command) async {
    final id = command.id, op = command.op;
    if (command.view != views.id || op is! Map) return;
    // A reconnected stream replays events. The caller of an old one has gone.
    if (DateTime.now().millisecondsSinceEpoch >= command.deadlineMs || !_seen.add(id)) return;
    if (_seen.length > 256) _seen.remove(_seen.first);
    OpOutcome outcome;
    if (!context.mounted) {
      return;
    } else if (views.screen.busy) {
      outcome = (state: 'stale', reason: l10n.assistantLearnerBusy, values: null);
    } else {
      try {
        outcome = await BotOps.run(context, op.cast<String, Object?>());
      } catch (_) {
        outcome = (state: 'failed', reason: l10n.commonFailed, values: null);
      }
    }
    // The page appears with the next frame; the answer includes its new view.
    await WidgetsBinding.instance.endOfFrame.timeout(const Duration(seconds: 1), onTimeout: () {});
    await views.flush();
    final report = UiCommandReport(
      view: views.id,
      state: outcome.state,
      reason: outcome.reason.isEmpty ? null : outcome.reason,
      values: outcome.values,
    );
    try {
      await app.api.post('/api/ui/commands/${Uri.encodeComponent(id)}/ack', report.toJson());
    } catch (_) {
      // Without this report the assistant reads the outcome as unknown.
    }
    // A setting that was only read is not worth a notice.
    final shown = outcome.state == 'done' && op['read'] == null;
    if (command.caller case final caller? when shown && context.mounted) {
      showToast(context, l10n.bridgeOperated(caller), action: l10n.commonStop, onAction: _stop);
    }
  }

  /// Withdraws every external grant; each later request needs a confirmation.
  Future<void> _stop() async {
    try {
      await app.api.delete('/api/desk-bridge/sessions/all');
      if (context.mounted) showToast(context, l10n.bridgeRevoked);
    } catch (error) {
      if (context.mounted) showToast(context, errorText(error), kind: ToastKind.error);
    }
  }

  void dispose() => unawaited(_events.cancel());
}
