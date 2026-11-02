import 'dart:io';

import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/core/brands.dart';
import 'package:vaultly/models/vault_models.dart';

/// 品牌目录验收（interfaces/0001 icon 字段）：
/// - 注册表完整性（slug / 名称唯一、分组合法、品牌色格式）；
/// - 资产文件与注册表一一对应（宿主机文件校验）；
/// - suggestSlug 自动识别规则（包含匹配、最长命中优先、单字符不匹配）。
void main() {
  group('注册表完整性', () {
    test('slug 唯一且非空', () {
      final slugs = BrandCatalog.all.map((b) => b.slug).toList();
      expect(slugs, everyElement(isNotEmpty));
      expect(slugs.toSet().length, slugs.length, reason: 'slug 不得重复');
    });

    test('展示名唯一', () {
      final names = BrandCatalog.all.map((b) => b.name).toList();
      expect(names.toSet().length, names.length, reason: '展示名不得重复');
    });

    test('分组合法且与内置类型分类对齐', () {
      expect(BrandCatalog.groups.toSet().difference(
            BuiltInCategories.names.toSet(),
          ), isEmpty, reason: '分组必须是内置分类的子集（不含其他 / 导入）');
      for (final b in BrandCatalog.all) {
        expect(BrandCatalog.groups, contains(b.group), reason: '${b.slug} 分组非法');
      }
    });

    test('品牌色为 #RRGGBB 格式', () {
      for (final b in BrandCatalog.all) {
        expect(b.color, matches(RegExp(r'^#[0-9A-Fa-f]{6}$')), reason: b.slug);
      }
    });

    test('资产扩展名合法', () {
      for (final b in BrandCatalog.all) {
        expect(const {'svg', 'png'}, contains(b.assetExt), reason: b.slug);
      }
    });

    test('每个品牌都有对应资产文件（打包完整性）', () {
      for (final b in BrandCatalog.all) {
        final file = File('assets/brands/${b.slug}.${b.assetExt}');
        expect(file.existsSync(), isTrue, reason: '缺少资产 ${file.path}');
      }
    });

    test('PNG 资产为合法 PNG 且非占位小图（魔数与尺寸校验）', () {
      const pngMagic = [0x89, 0x50, 0x4E, 0x47, 0x0D, 0x0A, 0x1A, 0x0A];
      for (final b in BrandCatalog.all.where((b) => b.assetExt == 'png')) {
        final bytes =
            File('assets/brands/${b.slug}.png').readAsBytesSync();
        expect(bytes.length, greaterThan(256), reason: '${b.slug} 过小，疑似占位图');
        expect(bytes.sublist(0, 8), pngMagic, reason: '${b.slug} 非 PNG 内容');
      }
    });

    test('SVG 资产含路径数据（非空壳文件）', () {
      for (final b in BrandCatalog.all.where((b) => b.assetExt == 'svg')) {
        final content =
            File('assets/brands/${b.slug}.svg').readAsStringSync();
        expect(content, contains('<path'), reason: '${b.slug} 无路径数据');
      }
    });

    test('资产目录无注册表之外的孤儿文件', () {
      final known = BrandCatalog.all
          .map((b) => '${b.slug}.${b.assetExt}')
          .toSet();
      final files = Directory('assets/brands')
          .listSync()
          .whereType<File>()
          .map((f) => f.uri.pathSegments.last)
          .toSet();
      expect(files.difference(known), isEmpty, reason: '未注册的资产文件');
    });
  });

  group('检索', () {
    test('bySlug / byName / byGroup', () {
      expect(BrandCatalog.bySlug('github')!.name, 'GitHub');
      expect(BrandCatalog.bySlug('nope'), isNull);
      expect(BrandCatalog.byName('微信')!.slug, 'wechat');
      expect(BrandCatalog.byName('不存在'), isNull);
      expect(
        BrandCatalog.byGroup('AI 助手').every((b) => b.group == 'AI 助手'),
        isTrue,
      );
    });
  });

  group('suggestSlug 自动识别', () {
    test('英文名大小写不敏感', () {
      expect(BrandCatalog.suggestSlug('GitHub账号'), 'github');
      expect(BrandCatalog.suggestSlug('my github account'), 'github');
      expect(BrandCatalog.suggestSlug('STEAM 帐号'), 'steam');
    });

    test('别名命中', () {
      expect(BrandCatalog.suggestSlug('我的GPT'), 'chatgpt');
      expect(BrandCatalog.suggestSlug('twitter 主号'), 'x');
      expect(BrandCatalog.suggestSlug('微信支付备用'), 'wechat');
      expect(BrandCatalog.suggestSlug('B站账号'), 'bilibili');
      expect(BrandCatalog.suggestSlug('163邮箱'), 'mail163');
    });

    test('中文名包含匹配', () {
      expect(BrandCatalog.suggestSlug('小红书登录账号'), 'xiaohongshu');
      expect(BrandCatalog.suggestSlug('招商银行之外的支付宝'), 'alipay');
    });

    test('最长命中优先（QQ vs QQ音乐）', () {
      expect(BrandCatalog.suggestSlug('QQ音乐会员'), 'qqmusic');
      expect(BrandCatalog.suggestSlug('QQ'), 'qq');
    });

    test('未命中与噪音场景', () {
      expect(BrandCatalog.suggestSlug(''), isNull);
      expect(BrandCatalog.suggestSlug('无名网站'), isNull);
      expect(BrandCatalog.suggestSlug('example@example.com'), isNull,
          reason: 'example 含单字符 x，不参与匹配');
    });

    test('Apple / Google 大牌命中', () {
      expect(BrandCatalog.suggestSlug('Apple ID'), 'apple');
      expect(BrandCatalog.suggestSlug('谷歌账号'), 'google');
    });

    test('X 旗下 Grok 识别', () {
      expect(BrandCatalog.bySlug('grok')!.group, 'AI 助手');
      expect(BrandCatalog.suggestSlug('Grok 账号'), 'grok');
      expect(BrandCatalog.suggestSlug('xai api key'), 'grok', reason: '别名 xai 命中');
    });

    test('国外eSIM卡通用品牌识别', () {
      expect(BrandCatalog.bySlug('overseas-esim')!.group, '运营商');
      expect(BrandCatalog.suggestSlug('日本旅行 eSIM 卡激活码'), 'overseas-esim');
      expect(BrandCatalog.suggestSlug('我的E-SIM'), 'overseas-esim', reason: '别名 e-sim 命中');
    });
  });
}
