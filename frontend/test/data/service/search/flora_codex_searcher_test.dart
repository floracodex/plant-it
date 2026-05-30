import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';
import 'package:plant_it/data/repository/user_setting_repository.dart';
import 'package:plant_it/data/service/search/flora_codex_searcher.dart';
import 'package:plant_it/database/database.dart';
import 'package:result_dart/result_dart.dart';

import 'flora_codex_searcher_test.mocks.dart';

/// Unit tests for the V1 FloraCodex integration. These pin the *current*
/// behavior of the client against captured V1 responses (key-scrubbed fixtures
/// under test/fixtures/floracodex/v1). When a latent bug from
/// docs/floracodex-latent-bugs.md is fixed, the affected test will go red —
/// that is the intended signal to update it.
@GenerateMocks([UserSettingRepository])
void main() {
  String fixture(String name) =>
      File('test/fixtures/floracodex/v1/$name').readAsStringSync();

  late MockUserSettingRepository userSettings;

  setUpAll(() {
    // mockito needs a dummy for the non-nullable custom Result return type.
    provideDummy<Result<String>>(''.toSuccess());
  });

  setUp(() {
    userSettings = MockUserSettingRepository();
  });

  FloraCodexSearcher searcherWith(http.Client client) =>
      FloraCodexSearcher(userSettingRepository: userSettings, client: client);

  group('search', () {
    test('returns empty and makes no HTTP call when no API key is configured',
        () async {
      when(userSettings.getOrDefault(any, any))
          .thenAnswer((_) async => ''.toSuccess());
      var httpCalled = false;
      final searcher = searcherWith(MockClient((_) async {
        httpCalled = true;
        return http.Response('{}', 200);
      }));

      final result = await searcher.search('monstera', 0, 10);

      expect(result.isError(), isFalse);
      expect(result.getOrThrow(), isEmpty);
      expect(httpCalled, isFalse,
          reason: 'no network request should be made without a key');
    });

    test('keeps only rank=="SPECIES" and maps each DTO to a SpeciesCompanion',
        () async {
      when(userSettings.getOrDefault(any, any))
          .thenAnswer((_) async => 'test-key'.toSuccess());
      final searcher = searcherWith(MockClient((request) async {
        expect(request.url.path, contains('species/search'));
        return http.Response(fixture('search_monstera.json'), 200);
      }));

      final result = await searcher.search('monstera', 0, 10);

      expect(result.isError(), isFalse);
      final partials = result.getOrThrow();
      // fixture = 2 SPECIES + 1 GENUS; the GENUS row must be dropped.
      expect(partials, hasLength(2));

      final first = partials.first.speciesCompanion;
      expect(first.scientificName.value, 'Monstera adansonii');
      expect(first.family.value, 'Araceae');
      expect(first.genus.value, 'Monstera');
      expect(first.author.value, 'Schott');
      expect(first.externalId.value, '609e2c34ca233f0aecfa9707');
      expect(first.dataSource.value, SpeciesDataSource.floraCodex);
      expect(first.externalAvatarUrl.value, contains('inaturalist'));

      expect(partials[1].speciesCompanion.scientificName.value,
          'Monstera deliciosa');
    });

    test('returns empty list (no results) for an empty data array', () async {
      when(userSettings.getOrDefault(any, any))
          .thenAnswer((_) async => 'test-key'.toSuccess());
      final searcher = searcherWith(
          MockClient((_) async => http.Response(fixture('search_empty.json'), 200)));

      final result = await searcher.search('zzzqxqxqzznotarealplant', 0, 10);

      expect(result.isError(), isFalse);
      expect(result.getOrThrow(), isEmpty);
    });

    test('returns Failure on a non-200 response', () async {
      when(userSettings.getOrDefault(any, any))
          .thenAnswer((_) async => 'test-key'.toSuccess());
      final searcher =
          searcherWith(MockClient((_) async => http.Response('error', 500)));

      final result = await searcher.search('monstera', 0, 10);

      expect(result.isError(), isTrue);
    });
  });

  group('getDetails', () {
    test('maps species fields and extracts English synonyms from common_names',
        () async {
      final searcher = searcherWith(MockClient((_) async =>
          http.Response(fixture('detail_monstera_adansonii.json'), 200)))
        ..setKey('test-key');

      final result = await searcher.getDetails('609e2c34ca233f0aecfa9707');

      expect(result.isError(), isFalse);
      final detail = result.getOrThrow();
      expect(detail.speciesCompanion.scientificName.value, 'Monstera adansonii');
      expect(detail.speciesCompanion.family.value, 'Araceae');
      expect(detail.speciesCompanion.dataSource.value,
          SpeciesDataSource.floraCodex);
      expect(detail.speciesSynonymsCompanion.map((s) => s.synonym.value),
          contains("Adanson's monstera"));
      // Care is currently stubbed (the real fetch is commented out): the
      // companion carries only the sentinel species id. See latent-bug #10.
      expect(detail.speciesCareCompanion.species.value, -1);
    });

    test('returns Failure on a non-200 response', () async {
      final searcher =
          searcherWith(MockClient((_) async => http.Response('nope', 404)))
            ..setKey('test-key');

      final result = await searcher.getDetails('609e2c34ca233f0aecfa9707');

      expect(result.isError(), isTrue);
    });
  });
}
