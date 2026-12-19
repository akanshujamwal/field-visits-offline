import 'package:characters/characters.dart';

import '../core/app_exceptions.dart';
import 'visit.dart';

/// What the agent typed, cleaned and checked. The form uses the same rules for
/// its inline messages, and the controller re-checks them before saving, so a
/// bad value cannot reach storage or the server through any path.
class VisitDraft {
  const VisitDraft._(this.shopName, this.outcome, this.note);

  static const shopNameMax = 80;
  static const noteMax = 500;

  final String shopName;
  final Outcome outcome;
  final String note;

  /// Cleans the input, then validates it. Throws [ValidationException].
  factory VisitDraft.create({
    required String shopName,
    required Outcome? outcome,
    required String note,
  }) {
    final name = cleanShopName(shopName);
    final cleanNote = cleanNoteText(note);
    final problem = validateShopName(name) ??
        (outcome == null ? 'Choose an outcome' : null) ??
        validateNote(cleanNote);
    if (problem != null) throw ValidationException(problem);
    return VisitDraft._(name, outcome!, cleanNote);
  }

  /// One line: control characters removed, runs of whitespace collapsed.
  static String cleanShopName(String raw) => raw
      .replaceAll(_controlChars, ' ')
      .replaceAll(RegExp(r'\s+'), ' ')
      .trim();

  /// Keeps line breaks and tabs, removes other control characters
  /// (null bytes, escape codes) that can corrupt logs or exports.
  static String cleanNoteText(String raw) =>
      raw.replaceAll(_controlCharsExceptNewline, '').trim();

  static String? validateShopName(String? raw) {
    final name = cleanShopName(raw ?? '');
    if (name.isEmpty) return 'Enter the shop name';
    if (name.characters.length < 2) return 'Shop name is too short';
    if (name.characters.length > shopNameMax) {
      return 'Keep the shop name under $shopNameMax characters';
    }
    return null;
  }

  static String? validateNote(String? raw) {
    final note = cleanNoteText(raw ?? '');
    if (note.characters.length > noteMax) {
      return 'Keep the note under $noteMax characters';
    }
    return null;
  }

  // Lengths count what the agent sees (grapheme clusters, the same unit as
  // the text field's counter), so an emoji counts as one.
  static final _controlChars = RegExp(r'[\x00-\x1F\x7F]');
  // Lengths count what the agent sees (grapheme clusters, the same unit as
  // the text field's counter), so an emoji counts as one.
  static final _controlCharsExceptNewline =
      RegExp(r'[\x00-\x08\x0B\x0C\x0E-\x1F\x7F]');
}
