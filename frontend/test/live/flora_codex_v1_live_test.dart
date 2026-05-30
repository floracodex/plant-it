@Tags(['live'])
library;

import 'dart:convert';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;

/// Live contract test against the real V1 FloraCodex API. It asserts that the
/// response shape the client depends on still holds — this is the test that
/// catches "the API changed under me" (e.g. the rank-casing / data-envelope
/// changes seen on the v4 branch).
///
/// It is tagged `live` and self-skips unless a key is supplied. Run it with:
///   flutter test --tags live --dart-define=FLORACODEX_KEY=<your key>
void main() {
  const key = String.fromEnvironment('FLORACODEX_KEY');
  const base = 'https://api.floracodex.com/v1';
  final skipReason =
      key.isEmpty ? 'set --dart-define=FLORACODEX_KEY to run live tests' : null;

  test('search response matches what the client parses', () async {
    final res = await http.get(Uri.parse(
        '$base/species/search?q=monstera&limit=5&page=0&key=$key'));
    expect(res.statusCode, 200);

    final body = jsonDecode(res.body) as Map<String, dynamic>;
    expect(body['data'], isA<List>());
    final data = body['data'] as List;
    expect(data, isNotEmpty);

    // The client filters on `rank == "SPECIES"` (uppercase). Lowercase here
    // would silently empty out search results.
    expect(data.any((e) => e['rank'] == 'SPECIES'), isTrue,
        reason: 'client filters on uppercase rank == "SPECIES"');

    final species = data.firstWhere((e) => e['rank'] == 'SPECIES');
    for (final field in ['id', 'scientific_name', 'family', 'genus']) {
      expect(species[field], isNotNull,
          reason: 'client casts "$field" as a non-null String');
    }
  }, skip: skipReason);

  test('detail response matches what the client parses', () async {
    const id = '609e2c34ca233f0aecfa9707'; // Monstera adansonii
    final res = await http.get(Uri.parse('$base/species/$id?key=$key'));
    expect(res.statusCode, 200);

    final body = jsonDecode(res.body) as Map<String, dynamic>;
    // The client reads species fields at the top level (no `data` envelope).
    for (final field in ['scientific_name', 'family', 'genus']) {
      expect(body[field], isNotNull, reason: 'client reads "$field" at top level');
    }
    // The client reads `common_names` as a List of {LANGUAGE: [..]} maps.
    expect(body['common_names'], isA<List>(),
        reason: 'client iterates common_names as a List');
  }, skip: skipReason);
}
