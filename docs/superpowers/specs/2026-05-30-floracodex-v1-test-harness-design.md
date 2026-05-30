# FloraCodex V1 test harness — design

**Date:** 2026-05-30
**Branch:** `test/floracodex-v1-harness`

## Goal

Establish meaningful **unit + integration coverage of the V1 FloraCodex integration**
(`FloraCodexSearcher` + `SpeciesSearcherFacade`) — the code that talks to the external
species API and currently has **zero** tests. This becomes the regression baseline: once
V1 behavior is pinned, any future API change (e.g. validating a "v4" branch) is judged by
re-pointing a live test and watching what goes red.

## Background

The repo has exactly one test file (`test/data/plant_repository_test.dart`, 5 delegation
tests) across ~145 source files. The FloraCodex search stack is entirely uncovered. A
v1-vs-v4 API recon surfaced that the client is rigidly coupled to V1's exact response
shape; the latent bugs that coupling causes are tracked separately in
`docs/floracodex-latent-bugs.md` and are **out of scope here**.

## Scope

**In scope**
- Testability refactor: inject `http.Client` into `FloraCodexSearcher`.
- Unit tests for `FloraCodexSearcher` (parsing / mapping / error paths).
- Unit tests for `SpeciesSearcherFacade` (cache / merge / detail routing).
- One data-layer integration test through the real facade.
- A tagged, CI-excluded **live contract test** against real V1.
- Scrubbed V1 JSON fixtures.

**Out of scope (deferred, tracked elsewhere)**
- All latent bugs in `docs/floracodex-latent-bugs.md` — tests pin *current* behavior.
- The same `http.get` anti-pattern in the three view-model / repository call sites.
- Parameterizing the API `version` (stays hardcoded `/v1/` per decision).
- Widget / `integration_test/` UI-driving tests.

## Architecture: the enabling refactor

`FloraCodexSearcher` calls the top-level `http.get` (`:102,172,210`), so it cannot be
tested without live network. Fix: **inject an `http.Client` via the constructor, defaulting
to `http.Client()`**.

- Constructor gains `http.Client? client` → stored as `final http.Client _client`
  (default `http.Client()`).
- The three `http.get(...)` calls become `_client.get(...)`.
- `config/dependencies.dart` keeps constructing `FloraCodexSearcher(...)` unchanged (the
  default client applies); no production behavior changes.
- Tests inject `MockClient` from `package:http/testing.dart` (ships with the existing
  `http` dependency — **no new packages**).

`version`/`baseUrl` remain hardcoded. No other production behavior changes.

## Test layers

### 1. Unit — `FloraCodexSearcher` (MockClient + V1 fixtures)
- `search` short-circuits to `Success([])` when no API key is set (no HTTP call).
- `search` parses a fixture, **filters to `rank == "SPECIES"`** (drops GENUS), and maps
  each DTO → `SpeciesCompanion` (`scientificName`, `family`, `genus`, `author`,
  `externalAvatarUrl` ← `image_url`, `dataSource` = `floraCodex`, `externalId` ← `id`).
- `search` returns `Failure` on non-200.
- `search` reads the key from `UserSettingRepository` on first call and includes it.
- `getDetails` maps species fields (`_getSpecies`).
- `getDetails` extracts English synonyms from `common_names[].ENGLISH[]`.
- `getDetails` returns an **empty** `SpeciesCareCompanion` (pins current stubbed behavior).
- `getDetails` returns `Failure` on non-200.

### 2. Unit — `SpeciesSearcherFacade` (mocked searchers + cache)
- Cache hit returns the cached list without calling either searcher.
- Cache miss calls local + floraCodex, merges, writes cache, returns sliced to `limit`.
- `Failure` if either searcher fails.
- `getDetails` routes `dataSource.custom` → local (with cache write).
- `getDetails` routes `dataSource.floraCodex` → floraCodex (with cache write).
- `getDetails` returns `Failure` for a missing/unknown `dataSource`.

### 3. Integration — search stack (real facade, in-memory DB, real cache, MockClient)
- `LocalSearcher` backed by `NativeDatabase.memory()` (Drift), real `AppCachePref` over a
  mocked `SharedPreferences`, `FloraCodexSearcher` with a `MockClient` serving fixtures.
- Seed one local species; run a search → assert combined local + parsed-fixture results.
- `getDetails` on a floraCodex partial result parses the detail fixture; a second call
  hits cache (assert MockClient invoked once).
- **Risk:** `NativeDatabase.memory()` needs the native `sqlite3` lib. Present on macOS and
  on GitHub `ubuntu` runners by default; if CI proves otherwise, fall back to a mocked
  `AppDatabase` (as the existing repo test does) or add `sqlite3` to dev-deps. Verified
  during implementation.

### 4. Live contract — V1 (tagged, excluded from the CI gate)
- `@Tags(['live'])`; reads the key via `String.fromEnvironment('FLORACODEX_KEY')`
  (`--dart-define`) and **skips** when absent.
- `search('monstera')` → 200, non-empty `data`, ≥1 item with `rank == "SPECIES"`, required
  fields present.
- `detail(<known id>)` → 200, `scientific_name`/`family`/`genus` present, `common_names`
  is a list containing an `ENGLISH` key.
- Purpose: assert the **fixture assumptions still hold against live V1** — this is the test
  that catches "the API changed under me." Run with
  `flutter test --tags live --dart-define=FLORACODEX_KEY=…`.

## Fixtures

Scrubbed V1 JSON under `frontend/test/fixtures/floracodex/v1/`:
- `search_monstera.json` — 2 SPECIES + 1 GENUS (exercises the rank filter).
- `search_empty.json` — a no-result term (empty-list handling).
- `detail_monstera_adansonii.json` — has `common_names[].ENGLISH[]`.

The API key is stripped from every fixture (it appears in response pagination links) and
redacted from any test name/output.

## CI wiring

Add `frontend/dart_test.yaml` configuring the `live` tag to skip by default:

```yaml
tags:
  live:
    skip: "hits the live FloraCodex API; run explicitly with --tags live"
```

`flutter test` honors `dart_test.yaml`, so the existing CI (`.github/workflows/main.yml`,
which runs `flutter analyze` + `flutter test`) automatically excludes the live test while
running all unit + integration tests. No CI YAML change required.

## Behavior-pinning policy

Tests assert **current V1 behavior**, including the quirks listed in
`docs/floracodex-latent-bugs.md` (e.g. English-only synonyms, empty care, `page=0`). When
those bugs are fixed in a separate session, the corresponding tests will fail — that is the
intended signal to update them to the corrected behavior.

## Acceptance criteria

- `cd frontend && flutter analyze` clean.
- `cd frontend && flutter test` green (unit + integration; live skipped).
- `flutter test --tags live --dart-define=FLORACODEX_KEY=…` green against real V1.
- No production behavior change beyond the `http.Client` constructor seam.
- No new runtime dependencies.
