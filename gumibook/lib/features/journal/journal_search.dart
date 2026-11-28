/// Ranked journal search (P0-09.05..08), modelled on Joplin's
/// `SearchEngine`: field-weighted BM25 over an in-memory corpus, title/
/// instrument-first ordering, recency boost, `-term` negation, quoted
/// phrases, `field:value` scoping and an exact snippet with highlight
/// ranges for the UI.
///
/// Pure Dart — no Flutter, no provider, no network. Same list in, same
/// hits out; the journal provider stays the single source of trades.
library;

import 'dart:math' as math;

import '../trades/domain/trade.dart';

/// Fields a search term can match, with the Joplin-style weight
/// (title-ish fields count double, body fields single).
enum TradeSearchField {
  instrument(2),
  strategy(2),
  mistake(2),
  session(1),
  emotion(1),
  notes(1),
  lesson(1);

  const TradeSearchField(this.weight);

  final double weight;
}

const Map<String, TradeSearchField> _fieldAliases = {
  'instrument': TradeSearchField.instrument,
  'symbol': TradeSearchField.instrument,
  'strategy': TradeSearchField.strategy,
  'mistake': TradeSearchField.mistake,
  'mistakes': TradeSearchField.mistake,
  'session': TradeSearchField.session,
  'emotion': TradeSearchField.emotion,
  'notes': TradeSearchField.notes,
  'note': TradeSearchField.notes,
  'lesson': TradeSearchField.lesson,
};

/// One parsed query term. [field] null = search every field.
class TradeSearchTerm {
  const TradeSearchTerm(this.value, {this.field, this.negated = false});

  final String value;
  final TradeSearchField? field;
  final bool negated;
}

/// Parsed query: whitespace terms ANDed together (Joplin's default).
class TradeSearchQuery {
  const TradeSearchQuery(this.terms);

  final List<TradeSearchTerm> terms;

  bool get isEmpty => terms.isEmpty;

  /// `instrument:xau "left side" -fomo` → three terms.
  static TradeSearchQuery parse(String raw) {
    final terms = <TradeSearchTerm>[];
    final buffer = StringBuffer();

    void flush({bool negated = false}) {
      final value = buffer.toString().trim();
      buffer.clear();
      if (value.isNotEmpty) terms.add(TradeSearchTerm(_normalize(value), negated: negated));
    }

    var inQuotes = false;
    var negated = false;
    for (var i = 0; i < raw.length; i++) {
      final ch = raw[i];
      if (ch == '"') {
        inQuotes = !inQuotes;
        continue;
      }
      if (!inQuotes && ch == '-' && buffer.isEmpty) {
        negated = true;
        continue;
      }
      if (!inQuotes && (ch == ' ' || ch == '\t')) {
        flush(negated: negated);
        negated = false;
        continue;
      }
      buffer.write(ch);
    }
    flush(negated: negated);

    // Second pass: split `field:value` only when the key is known — an
    // unknown key stays a plain term, so `sma:50` still searches text,
    // and a bare field name (`session`) stays a text term too.
    return TradeSearchQuery([
      for (final term in terms)
        if (_keyOf(term.value) != null &&
            _fieldAliases.containsKey(_keyOf(term.value)))
          TradeSearchTerm(
            term.value.substring(_keyOf(term.value)!.length + 1).trim(),
            field: _fieldAliases[_keyOf(term.value)],
            negated: term.negated,
          )
        else
          term,
    ]);
  }

  static String? _keyOf(String value) {
    final i = value.indexOf(':');
    if (i <= 0 || i == value.length - 1) return null;
    return value.substring(0, i);
  }
}

/// Ranked result. [snippet] is null when the query is empty.
class TradeSearchHit {
  const TradeSearchHit({
    required this.trade,
    required this.score,
    required this.fields,
    required this.snippet,
    required this.ranges,
    required this.negative,
  });

  final Trade trade;
  final double score;

  /// Fields the query actually matched, strongest first.
  final List<TradeSearchField> fields;

  /// Best-matching excerpt, with `…` boundaries when trimmed.
  final String? snippet;

  /// Half-open [start, end) ranges inside [snippet] to highlight.
  final List<(int, int)> ranges;

  /// True when a `-term` decided the rejection but the trade stayed in
  /// the result set (only reachable for an all-negated query).
  final bool negative;

  bool get matchesTitleField =>
      fields.isNotEmpty &&
      (fields.first == TradeSearchField.instrument ||
          fields.first == TradeSearchField.strategy);
}

/// Lowercase, strip diacritics, collapse whitespace (Joplin
/// `normalizeText_`). Kept dependency-free: the accent folding is a
/// small Latin-1 table, enough for instrument names and free-text notes.
String _normalize(String input) {
  final lower = input.toLowerCase().replaceAll(RegExp(r'\s+'), ' ');
  final out = StringBuffer();
  for (final rune in lower.runes) {
    out.write(_diacritics[rune] ?? String.fromCharCode(rune));
  }
  return out.toString();
}

const Map<int, String> _diacritics = {
  0x00E0: 'a', 0x00E1: 'a', 0x00E2: 'a', 0x00E3: 'a', 0x00E4: 'a', 0x00E5: 'a',
  0x00E7: 'c',
  0x00E8: 'e', 0x00E9: 'e', 0x00EA: 'e', 0x00EB: 'e',
  0x00EC: 'i', 0x00ED: 'i', 0x00EE: 'i', 0x00EF: 'i',
  0x00F1: 'n',
  0x00F2: 'o', 0x00F3: 'o', 0x00F4: 'o', 0x00F5: 'o', 0x00F6: 'o',
  0x00F9: 'u', 0x00FA: 'u', 0x00FB: 'u', 0x00FC: 'u',
  0x00FD: 'y', 0x00FF: 'y',
};

/// Raw text of one field, or null when absent.
String? _fieldText(Trade t, TradeSearchField f) => switch (f) {
      TradeSearchField.instrument => t.instrument,
      TradeSearchField.strategy => t.strategy,
      TradeSearchField.mistake =>
        t.mistakeTags.isEmpty ? null : t.mistakeTags.join(' '),
      TradeSearchField.session => t.session,
      TradeSearchField.emotion => t.emotion,
      TradeSearchField.notes => t.notes,
      TradeSearchField.lesson => t.lessonLearned,
    };

const double _k1 = 1.2;
const double _b = 0.75;

/// BM25 term-frequency component for one field (Joplin
/// `calculateWeightBM25_` uses the same k1/b).
double _bm25(int tf, int fieldLength, double averageLength) {
  if (tf == 0 || averageLength == 0) return 0;
  final norm = 1 - _b + _b * (fieldLength / averageLength);
  return tf * (_k1 + 1) / (tf + _k1 * norm);
}

/// Joplin `weightForDaysSinceLastUpdate`: 200 · ln(1 + 1/max(days, 0.5)).
double _recencyBoost(DateTime when) {
  final days = math.max(
    DateTime.now().difference(when).inMilliseconds / 86400000.0,
    0.5,
  );
  return 200 * math.log(1 + 1 / days);
}

/// Substring count (Joplin's LIKE fallback semantics, kept so existing
/// `filterTrades` behaviour is not lost). `*` at the end means prefix.
int _tf(String haystack, String needle) {
  if (needle.isEmpty) return 0;
  if (needle.endsWith('*')) {
    final head = needle.substring(0, needle.length - 1);
    if (head.isEmpty) return 0;
    var count = 0;
    for (var i = haystack.indexOf(head); i >= 0; i = haystack.indexOf(head, i + head.length)) {
      count++;
    }
    return count;
  }
  var count = 0;
  for (var i = haystack.indexOf(needle); i >= 0; i = haystack.indexOf(needle, i + needle.length)) {
    count++;
  }
  return count;
}

const int _snippetLength = 110;

/// Rank the whole journal for [rawQuery]. Empty query returns every
/// trade in input order with score 0, so the screen keeps newest-first.
List<TradeSearchHit> searchTrades(List<Trade> trades, String rawQuery) {
  final query = TradeSearchQuery.parse(rawQuery);
  if (query.isEmpty) {
    return [
      for (final trade in trades)
        TradeSearchHit(
          trade: trade,
          score: 0,
          fields: const [],
          snippet: null,
          ranges: const [],
          negative: false,
        ),
    ];
  }

  // Corpus statistics: average field length and per-term document
  // frequency, both over the provided list only (no hidden index).
  final normalized = <Trade, Map<TradeSearchField, String>>{};
  final lengths = <TradeSearchField, int>{};
  var fieldCount = 0;
  for (final trade in trades) {
    final fields = <TradeSearchField, String>{};
    for (final f in TradeSearchField.values) {
      final text = _fieldText(trade, f);
      if (text == null || text.trim().isEmpty) continue;
      final norm = _normalize(text);
      fields[f] = norm;
      lengths[f] = (lengths[f] ?? 0) + norm.length;
      fieldCount++;
    }
    normalized[trade] = fields;
  }
  final averageLength = <TradeSearchField, double>{
    for (final f in TradeSearchField.values)
      f: fieldCount == 0 ? 0 : (lengths[f] ?? 0) / trades.length,
  };

  final positives = query.terms.where((t) => !t.negated).toList();
  final negatives = query.terms.where((t) => t.negated).toList();
  final docFreq = <TradeSearchTerm, int>{};
  for (final term in positives) {
    var df = 0;
    for (final entry in normalized.values) {
      final hit = entry.entries.any((e) =>
          (term.field == null || e.key == term.field) &&
          _tf(e.value, term.value) > 0);
      if (hit) df++;
    }
    docFreq[term] = df;
  }

  final hits = <TradeSearchHit>[];
  for (final trade in trades) {
    final fields = normalized[trade]!;
    final matched = <TradeSearchField>{};
    final matchedRaw = <TradeSearchField, int>{};
    var score = 0.0;
    var anyPositive = true;

    for (final term in positives) {
      var termTf = 0;
      var termValue = 0.0;
      for (final entry in fields.entries) {
        if (term.field != null && entry.key != term.field) continue;
        final tf = _tf(entry.value, term.value);
        if (tf == 0) continue;
        matched.add(entry.key);
        matchedRaw[entry.key] = math.min(
          matchedRaw[entry.key] ?? 1 << 30,
          entry.value.indexOf(term.value.replaceAll('*', '')),
        );
        termTf += tf;
        final df = docFreq[term] ?? 0;
        final idf = math.log((trades.length - df + 0.5) / (df + 0.5) + 1);
        termValue += idf *
            entry.key.weight *
            _bm25(tf, entry.value.length, averageLength[entry.key] ?? 1);
      }
      if (termTf == 0) {
        anyPositive = false;
        break;
      }
      score += termValue;
    }
    if (!anyPositive) continue;

    var excluded = false;
    for (final term in negatives) {
      final hit = fields.entries.any((e) =>
          (term.field == null || e.key == term.field) &&
          _tf(e.value, term.value) > 0);
      if (hit) {
        excluded = true;
        break;
      }
    }
    if (excluded && positives.isNotEmpty) continue;

    score += _recencyBoost(trade.updatedAt ?? trade.closeTime);

    final ordered = matched.toList()
      ..sort((a, b) => b.weight.compareTo(a.weight));
    final snippet = _buildSnippet(trade, matchedRaw, positives, negatives);
    hits.add(TradeSearchHit(
      trade: trade,
      score: score,
      fields: ordered,
      snippet: snippet.$1,
      ranges: snippet.$2,
      negative: excluded,
    ));
  }

  // Joplin's result order: title-field matches first, then weight, then
  // most recently updated, then id for a stable order.
  hits.sort((a, b) {
    if (a.matchesTitleField != b.matchesTitleField) {
      return a.matchesTitleField ? -1 : 1;
    }
    final byScore = b.score.compareTo(a.score);
    if (byScore != 0) return byScore;
    final at = a.trade.updatedAt ?? a.trade.closeTime;
    final bt = b.trade.updatedAt ?? b.trade.closeTime;
    final byTime = bt.compareTo(at);
    if (byTime != 0) return byTime;
    return a.trade.id.compareTo(b.trade.id);
  });
  return hits;
}

/// Best excerpt plus highlight ranges. Prefers a long free-text field,
/// falls back to short fields so every hit still carries evidence.
(String?, List<(int, int)>) _buildSnippet(
  Trade trade,
  Map<TradeSearchField, int> matchedRaw,
  List<TradeSearchTerm> positives,
  List<TradeSearchTerm> negatives,
) {
  if (matchedRaw.isEmpty && positives.isEmpty) return (null, const []);

  const preference = [
    TradeSearchField.notes,
    TradeSearchField.lesson,
    TradeSearchField.strategy,
    TradeSearchField.instrument,
    TradeSearchField.emotion,
    TradeSearchField.session,
    TradeSearchField.mistake,
  ];

  TradeSearchField? chosen;
  for (final f in preference) {
    if (matchedRaw.containsKey(f)) {
      chosen = f;
      break;
    }
  }
  if (chosen == null && negatives.isNotEmpty) {
    final anchor = negatives.first;
    chosen = anchor.field ?? TradeSearchField.notes;
  }
  if (chosen == null) return (null, const []);

  final raw = _fieldText(trade, chosen);
  if (raw == null || raw.trim().isEmpty) return (null, const []);

  final terms = <String>[
    ...positives.map((t) => t.value.replaceAll('*', '')),
    ...negatives.map((t) => t.value.replaceAll('*', '')),
  ].where((t) => t.isNotEmpty).toList();

  // Offsets are computed on the raw field: diacritics folding can change
  // length, so a normalized match without a raw match keeps scoring and
  // drops the highlight (the excerpt still shows the evidence).
  var first = -1;
  for (final term in terms) {
    final at = raw.toLowerCase().indexOf(term);
    if (at >= 0 && (first < 0 || at < first)) first = at;
  }
  var start = first < 0 ? 0 : math.max(0, first - _snippetLength ~/ 3);
  var end = math.min(raw.length, start + _snippetLength);
  start = math.min(start, math.max(0, end - _snippetLength));

  var text = raw.substring(start, end).replaceAll(RegExp(r'\s+'), ' ').trim();
  final ranges = <(int, int)>[];
  final lower = text.toLowerCase();
  for (final term in terms) {
    for (var i = lower.indexOf(term); i >= 0; i = lower.indexOf(term, i + term.length)) {
      ranges.add((i, i + term.length));
    }
  }
  ranges.sort((a, b) => a.$1.compareTo(b.$1));
  if (start > 0) text = '…$text';
  if (end < raw.length) text = '$text…';
  return (text, start > 0 ? [for (final r in ranges) (r.$1 + 1, r.$2 + 1)] : ranges);
}
