import 'dart:developer' as developer;

/// The app's only logger.
///
/// Privacy rule: log visit **ids** and error types only, never shop names or
/// notes. Logs end up in crash tools and device logs that other people read.
/// In production, [error] is where a crash reporter (Sentry, Crashlytics)
/// would be plugged in.
abstract final class AppLog {
  static void info(String message) =>
      developer.log(message, name: 'field_visits');

  static void warn(String message, [Object? error]) =>
      developer.log(message, name: 'field_visits', level: 900, error: error);

  static void error(String message, Object error, [StackTrace? stack]) =>
      developer.log(message,
          name: 'field_visits', level: 1000, error: error, stackTrace: stack);
}
