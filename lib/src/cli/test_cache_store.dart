part of 'cli.dart';

/// The compiled tests [TestCacheStore.seed] copied into a package, and when.
typedef TestCacheSeed = ({File file, DateTime modified});

/// {@template test_cache_store}
/// The compiled tests shared by the packages of a Pub workspace.
///
/// Packages of a workspace resolve their dependencies to the same files, so
/// the compiled tests of one package are a valid starting point for another:
/// the compiler only recompiles what differs. A package without compiled tests
/// of its own starts from the ones in the store instead of compiling
/// everything, including the Flutter framework, from scratch.
/// {@endtemplate}
class const TestCacheStore(
  /// The directory the shared compiled tests are kept in.
  final String path,
) {
  /// {@macro test_cache_store}
  this;

  /// The store of the workspace rooted at [workspaceRoot].
  new ofWorkspace(String workspaceRoot)
    : this(p.join(workspaceRoot, '.dart_tool', 'very_good_cli', 'test_cache'));

  /// Copies the compiled tests for the test options used last into the
  /// package at [packageRoot], unless it has them already, and returns the
  /// copy.
  Future<TestCacheSeed?> seed(String packageRoot, TestRunType testType) async {
    final store = Directory(p.join(path, testType.name));
    if (!store.existsSync()) return null;

    // The store keeps one file per set of test options. Only the one used
    // last is seeded, so packages don't get copies they'll never use.
    final latest = _latest(testType, store);
    if (latest == null) return null;
    final target = File(
      p.join(testType.testCacheOf(packageRoot), p.basename(latest.path)),
    );
    if (target.existsSync()) return null;
    await _copy(latest, target.path);
    return (file: target, modified: target.lastModifiedSync());
  }

  /// Keeps the compiled tests the package at [packageRoot] wrote last in the
  /// store when they are larger than the store's, and marks them as used
  /// last. Deletes the [seeded] copy if the package didn't use it.
  Future<void> keep(
    String packageRoot,
    TestRunType testType, {
    TestCacheSeed? seeded,
  }) async {
    if (seeded case (:final file, :final modified)
        when file.existsSync() && !file.lastModifiedSync().isAfter(modified)) {
      await file.delete();
    }

    final cache = Directory(testType.testCacheOf(packageRoot));
    if (!cache.existsSync()) return;
    final written = _latest(testType, cache);
    if (written == null) return;

    final kept = File(p.join(path, testType.name, p.basename(written.path)));
    if (kept.existsSync() && kept.lengthSync() >= written.lengthSync()) {
      kept.setLastModifiedSync(DateTime.now());
      return;
    }
    await _copy(written, kept.path);
  }

  /// The compiled tests in [directory] modified last.
  static File? _latest(TestRunType testType, Directory directory) =>
      [
        for (final file in directory.listSync().whereType<File>())
          if (testType.isTestCache(p.basename(file.path))) file,
      ].fold<File?>(
        null,
        (latest, file) =>
            latest != null &&
                latest.lastModifiedSync().isAfter(file.lastModifiedSync())
            ? latest
            : file,
      );

  /// Copies [file] to [target] through a temporary file, so that no reader
  /// ever sees a partial copy.
  static Future<void> _copy(File file, String target) async {
    await Directory(p.dirname(target)).create(recursive: true);
    final temporary = '$target.${pid}_${_copies++}.tmp';
    await file.copy(temporary);
    await File(temporary).rename(target);
  }

  static int _copies = 0;
}
