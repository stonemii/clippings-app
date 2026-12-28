import 'dart:convert';
import 'dart:io';

import 'package:clippings/bridge.dart';
import 'package:clippings/models.dart';
import 'package:clippings/store.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

/// 存储层行为测试：重点是「清空数据后重启不该自动补示例数据」这个 bug。
/// 用临时目录 + mock 掉原生取目录的通道，跑真实的读写流程。
void main() {
  TestWidgetsFlutterBinding.ensureInitialized();

  const channel = MethodChannel('com.stonemii.clippings/bridge');
  late Directory tempDir;

  setUp(() async {
    tempDir = await Directory.systemTemp.createTemp('clippings_store_');
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger.setMockMethodCallHandler(
      channel,
      (call) async => call.method == 'getFilesDir' ? tempDir.path : null,
    );
    Bridge.resetCacheForTest();
    ClipStore.instance.resetForTest();
  });

  tearDown(() async {
    TestDefaultBinaryMessengerBinding.instance.defaultBinaryMessenger
        .setMockMethodCallHandler(channel, null);
    if (await tempDir.exists()) {
      await tempDir.delete(recursive: true);
    }
  });

  test('首次启动会写入示例数据，并把 demoSeeded 标记落盘', () async {
    final store = ClipStore.instance;
    await store.init();

    expect(store.clips.length, 4);
    final settings = File('${tempDir.path}/settings.json');
    expect(await settings.exists(), isTrue);
    expect(await settings.readAsString(), contains('"demoSeeded":true'));
  });

  test('清空后重启，示例数据不会再被补回来', () async {
    final store = ClipStore.instance;
    await store.init();
    expect(store.clips.length, 4);

    await store.clearAll();
    expect(store.clips, isEmpty);

    // 模拟杀掉应用再打开：内存状态清零，重新走一遍 init
    store.resetForTest();
    Bridge.resetCacheForTest();
    await store.init();

    expect(store.clips, isEmpty, reason: '清空是用户的明确意图，重启后不该自动补数据');
  });

  test('旧版本的设置文件（没有 demoSeeded 字段）升级后不会补示例数据', () async {
    // 模拟 1.1.1 之前留下的 settings.json：有设置、无 demoSeeded
    File('${tempDir.path}/settings.json').writeAsStringSync(
      '{"themeMode":"dark","exportFormat":"md","exportGroup":true,"exportImages":true}',
    );

    final store = ClipStore.instance;
    await store.init();

    expect(store.clips, isEmpty, reason: '老用户升级上来不该被塞示例数据');
  });

  test('清空后手动新增的内容，重启仍然在', () async {
    final store = ClipStore.instance;
    await store.init();
    await store.clearAll();

    await store.addClip(
      Clip(
        id: 'manual-1',
        type: ClipType.text,
        title: '手写的一条',
        summary: '正文',
        source: '手动',
        url: '',
        domain: '',
        tags: const [],
        createdAt: DateTime(2026, 11, 11, 12),
      ),
    );

    store.resetForTest();
    Bridge.resetCacheForTest();
    await store.init();

    expect(store.clips.length, 1);
    expect(store.clips.first.title, '手写的一条');
  });

  test('导出的备份能原样恢复（含图片）', () async {
    final store = ClipStore.instance;
    await store.init();
    await store.clearAll();

    // 造一条带图片的收藏
    final imageFile = File('${tempDir.path}/images/pic.jpg');
    await imageFile.parent.create(recursive: true);
    final imageBytes = List<int>.generate(256, (i) => (i * 3) % 256);
    await imageFile.writeAsBytes(imageBytes);
    await store.addClip(
      Clip(
        id: 'backup-1',
        type: ClipType.image,
        title: '要备份的图片',
        summary: '摘要',
        source: '测试',
        url: '',
        domain: '',
        tags: const ['摄影'],
        createdAt: DateTime(2026, 11, 12, 10),
        imageFileName: 'pic.jpg',
      ),
    );

    final backup = await store.createBackup();
    expect(await backup.exists(), isTrue);

    // 模拟卸载重装：数据清空、图片也没了
    await store.clearAll();
    expect(store.clips, isEmpty);
    expect(await imageFile.exists(), isFalse);

    // 从备份恢复
    final content = await store.readBackupFile(backup.path);
    expect(content.clipCount, 1);
    expect(content.imageCount, 1);

    final total = await store.applyBackup(content, replace: true);
    expect(total, 1);
    expect(store.clips.single.title, '要备份的图片');
    expect(store.clips.single.imageFileName, 'pic.jpg');
    expect(await imageFile.exists(), isTrue, reason: '图片要一起恢复');
    expect(await imageFile.readAsBytes(), imageBytes);
  });

  test('合并导入不会丢掉本地已有的内容', () async {
    final store = ClipStore.instance;
    await store.init();
    await store.clearAll();

    await store.addClip(
      Clip(
        id: 'local-1',
        type: ClipType.text,
        title: '本地新内容',
        summary: '',
        source: '',
        url: '',
        domain: '',
        tags: const [],
        createdAt: DateTime(2026, 11, 12, 9),
      ),
    );
    final backup = await store.createBackup();

    await store.addClip(
      Clip(
        id: 'local-2',
        type: ClipType.text,
        title: '备份之后加的',
        summary: '',
        source: '',
        url: '',
        domain: '',
        tags: const [],
        createdAt: DateTime(2026, 11, 12, 11),
      ),
    );

    final content = await store.readBackupFile(backup.path);
    final total = await store.applyBackup(content, replace: false);

    expect(total, 2);
    expect(store.clips.map((c) => c.id), containsAll(['local-1', 'local-2']));
  });

  test('编辑后的内容重启仍在，且没有变成第二条', () async {
    final store = ClipStore.instance;
    await store.init();
    await store.clearAll();

    await store.addClip(
      Clip(
        id: 'edit-persist',
        type: ClipType.text,
        title: '原标题',
        summary: '原正文',
        source: '剪贴板 · 文本',
        url: '',
        domain: '',
        tags: const [],
        createdAt: DateTime(2026, 11, 26, 10),
      ),
    );

    final original = store.clips.first;
    await store.updateClip(
      original.copyWith(
        type: ClipType.link,
        title: '改过的标题',
        summary: '改过的正文',
        source: '少数派 · sspai.com',
        url: 'https://sspai.com/post/1',
        domain: 'sspai.com',
        tags: const ['新标签'],
        createdAt: DateTime(2026, 11, 20, 9),
      ),
    );

    store.resetForTest();
    Bridge.resetCacheForTest();
    await store.init();

    expect(store.clips.length, 1);
    expect(store.clips.first.id, 'edit-persist');
    expect(store.clips.first.title, '改过的标题');
    expect(store.clips.first.url, 'https://sspai.com/post/1');
    expect(store.clips.first.type, ClipType.link);
    expect(store.clips.first.tags, ['新标签']);
    expect(store.clips.first.createdAt, DateTime(2026, 11, 20, 9));
  });

  test('备份只保留最近 3 份，旧备份会被清掉', () async {
    final store = ClipStore.instance;
    await store.init();
    await store.clearAll();

    final dir = Directory('${tempDir.path}/backups');
    await dir.create(recursive: true);
    for (var i = 0; i < 5; i++) {
      final file = File('${dir.path}/backup-2026-11-2$i.zip');
      await file.writeAsBytes([1, 2, 3]);
      await file.setLastModified(DateTime(2026, 11, 20 + i));
    }

    await store.pruneBackups();

    final names = dir
        .listSync()
        .whereType<File>()
        .map((file) => file.path.split(Platform.pathSeparator).last)
        .toList()
      ..sort();
    expect(names.length, 3);
    expect(names, contains('backup-2026-11-24.zip'), reason: '最新一份必须保留');
    expect(names, isNot(contains('backup-2026-11-20.zip')), reason: '最旧的应被清掉');
  });

  test('导出目录只保留最近 5 份', () async {
    final store = ClipStore.instance;
    await store.init();
    await store.clearAll();

    final dir = Directory('${tempDir.path}/exports');
    await dir.create(recursive: true);
    for (var i = 0; i < 7; i++) {
      final file = File('${dir.path}/clips-2026-11-2$i.md');
      await file.writeAsString('x');
      await file.setLastModified(DateTime(2026, 11, 20 + i));
    }

    await store.pruneExports();

    final names = dir
        .listSync()
        .whereType<File>()
        .map((file) => file.path.split(Platform.pathSeparator).last)
        .toList()
      ..sort();
    expect(names.length, 5);
    expect(names, contains('clips-2026-11-26.md'));
    expect(names, isNot(contains('clips-2026-11-20.md')));
  });

  test('最近同步时间会从 settings.json 读回（重启后仍在）', () async {
    final store = ClipStore.instance;
    await store.init();

    final settingsFile = File('${tempDir.path}/settings.json');
    final map = jsonDecode(await settingsFile.readAsString()) as Map<String, dynamic>;
    map['lastSyncAt'] = '2026-12-28T21:00:00.000';
    await settingsFile.writeAsString(jsonEncode(map));

    ClipStore.instance.resetForTest();
    Bridge.resetCacheForTest();
    await ClipStore.instance.init();
    expect(ClipStore.instance.lastSyncAt, DateTime(2026, 12, 28, 21));
  });
}
