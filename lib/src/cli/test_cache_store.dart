part of 'cli.dart';

/// {@template test_cache_store}
/// The compiled tests shared by the packages of a Pub workspace.
///
/// Packages of a workspace resolve their dependencies to the same files, so
/// the compiled tests of one package are a valid starting point for another:
/// the compiler only recompiles what differs. A package without compiled tests
/// of its own starts from the largest ones in the store instead of compiling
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

  /// Copies the compiled tests in the store into the package at
  /// [packageRoot], for each kind it has none of.
  Future<void> seed(String packageRoot, TestRunType testType) async {
    final store = Directory(p.join(path, testType.name));
    if (!store.existsSync()) return;

    final cache = testType.testCacheOf(packageRoot);
    for (final file in store.listSync().whereType<File>()) {
      final name = p.basename(file.path);
      if (!testType.isTestCache(name)) continue;
      final target = p.join(cache, name);
      if (File(target).existsSync()) continue;
      await _copy(file, target);
    }
  }

  /// Keeps the compiled tests of the package at [packageRoot] in the store,
  /// for each kind they are larger than the store's.
  Future<void> keep(String packageRoot, TestRunType testType) async {
    final cache = Directory(testType.testCacheOf(packageRoot));
    if (!cache.existsSync()) return;

    for (final file in cache.listSync().whereType<File>()) {
      final name = p.basename(file.path);
      if (!testType.isTestCache(name)) continue;
      final kept = File(p.join(path, testType.name, name));
      if (kept.existsSync() && kept.lengthSync() >= file.lengthSync()) {
        continue;
      }
      await _copy(file, kept.path);
    }
  }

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
