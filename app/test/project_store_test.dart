// Project-store data-loss tests (red-team round 2026-12-18):
// a corrupt projects.json must never become an empty list that
// the next save writes over every project.
// Run: flutter test test/project_store_test.dart
import 'dart:convert';
import 'dart:io';

import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';
import 'package:vydra/project.dart';

void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  late Directory tmp;

  setUp(() async {
    tmp = await Directory.systemTemp.createTemp('vydra_store_test');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      (MethodCall call) async => tmp.path,
    );
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(
      const MethodChannel('plugins.flutter.io/path_provider'),
      null,
    );
    await tmp.delete(recursive: true);
  });

  File storeFile() => File('${tmp.path}/projects.json');

  Map<String, dynamic> projectJson(String id, String name) {
    return Project(
      id: id,
      name: name,
      createdAt: DateTime.fromMillisecondsSinceEpoch(1700000000000),
    ).toJson();
  }

  test('corrupt main file recovers from backup and quarantines', () async {
    await storeFile().writeAsString('{"truncated": [');
    await File('${tmp.path}/projects.json.bak').writeAsString(
      jsonEncode(<Map<String, dynamic>>[projectJson('1', 'Kept')]),
    );
    final ProjectStore store = ProjectStore();
    final List<Project> loaded = await store.load();
    expect(loaded.map((Project p) => p.name), <String>['Kept']);
    // The corrupt original was copied aside, not destroyed.
    final List<FileSystemEntity> quarantined = tmp
        .listSync()
        .where((FileSystemEntity e) => e.path.contains('.corrupt-'))
        .toList();
    expect(quarantined, hasLength(1));
    expect(await File(quarantined.first.path).readAsString(),
        '{"truncated": [');
  });

  test('one bad entry does not lose the good projects', () async {
    await storeFile().writeAsString(jsonEncode(<dynamic>[
      projectJson('1', 'Good'),
      <String, dynamic>{'id': 42, 'name': null},
      projectJson('2', 'Also good'),
    ]));
    final ProjectStore store = ProjectStore();
    final List<Project> loaded = await store.load();
    expect(
      loaded.map((Project p) => p.name).toSet(),
      <String>{'Good', 'Also good'},
    );
  });

  test('save is atomic-shaped: backup holds the previous list', () async {
    final ProjectStore store = ProjectStore();
    await store.load();
    await store.create('First');
    await store.create('Second');
    final String bak =
        await File('${tmp.path}/projects.json.bak').readAsString();
    final List<dynamic> bakList = jsonDecode(bak) as List<dynamic>;
    expect(bakList, hasLength(1));
    final List<dynamic> mainList =
        jsonDecode(await storeFile().readAsString()) as List<dynamic>;
    expect(mainList, hasLength(2));
    expect(await File('${tmp.path}/projects.json.tmp').exists(), isFalse);
  });

  test('overlapping updates settle on the newest state', () async {
    final ProjectStore store = ProjectStore();
    await store.load();
    final Project p = await store.create('Race');
    // Fire several unawaited updates, like the editor does.
    final List<Future<void>> pending = <Future<void>>[];
    for (int i = 0; i < 10; i++) {
      p.name = 'Race $i';
      pending.add(store.update(p));
    }
    await Future.wait(pending);
    final ProjectStore reread = ProjectStore();
    final List<Project> loaded = await reread.load();
    expect(loaded.single.name, 'Race 9');
  });
}
