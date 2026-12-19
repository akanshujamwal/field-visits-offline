/// Errors the app expects and knows how to explain to the agent.
///
/// [userMessage] is safe to show on screen: plain words, no internals.
/// The underlying cause is logged, never displayed.
sealed class AppException implements Exception {
  const AppException(this.userMessage, [this.cause]);

  final String userMessage;
  final Object? cause;

  @override
  String toString() => '$runtimeType: $userMessage${cause == null ? '' : ' ($cause)'}';
}

/// Input broke a rule (empty shop name, text too long).
class ValidationException extends AppException {
  const ValidationException(super.userMessage);
}

/// The phone's own storage failed: disk full, database locked or damaged.
class StorageException extends AppException {
  const StorageException(super.userMessage, [super.cause]);
}
