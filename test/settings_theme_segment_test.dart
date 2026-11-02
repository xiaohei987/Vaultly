import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

/// 主题模式分段按钮布局回归：「跟随系统」标签不得折行。
///
/// 复现 settings_page.dart 外观卡片的真实可用宽度：
/// 屏幕宽 - ListView 水平内边距 16 - 卡片内容水平内边距 16。
/// 384dp（1080x2400 @ 450dpi，如小米）与 360dp（如 Pixel）两档窄屏都要单行。
void main() {
  const segments = [
    ButtonSegment(
      value: ThemeMode.system,
      icon: Icon(Icons.brightness_auto_outlined, size: 18),
      label: Text('跟随系统'),
    ),
    ButtonSegment(
      value: ThemeMode.light,
      icon: Icon(Icons.light_mode_outlined, size: 18),
      label: Text('浅色'),
    ),
    ButtonSegment(
      value: ThemeMode.dark,
      icon: Icon(Icons.dark_mode_outlined, size: 18),
      label: Text('深色'),
    ),
  ];

  Future<void> pumpAtWidth(WidgetTester tester, double screenWidth) async {
    tester.view.physicalSize = Size(screenWidth, 800);
    tester.view.devicePixelRatio = 1.0;
    addTearDown(tester.view.reset);

    await tester.pumpWidget(
      MaterialApp(
        home: Scaffold(
          body: ListView(
            padding: const EdgeInsets.symmetric(horizontal: 16),
            children: [
              Card(
                child: Padding(
                  padding: const EdgeInsets.fromLTRB(16, 16, 16, 8),
                  child: FittedBox(
                    fit: BoxFit.scaleDown,
                    child: SegmentedButton<ThemeMode>(
                      segments: segments,
                      selected: {ThemeMode.system},
                      onSelectionChanged: (_) {},
                    ),
                  ),
                ),
              ),
            ],
          ),
        ),
      ),
    );
  }

  testWidgets('384dp 屏宽下「跟随系统」单行显示', (tester) async {
    await pumpAtWidth(tester, 384);
    expect(
      tester.getSize(find.text('跟随系统')).height,
      lessThan(30),
      reason: '标签高度超过一行（约 20），说明折行了',
    );
  });

  testWidgets('360dp 屏宽下「跟随系统」单行显示', (tester) async {
    await pumpAtWidth(tester, 360);
    expect(
      tester.getSize(find.text('跟随系统')).height,
      lessThan(30),
      reason: '标签高度超过一行（约 20），说明折行了',
    );
  });
}
