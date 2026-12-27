import '../../l10n/l10n.dart';

/// A saved turn may contain legacy exception text or a provider response.
/// Match only categories. The received text never becomes a display label.
String drawerFailure(String message) {
  if ([
    l10n.drawerModelAuth,
    l10n.drawerModelMissing,
    l10n.drawerModelLimit,
    l10n.drawerPending,
    l10n.commonTimedOut,
    l10n.commonConnectionFailed,
    l10n.studyConversationConflict,
  ].contains(message)) {
    return message;
  }
  if (RegExp(
    r'\b(401|403|unauthorized|oauth)\b|auth expired|鉴权|授权过期',
    caseSensitive: false,
  ).hasMatch(message)) {
    return l10n.drawerModelAuth;
  }
  if (RegExp(r'\b429\b|rate limit|限流', caseSensitive: false).hasMatch(message)) {
    return l10n.drawerModelLimit;
  }
  if (RegExp(r'\b(408|504)\b|time(d )?out|超时', caseSensitive: false).hasMatch(message)) {
    return l10n.commonTimedOut;
  }
  if (RegExp(r'未配置模型|模型未配置|no model', caseSensitive: false).hasMatch(message)) {
    return l10n.drawerModelMissing;
  }
  return l10n.drawerModelFailed;
}
