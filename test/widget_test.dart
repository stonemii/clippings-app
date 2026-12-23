import 'package:clippings/theme.dart';
import 'package:clippings/widgets.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('TagPill 在 Wrap 里按内容收缩，不会每个占满一行', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        theme: AppTheme.light(),
        home: const Scaffold(
          body: Wrap(
            spacing: 8,
            runSpacing: 8,
            children: [
              TagPill(label: '设计'),
              TagPill(label: '已完成 8'),
            ],
          ),
        ),
      ),
    );

    final first = find.byType(TagPill).at(0);
    final second = find.byType(TagPill).at(1);
    final size = tester.getSize(first);

    // 一个短胶囊不该被撑成整行（测试画布宽 800）
    expect(size.width, lessThan(140));
    // 两个胶囊排在同一行
    expect(tester.getTopLeft(first).dy, tester.getTopLeft(second).dy);
  });
}
