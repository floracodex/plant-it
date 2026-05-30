import 'dart:io';

import 'package:drift/drift.dart';
import 'package:drift/native.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:http/http.dart' as http;
import 'package:http/testing.dart';
import 'package:plant_it/data/repository/species_care_repository.dart';
import 'package:plant_it/data/repository/species_repository.dart';
import 'package:plant_it/data/repository/species_synonym_repository.dart';
import 'package:plant_it/data/repository/user_setting_repository.dart';
import 'package:plant_it/data/service/search/cache/app_cache_pref.dart';
import 'package:plant_it/data/service/search/flora_codex_searcher.dart';
import 'package:plant_it/data/service/search/local_searcher.dart';
import 'package:plant_it/data/service/search/species_searcher_facade.dart';
import 'package:plant_it/database/database.dart';
import 'package:plant_it/domain/models/species_searcher_result.dart';
import 'package:shared_preferences/shared_preferences.dart';

/// Integration test for the search stack wired end-to-end: the real facade over
/// a real LocalSearcher (backed by an in-memory Drift DB), a real
/// FloraCodexSearcher (HTTP faked with captured V1 fixtures), and a real
/// SharedPreferences-backed cache. This exercises the JSON cache round-trip and
/// local/remote merge that the unit tests mock out.
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  String fixture(String name) =>
      File('test/fixtures/floracodex/v1/$name').readAsStringSync();

  late AppDatabase db;
  late SpeciesSearcherFacade facade;
  late int searchCalls;
  late int detailCalls;

  setUp(() async {
    db = AppDatabase.forTesting(NativeDatabase.memory());
    SharedPreferences.setMockInitialValues({});
    final prefs = await SharedPreferences.getInstance();

    searchCalls = 0;
    detailCalls = 0;
    final client = MockClient((request) async {
      if (request.url.path.contains('search')) {
        searchCalls++;
        return http.Response(fixture('search_monstera.json'), 200);
      }
      detailCalls++;
      return http.Response(fixture('detail_monstera_adansonii.json'), 200);
    });

    final local = LocalSearcher(
      speciesRepository: SpeciesRepository(db: db),
      speciesCareRepository: SpeciesCareRepository(db: db),
      speciesSynonymsRepository: SpeciesSynonymsRepository(db: db),
    );
    final floraCodex = FloraCodexSearcher(
      userSettingRepository: UserSettingRepository(db: db),
      client: client,
    )..setKey('test-key');

    facade = SpeciesSearcherFacade(
      localSearcher: local,
      floraCodexSearcher: floraCodex,
      cache: AppCachePref(pref: prefs),
    );
  });

  tearDown(() async {
    await db.close();
  });

  Future<int> seedCustomSpecies(String scientificName) async {
    return db.into(db.species).insert(SpeciesCompanion.insert(
          scientificName: scientificName,
          species: scientificName,
          dataSource: const Value(SpeciesDataSource.custom),
        ));
  }

  test('search merges local DB results with parsed FloraCodex results',
      () async {
    await seedCustomSpecies('Aloe vera');

    final result = await facade.search('aloe', 0, 10);

    expect(result.isError(), isFalse);
    final names = result
        .getOrThrow()
        .map((p) => p.speciesCompanion.scientificName.value)
        .toList();
    // local custom match + the 2 SPECIES rows from the fixture (GENUS dropped)
    expect(names, contains('Aloe vera'));
    expect(names, contains('Monstera adansonii'));
    expect(names, contains('Monstera deliciosa'));
    expect(searchCalls, 1);
  });

  test('getDetails parses the fixture and the second call is served from cache',
      () async {
    // Drive a search to obtain a real floraCodex partial result.
    final search = await facade.search('monstera', 0, 10);
    final floraPartial = search.getOrThrow().firstWhere(
        (p) => p.speciesCompanion.dataSource.value ==
            SpeciesDataSource.floraCodex);

    final first = await facade.getDetails(floraPartial);
    expect(first.isError(), isFalse);
    expect(first.getOrThrow().speciesCompanion.scientificName.value,
        'Monstera adansonii');
    expect(first.getOrThrow().speciesSynonymsCompanion.map((s) => s.synonym.value),
        contains("Adanson's monstera"));
    final detailCallsAfterFirst = detailCalls;
    expect(detailCallsAfterFirst, greaterThan(0));

    // Second call for the same species must not hit the network again.
    final second = await facade.getDetails(floraPartial);
    expect(second.isError(), isFalse);
    expect(detailCalls, detailCallsAfterFirst,
        reason: 'second getDetails should be served from the cache');
  });
}
