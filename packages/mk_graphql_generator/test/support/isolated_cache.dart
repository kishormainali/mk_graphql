import 'dart:io';

import 'package:mk_graphql_generator/src/cache/generator_cache.dart';
import 'package:test/test.dart';

/// Gives the calling test file a disk cache of its own. Call it first in
/// `main` from any file that reads, writes or clears [GeneratorCache].
///
/// `dart test` runs files concurrently, and the default cache directory is one
/// path on disk for all of them: a file clearing it broke another file's
/// tests, and entries left by an earlier run could stand in for fresh output.
void useOwnCacheDirectory() {
  final original = GeneratorCache.cacheDir;
  late Directory dir;

  setUpAll(() {
    dir = Directory.systemTemp.createTempSync('mk_graphql_cache_test_');
    GeneratorCache.cacheDir = dir.path;
  });

  tearDownAll(() {
    GeneratorCache.cacheDir = original;
    // A test may have cleared it already.
    if (dir.existsSync()) dir.deleteSync(recursive: true);
  });
}
