import 'package:flutter_test/flutter_test.dart';

import 'package:gumibook/features/journal/journal_search.dart';
import 'package:gumibook/features/trades/domain/trade.dart';

/// Ranked journal search (P0-09.05..08) — pure logic, no widgets.
/// Mirrors tool/journal_search_check.dart so the asserts run under
/// `flutter test` once the Flutter SDK is present.
void main() {
  Trade t({
    required String id,
    String instrument = 'XAUUSD',
    String? strategy,
    String? session,
    String? emotion,
    String? notes,
    String? lesson,
    List<String> mistakeTags = const [],
    DateTime? updated,
  }) =>
      Trade(
        id: id,
        userId: 'u',
        instrument: instrument,
        direction: TradeDirection.buy,
        entryPrice: 1,
        exitPrice: 2,
        lotSize: 1,
        profitLoss: 0,
        openTime: DateTime(2026, 1, 1, 9),
        closeTime: updated ?? DateTime(2026, 1, 1, 10),
        strategy: strategy,
        session: session,
        emotion: emotion,
        mistakeTags: mistakeTags,
        lessonLearned: lesson,
        notes: notes,
        inputMethod: TradeInputMethod.manual,
        updatedAt: updated,
      );

  final trades = [
    t(
      id: 'a',
      instrument: 'XAUUSD',
      strategy: 'London Breakout',
      updated: DateTime(2026, 3, 1),
      notes: 'Waited for the London open sweep, then bought the reclaim.',
    ),
    t(
      id: 'b',
      instrument: 'EURUSD',
      strategy: 'NY Reversal',
      mistakeTags: ['revenge'],
      emotion: 'fomo',
      updated: DateTime(2026, 2, 1),
      notes: 'Revenge entry after a stop out. London session was closed.',
    ),
    t(
      id: 'c',
      instrument: 'GBPJPY',
      session: 'Tokyo',
      lesson: 'Patience pays; skipped the second entry.',
      updated: DateTime(2026, 1, 1),
    ),
  ];

  test('empty query returns every trade in input order with no snippet', () {
    final hits = searchTrades(trades, '');
    expect(hits.map((h) => h.trade.id), ['a', 'b', 'c']);
    expect(hits.every((h) => h.snippet == null), isTrue);
  });

  test('terms are ANDed and title-ish fields outweigh body fields', () {
    final hits = searchTrades(trades, 'london');
    expect(hits.map((h) => h.trade.id), containsAll(['a', 'b']));
    expect(hits.first.fields.first.weight, 2);
    expect(searchTrades(trades, 'london fomo').single.trade.id, 'b');
    expect(searchTrades(trades, 'london tokyo'), isEmpty);
  });

  test('title-field matches rank above body-only matches', () {
    expect(searchTrades(trades, 'london').first.trade.id, 'a');
  });

  test('recency breaks a score tie', () {
    // Equal note length, equal term frequency, one term: only recency
    // can separate them.
    final older = t(id: 'old', notes: 'london plan aaa',
        updated: DateTime(2026, 2, 1));
    final newer = t(id: 'new', notes: 'london plan bbb',
        updated: DateTime(2026, 5, 1));
    expect(searchTrades([older, newer], 'london').first.trade.id, 'new');
  });

  test('-term excludes', () {
    expect(
      searchTrades(trades, 'london -revenge').map((h) => h.trade.id),
      ['a'],
    );
  });

  test('field scoping, quoted phrase and prefix wildcard', () {
    expect(searchTrades(trades, 'strategy:"NY Reversal"').single.trade.id, 'b');
    expect(searchTrades(trades, '"stop out"').length, 1);
    expect(searchTrades(trades, 'gbp*').single.trade.id, 'c');
  });

  test('unknown field key stays free text', () {
    expect(searchTrades(trades, 'sma:50'), isEmpty);
  });

  test('snippet carries clamped highlight ranges at the match', () {
    final hit = searchTrades(trades, 'waited').single;
    expect(hit.snippet, isNotNull);
    expect(hit.ranges, isNotEmpty);
    final (s, e) = hit.ranges.first;
    expect(hit.snippet!.substring(s, e).toLowerCase(), 'waited');
  });

  test('long fields are trimmed and the ranges follow the ellipsis', () {
    final long = t(id: 'd', notes: '${'x' * 400} magma ${'y' * 400}');
    final hit = searchTrades([long], 'magma').single;
    expect(hit.snippet!.length, lessThan(200));
    final (s, e) = hit.ranges.first;
    expect(hit.snippet!.substring(s, e).toLowerCase(), 'magma');
  });

  test('ranking is a stable total order', () {
    expect(
      searchTrades(trades, 'london').map((h) => h.trade.id).join(','),
      'a,b',
    );
  });
}
