part of 'cli.dart';

/// The name of the [index]th bundle that imports the optimized tests of
/// several packages of a workspace.
String _workspaceBundleName(int index) => '.workspace_optimizer_$index.dart';

/// Runs the tests of every package in [packages] with a single `flutter test`
/// from the workspace root at [root], instead of one per package.
///
/// Each package's tests are optimized as usual, then imported into a few
/// bundles at [root]. Every package runs in a group that restores the working
/// directory and the golden file comparator of that package first, and inside
/// its `flutter_test_config.dart`, if it has one.
Future<List<int>> _testWorkspaceAtOnce({
  required String root,
  required List<String> packages,
  required Logger logger,
  required VeryGoodTestRunner testRunner,
  required TestOptimizer optimizer,
  required bool collectCoverage,
  required String? randomSeed,
  required bool? forceAnsi,
  required List<String>? arguments,
  required void Function(String)? stdout,
  required void Function(String)? stderr,
  required TestReporter reporter,
}) async {
  void noop(String? _) {}
  final rootTest = Directory(p.join(root, 'test'));
  final createsRootTest = !rootTest.existsSync();
  final optimizations = <String, TestOptimization>{};
  final bundles = <File>[];

  try {
    for (final package in packages) {
      if (!Directory(p.join(package, 'test')).existsSync()) continue;
      optimizations[package] = await optimizer.apply(
        packageRoot: package,
        logger: logger,
      );
    }

    final optimized = [
      for (final MapEntry(key: package, value: optimization)
          in optimizations.entries)
        if (_bundlesOf(package, optimization).isNotEmpty) package,
    ];
    final groups = _balance(optimized, count: optimizer.bundleCount);

    await rootTest.create(recursive: true);
    for (final (index, group) in groups.indexed) {
      final bundle = File(p.join(rootTest.path, _workspaceBundleName(index)));
      await bundle.writeAsString(
        _workspaceBundle(
          bundleDirectory: rootTest.path,
          root: root,
          packages: {
            for (final package in group)
              package: _bundlesOf(package, optimizations[package]!),
          },
        ),
      );
      bundles.add(bundle);
    }

    final serialTests = [
      for (final MapEntry(key: package, value: optimization)
          in optimizations.entries)
        for (final test in optimization.serialTests)
          p.relative(
            p.joinAll([package, 'test', ...p.posix.split(test)]),
            from: root,
          ),
    ];
    if (serialTests.isNotEmpty) {
      stdout?.call(
        'Running ${serialTests.length} test files kept out of the optimized '
        'bundles from the workspace root, which changes their working '
        'directory.\n',
      );
    }
    if (collectCoverage) {
      stdout?.call(
        'Writing the coverage of every package to coverage/lcov.info at the '
        'workspace root. --min-coverage is not checked with '
        '--experimental-single-run.\n',
      );
    }

    final eventReporter = _TestEventReporter(
      stdout: stdout ?? noop,
      stderr: stderr ?? noop,
      optimization: TestOptimization.none,
      cwd: root,
      reporter: reporter,
    );
    stdout?.call(
      'Running "flutter test" for ${optimizations.length} packages at once '
      'from the workspace root ...\n',
    );
    final exitCode = await TestCLIRunner._overrideAnsiOutput(
      forceAnsi,
      () => _testCommand(
        cwd: root,
        testRunner: testRunner,
        reporter: eventReporter,
        optimization: TestOptimization.none,
        arguments: [
          if (collectCoverage) ...[
            '--coverage',
            '--coverage-package=^(${_namePattern(optimizations.keys)})\$',
          ],
          ...?arguments,
          if (randomSeed != null) ...[
            '--test-randomize-ordering-seed',
            randomSeed,
          ],
          for (final bundle in bundles) p.relative(bundle.path, from: root),
          ...serialTests,
        ],
        stdout: stdout ?? noop,
        stderr: stderr ?? noop,
      ),
    );
    TestRunRecorder.current?.recordPackage(eventReporter.results);
    return [exitCode];
  } finally {
    for (final optimization in optimizations.values) {
      await optimization.cleanUp();
    }
    for (final bundle in bundles) {
      if (bundle.existsSync()) await bundle.delete();
    }
    if (createsRootTest && rootTest.existsSync()) {
      await rootTest.delete(recursive: true);
    }
  }
}

/// The optimized bundles generated in the package at [package].
List<String> _bundlesOf(String package, TestOptimization optimization) => [
  for (final bundle in optimization.bundles)
    if (File(p.join(package, 'test', bundle)).existsSync()) bundle,
];

/// Splits [packages] into at most [count] groups of about as many test files
/// each.
List<List<String>> _balance(List<String> packages, {required int count}) {
  int size(String package) =>
      Directory(p.join(package, 'test'))
          .listSync(recursive: true)
          .where((entity) => entity.path.endsWith('_test.dart'))
          .length;

  final sizes = {for (final package in packages) package: size(package)};
  final groups = List.generate(
    max(1, min(count, packages.length)),
    (_) => (files: 0, packages: <String>[]),
  );
  for (final package in [
    ...packages,
  ]..sort((a, b) => sizes[b]!.compareTo(sizes[a]!))) {
    final smallest = groups.indexed
        .reduce((a, b) => b.$2.files < a.$2.files ? b : a)
        .$1;
    final group = groups[smallest];
    groups[smallest] = (
      files: group.files + sizes[package]!,
      packages: [...group.packages, package],
    );
  }
  return [
    for (final group in groups)
      if (group.packages.isNotEmpty) group.packages,
  ];
}

/// A pattern matching the name of any of [packages].
String _namePattern(Iterable<String> packages) =>
    [for (final package in packages) RegExp.escape(_packageName(package))]
        .join('|');

/// The name of the package at [package], or its directory name when its
/// pubspec can't be read.
String _packageName(String package) {
  try {
    return Pubspec.parse(
      File(p.join(package, 'pubspec.yaml')).readAsStringSync(),
      lenient: true,
    ).name;
  } on Exception {
    return p.basename(package);
  }
}

/// Whether the package at [package] depends on the Flutter SDK.
bool _isFlutterPackage(String package) {
  final pubspec = File(p.join(package, 'pubspec.yaml'));
  return pubspec.existsSync() &&
      RegExp(
        r'sdk:\s*flutter$',
        multiLine: true,
      ).hasMatch(pubspec.readAsStringSync());
}

/// The source of a bundle in [bundleDirectory] that runs the optimized
/// [packages], each mapped to the names of its bundles.
String _workspaceBundle({
  required String bundleDirectory,
  required String root,
  required Map<String, List<String>> packages,
}) {
  String importOf(String path) =>
      p.relative(path, from: bundleDirectory).replaceAll(r'\', '/');

  final imports = StringBuffer();
  final calls = StringBuffer();
  for (final (index, MapEntry(key: package, value: names))
      in packages.entries.indexed) {
    for (final (bundle, name) in names.indexed) {
      imports.writeln(
        "import '${importOf(p.join(package, 'test', name))}' "
        'as p${index}_$bundle;',
      );
    }
    final config = p.join(package, 'test', 'flutter_test_config.dart');
    final hasConfig = File(config).existsSync();
    if (hasConfig) {
      imports.writeln("import '${importOf(config)}' as c$index;");
    }
    final mains = [
      for (final (bundle, _) in names.indexed) 'p${index}_$bundle.main',
    ].join(', ');
    final run =
        "_package(r'${p.relative(p.join(package, 'test'), from: root)}', "
        "r'$package', "
        '[$mains], '
        'flutter: ${_isFlutterPackage(package)})';
    calls.writeln(
      hasConfig ? '  await c$index.testExecutable(() => $run);' : '  $run;',
    );
  }

  return '''
// GENERATED CODE - DO NOT MODIFY BY HAND

import 'dart:io';

import 'package:flutter_test/flutter_test.dart';

$imports
Future<void> main() async {
$calls}

void _package(
  String name,
  String root,
  List<void Function()> mains, {
  required bool flutter,
}) {
  group(name, () {
    GoldenFileComparator? comparator;
    setUpAll(() {
      Directory.current = root;
      if (comparator != null) goldenFileComparator = comparator!;
    });
    for (final main in mains) {
      if (flutter) {
        goldenFileComparator = LocalFileComparator(
          Uri.file('\$root\${Platform.pathSeparator}test\${Platform.pathSeparator}.test_optimizer.dart'),
        );
      }
      main();
    }
    if (flutter) comparator = goldenFileComparator;
  });
}
''';
}
