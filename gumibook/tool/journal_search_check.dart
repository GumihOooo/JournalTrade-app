// Runnable self-check for ranked journal search (P0-09.05..08).
// ignore_for_file: avoid_print
//
// Pure Dart, no widgets: run it with the project's Dart SDK after
// `flutter pub get`:
//   dart run tool/journal_search_check.dart
// The same assertions also live in test/journal/journal_search_test.dart
// for `flutter test`.
import 'package:gumibook/features/journal/journal_search.dart';
import 'package:gumibook/features/trades/domain/trade.dart';

Trade _t({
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

void main() {
  final trades = [
    _t(
      id: 'a',
      instrument: 'XAUUSD',
      strategy: 'London Breakout',
      updated: DateTime(2026, 3, 1),
      notes: 'Waited for the London open sweep, then bought the reclaim.',
    ),
    _t(
      id: 'b',
      instrument: 'EURUSD',
      strategy: 'NY Reversal',
      mistakeTags: ['revenge'],
      emotion: 'fomo',
      updated: DateTime(2026, 2, 1),
      notes: 'Revenge entry after a stop out. London session was closed.',
    ),
    _t(
      id: 'c',
      instrument: 'GBPJPY',
      session: 'Tokyo',
      lesson: 'Patience pays; skipped the second entry.',
      updated: DateTime(2026, 1, 1),
    ),
  ];

  // Empty query: every trade, input order, no snippet.
  final all = searchTrades(trades, '');
  assert(all.length == 3, 'empty query returns all: ${all.length}');
  assert(all.first.trade.id == 'a', 'empty query keeps input order');
  assert(all.first.snippet == null, 'empty query has no snippet');

  // Term AND semantics + field weighting: strategy (weight 2) outranks notes.
  final london = searchTrades(trades, 'london');
  final ids = london.map((h) => h.trade.id).toList();
  assert(ids.contains('a') && ids.contains('b'), 'london matches both: $ids');
  assert(london.first.fields.first.weight == 2, 'title field weight 2');

  // Two terms must both match (AND). `session` is a field name only in
  // `session:value` form, so as a bare word it stays free text.
  final both = searchTrades(trades, 'london session');
  assert(both.length == 1 && both.first.trade.id == 'b',
      "AND semantics: ${both.map((h) => h.trade.id).toList()}");
  assert(searchTrades(trades, 'london fomo').single.trade.id == 'b',
      'AND across fields');
  assert(searchTrades(trades, 'london tokyo').isEmpty, 'AND rejects');

  // Recency breaks a score tie: same shape, different updatedAt.
  final older = _t(id: 'old', notes: 'london plan aaa', updated: DateTime(2026, 2, 1));
  final newer = _t(id: 'new', notes: 'london plan bbb', updated: DateTime(2026, 5, 1));
  assert(searchTrades([older, newer], 'london').first.trade.id == 'new',
      'recency tiebreak');

  // Negation excludes.
  final noRevenge = searchTrades(trades, 'london -revenge')
      .map((h) => h.trade.id)
      .join(',');
  assert(noRevenge == 'a', 'negation: $noRevenge');

  // Field scoping, quoted phrase, prefix wildcard.
  final scoped = searchTrades(trades, 'strategy:"NY Reversal"');
  assert(scoped.length == 1 && scoped.first.trade.id == 'b', 'field scope');
  assert(searchTrades(trades, '"stop out"').length == 1, 'quoted phrase');
  assert(searchTrades(trades, 'gbp*').single.trade.id == 'c', 'prefix wildcard');

  // Unknown field key stays free text: no match anywhere, no crash.
  assert(searchTrades(trades, 'sma:50').isEmpty, 'unknown field key');

  // Snippet + highlight ranges point at the matched text.
  final hit = searchTrades(trades, 'waited').single;
  assert(hit.snippet != null, 'snippet present');
  assert(hit.ranges.isNotEmpty, 'ranges present');
  final (s, e) = hit.ranges.first;
  final highlighted = hit.snippet!.substring(s, e).toLowerCase();
  assert(highlighted == 'waited', 'range text: $highlighted');

  // Snippet trims long fields and offsets by one for the ellipsis.
  final long = _t(
    id: 'd',
    notes: '${'x' * 400} magma ${'y' * 400}',
  );
  final longHit = searchTrades([long], 'magma').single;
  assert(longHit.snippet!.length < 200, 'snippet trimmed');
  final (ls, le) = longHit.ranges.first;
  assert(longHit.snippet!.substring(ls, le).toLowerCase() == 'magma',
      'trimmed range shifts with the ellipsis');

  // Stable total order across identical input.
  final twice = searchTrades(trades, 'london').map((h) => h.trade.id).join(',');
  assert(twice == 'a,b', 'stable order: $twice');

  print('journal_search_check: ok — ${trades.length} trades, '
      '${all.length} hits for the empty query, ${london.length} for london');
}
