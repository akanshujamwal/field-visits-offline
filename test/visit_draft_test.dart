import 'package:field_visits/core/app_exceptions.dart';
import 'package:field_visits/models/visit.dart';
import 'package:field_visits/models/visit_draft.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  VisitDraft draft(String shop,
          {Outcome? outcome = Outcome.followUp, String note = ''}) =>
      VisitDraft.create(shopName: shop, outcome: outcome, note: note);

  test('cleans spacing and control characters from the shop name', () {
    expect(draft('  Sharma \t General\nStore\u0000 ').shopName,
        'Sharma General Store');
  });

  test('keeps line breaks in the note but strips other control characters',
      () {
    expect(draft('Shop', note: ' line 1\nline 2\u0007\u001b[31m ').note,
        'line 1\nline 2[31m');
  });

  test('rejects an empty or blank shop name', () {
    expect(() => draft('   '), throwsA(isA<ValidationException>()));
    expect(() => draft('\u0000\u0001'), throwsA(isA<ValidationException>()));
  });

  test('rejects a one-character shop name', () {
    expect(VisitDraft.validateShopName('A'), 'Shop name is too short');
  });

  test('rejects a missing outcome', () {
    expect(
      () => draft('Shop', outcome: null),
      throwsA(isA<ValidationException>()
          .having((e) => e.userMessage, 'message', 'Choose an outcome')),
    );
  });

  test('enforces length limits in visible characters', () {
    expect(VisitDraft.validateShopName('a' * 80), isNull);
    expect(VisitDraft.validateShopName('a' * 81), isNotNull);
    // A family emoji is several code points but one visible character.
    expect(VisitDraft.validateShopName('👨‍👩‍👧' * 80), isNull);
    expect(VisitDraft.validateNote('n' * 501), isNotNull);
  });

  test('SQL-looking text is stored as plain text', () {
    const sneaky = "Robert'); DROP TABLE visits;--";
    expect(draft(sneaky).shopName, sneaky);
  });

  test('Visit.fromRow rejects damaged rows with a FormatException', () {
    final good = Visit(
      id: 'a',
      shopName: 'Shop',
      outcome: Outcome.orderPlaced,
      note: '',
      createdAt: DateTime(2026),
    ).toRow();
    expect(Visit.fromRow(good).id, 'a');
    expect(() => Visit.fromRow({...good, 'outcome': 'bogus'}),
        throwsFormatException);
    expect(() => Visit.fromRow({...good, 'sync_status': 'weird'}),
        throwsFormatException);
    expect(() => Visit.fromRow({...good, 'created_at': null}),
        throwsFormatException);
  });
}
