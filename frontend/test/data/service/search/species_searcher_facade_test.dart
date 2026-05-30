import 'dart:convert';

import 'package:drift/drift.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:mockito/annotations.dart';
import 'package:mockito/mockito.dart';
import 'package:plant_it/data/service/search/cache/app_cache.dart';
import 'package:plant_it/data/service/search/flora_codex_searcher.dart';
import 'package:plant_it/data/service/search/local_searcher.dart';
import 'package:plant_it/data/service/search/species_searcher_facade.dart';
import 'package:plant_it/database/database.dart';
import 'package:plant_it/domain/models/species_searcher_result.dart';
import 'package:result_dart/result_dart.dart';

import 'species_searcher_facade_test.mocks.dart';

/// Unit tests for the search facade: cache hit/miss, local+remote merge, and
/// detail routing by data source. The two searchers and the cache are mocked
/// so this isolates the facade's own logic.
@GenerateMocks([LocalSearcher, FloraCodexSearcher, AppCache])
void main() {
  late MockLocalSearcher local;
  late MockFloraCodexSearcher floraCodex;
  late MockAppCache cache;
  late SpeciesSearcherFacade facade;

  SpeciesSearcherPartialResult partial({
    required SpeciesDataSource source,
    int id = -1,
    String? externalId,
    String scientificName = 'X',
  }) =>
      SpeciesSearcherPartialResult(
        speciesCompanion: SpeciesCompanion(
          id: Value(id),
          scientificName: Value(scientificName),
          species: Value(scientificName),
          dataSource: Value(source),
          externalId:
              externalId == null ? const Value.absent() : Value(externalId),
        ),
      );

  setUpAll(() {
    // mockito needs dummies for the non-nullable custom Result return types.
    provideDummy<Result<List<SpeciesSearcherPartialResult>>>(
        <SpeciesSearcherPartialResult>[].toSuccess());
    provideDummy<Result<SpeciesSearcherResult>>(SpeciesSearcherResult(
      speciesCompanion: const SpeciesCompanion(),
      speciesCareCompanion: const SpeciesCareCompanion(),
      speciesSynonymsCompanion: const [],
    ).toSuccess());
  });

  setUp(() {
    local = MockLocalSearcher();
    floraCodex = MockFloraCodexSearcher();
    cache = MockAppCache();
    facade = SpeciesSearcherFacade(
      localSearcher: local,
      floraCodexSearcher: floraCodex,
      cache: cache,
    );
  });

  group('search', () {
    test('returns cached results without calling either searcher on cache hit',
        () async {
      final cached = [
        partial(
            source: SpeciesDataSource.floraCodex,
            externalId: 'a',
            scientificName: 'Cached')
      ];
      when(cache.getSpeciesSearch('rose'))
          .thenReturn(jsonEncode(cached.map((p) => p.toJson()).toList()));

      final result = await facade.search('rose', 0, 10);

      expect(result.isError(), isFalse);
      expect(result.getOrThrow().single.speciesCompanion.scientificName.value,
          'Cached');
      verifyNever(local.search(any, any, any));
      verifyNever(floraCodex.search(any, any, any));
    });

    test('on cache miss merges local + floraCodex results and writes the cache',
        () async {
      when(cache.getSpeciesSearch(any)).thenReturn(null);
      when(local.search(any, any, any)).thenAnswer((_) async => [
            partial(
                source: SpeciesDataSource.custom, id: 1, scientificName: 'Local')
          ].toSuccess());
      when(floraCodex.search(any, any, any)).thenAnswer((_) async => [
            partial(
                source: SpeciesDataSource.floraCodex,
                externalId: 'x',
                scientificName: 'Remote')
          ].toSuccess());
      when(cache.saveSpeciesSearch(any, any)).thenAnswer((_) async {});

      final result = await facade.search('rose', 0, 10);

      expect(result.isError(), isFalse);
      final names = result
          .getOrThrow()
          .map((p) => p.speciesCompanion.scientificName.value);
      expect(names, containsAll(['Local', 'Remote']));
      verify(local.search('rose', 0, 10)).called(1);
      verify(floraCodex.search('rose', 0, 10)).called(1);
      verify(cache.saveSpeciesSearch(any, any)).called(1);
    });

    test('propagates a Failure when the floraCodex searcher fails', () async {
      when(cache.getSpeciesSearch(any)).thenReturn(null);
      when(local.search(any, any, any))
          .thenAnswer((_) async => <SpeciesSearcherPartialResult>[].toSuccess());
      when(floraCodex.search(any, any, any))
          .thenAnswer((_) async => Failure(Exception('remote down')));

      final result = await facade.search('rose', 0, 10);

      expect(result.isError(), isTrue);
    });
  });

  group('getDetails routing', () {
    // Populate the non-nullable fields the cache serializer reads via toJson().
    final details = SpeciesSearcherResult(
      speciesCompanion: const SpeciesCompanion(
        id: Value(-1),
        scientificName: Value('Detail'),
        species: Value('Detail'),
        dataSource: Value(SpeciesDataSource.floraCodex),
      ),
      speciesCareCompanion: const SpeciesCareCompanion(species: Value(-1)),
      speciesSynonymsCompanion: const [],
    );

    test('routes a custom data source to the local searcher', () async {
      when(cache.getSpeciesDetails(any, any)).thenReturn(null);
      when(local.getDetails(any)).thenAnswer((_) async => details.toSuccess());
      when(cache.saveSpeciesDetails(any, any, any)).thenAnswer((_) async {});

      final result =
          await facade.getDetails(partial(source: SpeciesDataSource.custom, id: 5));

      expect(result.isError(), isFalse);
      verify(local.getDetails('5')).called(1);
      verifyNever(floraCodex.getDetails(any));
    });

    test('routes a floraCodex data source to the floraCodex searcher',
        () async {
      when(cache.getSpeciesDetails(any, any)).thenReturn(null);
      when(floraCodex.getDetails(any))
          .thenAnswer((_) async => details.toSuccess());
      when(cache.saveSpeciesDetails(any, any, any)).thenAnswer((_) async {});

      final result = await facade.getDetails(
          partial(source: SpeciesDataSource.floraCodex, externalId: 'ext123'));

      expect(result.isError(), isFalse);
      verify(floraCodex.getDetails('ext123')).called(1);
      verifyNever(local.getDetails(any));
    });
  });
}
