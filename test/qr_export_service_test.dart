import 'package:flutter_test/flutter_test.dart';
import 'package:vaultly/models/vault_models.dart';
import 'package:vaultly/services/crypto/kdf.dart';
import 'package:vaultly/services/qr_export_service.dart';

/// 二维码导出协议验收（features/0005，ADR 0010 方案 C）：
/// - 编码产物无明文凭据（仅密文 URI）
/// - 错误主密码 / 篡改密文导入失败且统一文案，解密先于任何写入
/// - 正确主密码 + 有效期内编码 → 解码逐字段一致
/// - 无效时间戳拒收（已过期 / 未来时间戳 / 时钟偏差超 30s 容差）
/// - 容量超限阻断
/// - 每次轮换生成不同整码且均可解密
void main() {
  // 测试用小参数（生产 m=64MiB/t=3/p=1，ADR 0004 基线）。
  const kdf = KdfService(memoryKiB: 1024, iterations: 1, parallelism: 1);
  const password = 'master-P@ss-42';

  final t = 1700000000; // 生成时刻（unix 秒）
  final tMs = t * 1000;
  const validSeconds = 120;
  final expiresAt = t + validSeconds;

  List<AccountEntry> sampleEntries() {
    final now = DateTime.now().millisecondsSinceEpoch;
    return [
      AccountEntry(
        id: 'entry-1',
        categoryId: 'cat-1',
        name: 'Gmail 主账号',
        account: 'me@example.com',
        password: 'P@ssw0rd-GENERATED',
        totpSecret: 'JBSWY3DPEHPK3PXP',
        totpAlgorithm: TotpAlgorithm.sha256,
        totpDigits: 8,
        totpPeriod: 60,
        note: '恢复码：abcd-1234',
        icon: 'gmail',
        color: '#EA4335',
        favorite: true,
        tagIds: ['tag-1'],
        createdAt: now,
        updatedAt: now,
      ),
      AccountEntry(
        id: 'entry-2',
        categoryId: 'cat-2',
        name: '服务器 SSH',
        account: 'root@10.0.0.2',
        password: 'ssh-key-pw',
        createdAt: now,
        updatedAt: now,
      ),
      // 回收站条目不导出。
      AccountEntry(
        id: 'entry-3',
        categoryId: 'cat-3',
        name: '已删除条目',
        password: 'trashed-pw',
        createdAt: now,
        updatedAt: now,
        deletedAt: now,
      ),
    ];
  }

  /// 编码入口与 UI 同约定：只传活动条目（EntriesPage 传
  /// filteredEntries，不含回收站），服务层不做过滤。
  List<AccountEntry> activeEntries() {
    return sampleEntries().where((e) => e.deletedAt == null).toList();
  }

  Future<QrExportSession> establishedSession() async {
    final session = QrExportSession(kdf: kdf, validSeconds: validSeconds);
    await session.establish(password);
    return session;
  }

  Future<String> encodeUri(QrExportSession session, List<AccountEntry> entries) {
    return session.buildUri(entries, nowMs: tMs);
  }

  test('编码产物为密文 URI，不含任何明文凭据字段', () async {
    final session = await establishedSession();
    final uri = await encodeUri(session, sampleEntries());
    expect(uri.startsWith(QrExportSession.uriPrefix), isTrue);
    // d= 之后仅 base64url 字符（无 JSON 键名 / 明文出现的可能）。
    final encoded = uri.substring(QrExportSession.uriPrefix.length);
    expect(RegExp(r'^[A-Za-z0-9_\-]+$').hasMatch(encoded), isTrue);
    expect(uri.contains('P@ssw0rd-GENERATED'), isFalse);
    expect(uri.contains('JBSWY3DPEHPK3PXP'), isFalse);
    expect(uri.contains('password'), isFalse);
    expect(uri.contains('totpSecret'), isFalse);
    session.destroy();
  });

  test('编码 → 解码逐字段一致，回收站条目与归属字段不导出', () async {
    final session = await establishedSession();
    final uri = await encodeUri(session, activeEntries());
    final content = await QrExportProtocol.decode(
      uri,
      password,
      nowMs: tMs,
      kdf: kdf,
    );
    expect(content.entries.length, 2); // 回收站条目被排除
    expect(content.generatedAt, t);
    expect(content.expiresAt, expiresAt);
    final first = content.entries[0];
    const source = AccountEntry(
      id: 'ignored',
      categoryId: 'ignored',
      name: 'Gmail 主账号',
      account: 'me@example.com',
      password: 'P@ssw0rd-GENERATED',
      totpSecret: 'JBSWY3DPEHPK3PXP',
      totpAlgorithm: TotpAlgorithm.sha256,
      totpDigits: 8,
      totpPeriod: 60,
      note: '恢复码：abcd-1234',
      icon: 'gmail',
      color: '#EA4335',
      favorite: true,
      createdAt: 0,
      updatedAt: 0,
    );
    expect(first.name, source.name);
    expect(first.account, source.account);
    expect(first.password, source.password);
    expect(first.totpSecret, source.totpSecret);
    expect(first.totpAlgorithm, source.totpAlgorithm);
    expect(first.totpDigits, source.totpDigits);
    expect(first.totpPeriod, source.totpPeriod);
    expect(first.note, source.note);
    expect(first.icon, source.icon);
    expect(first.color, source.color);
    expect(first.favorite, source.favorite);
    // 裁剪字段为空壳：id / categoryId / tagIds 由接收端重建。
    expect(first.id, '');
    expect(first.categoryId, '');
    expect(first.tagIds, isEmpty);
    expect(first.deletedAt, isNull);
    expect(content.entries[1].password, 'ssh-key-pw');
    session.destroy();
  });

  test('错误主密码导入失败，统一文案不区分细节', () async {
    final session = await establishedSession();
    final uri = await encodeUri(session, sampleEntries());
    expect(
      () => QrExportProtocol.decode(uri, 'wrong-password', nowMs: tMs, kdf: kdf),
      throwsA(
        isA<QrExportPayloadException>().having(
          (e) => e.message,
          'message',
          '主密码错误或二维码已损坏',
        ),
      ),
    );
    session.destroy();
  });

  test('篡改密文导入失败（GCM 校验），不产生任何条目', () async {
    final session = await establishedSession();
    final payload = await session.buildPayload(sampleEntries(), nowMs: tMs);
    // 翻转密文区一个字节（头部之后）。
    final tampered = List<int>.of(payload);
    tampered[QrExportSession.headerLength + 2] ^= 0xff;
    final uri =
        '${QrExportSession.uriPrefix}${b64UrlEncode(tampered)}';
    expect(
      () => QrExportProtocol.decode(uri, password, nowMs: tMs, kdf: kdf),
      throwsA(isA<QrExportPayloadException>()),
    );
    session.destroy();
  });

  test('篡改头部时间戳被拒（明文内副本一致性校验）', () async {
    final session = await establishedSession();
    final payload = await session.buildPayload(sampleEntries(), nowMs: tMs);
    final tampered = List<int>.of(payload);
    final offset = 1 + QrExportSession.saltLength; // T 字段起始
    tampered[offset] = tampered[offset] ^ 0x01;
    final uri =
        '${QrExportSession.uriPrefix}${b64UrlEncode(tampered)}';
    expect(
      () => QrExportProtocol.decode(uri, password, nowMs: tMs, kdf: kdf),
      throwsA(isA<QrExportPayloadException>()),
    );
    session.destroy();
  });

  test('已过期二维码被拒收（now > expiresAt + 30s）', () async {
    final session = await establishedSession();
    final uri = await encodeUri(session, sampleEntries());
    final lateNowMs = (expiresAt + 31) * 1000;
    expect(
      () => QrExportProtocol.decode(uri, password, nowMs: lateNowMs, kdf: kdf),
      throwsA(
        isA<QrExportExpiredException>().having(
          (e) => e.message,
          'message',
          '二维码已过期或设备时间不同步',
        ),
      ),
    );
    session.destroy();
  });

  test('未来时间戳被拒收（now < T − 30s，时钟回拨超容差）', () async {
    final session = await establishedSession();
    final uri = await encodeUri(session, sampleEntries());
    final earlyNowMs = (t - 31) * 1000;
    expect(
      () => QrExportProtocol.decode(uri, password, nowMs: earlyNowMs, kdf: kdf),
      throwsA(isA<QrExportExpiredException>()),
    );
    session.destroy();
  });

  test('时钟偏差容差边界（±30s 整）内可正常解码', () async {
    final session = await establishedSession();
    final uri = await encodeUri(session, activeEntries());
    final contentEarly = await QrExportProtocol.decode(
      uri,
      password,
      nowMs: (t - 30) * 1000,
      kdf: kdf,
    );
    expect(contentEarly.entries.length, 2);
    final contentLate = await QrExportProtocol.decode(
      uri,
      password,
      nowMs: (expiresAt + 30) * 1000,
      kdf: kdf,
    );
    expect(contentLate.entries.length, 2);
    session.destroy();
  });

  test('容量超限阻断（QrExportCapacityException）', () async {
    final session = await establishedSession();
    // 大量伪随机备注（不可压缩）条目，远超 2160 字节阈值。
    final bigEntries = List<AccountEntry>.generate(
      40,
      (i) => AccountEntry(
        id: 'e$i',
        categoryId: 'c',
        name: '条目 $i',
        account: 'user$i@example.com',
        password: 'pw-$i',
        note: String.fromCharCodes(
          List.generate(
            600,
            (j) => 0x4e00 + ((i * 131 + j * 17) % 9000),
          ),
        ),
        createdAt: 0,
        updatedAt: 0,
      ),
    );
    expect(
      session.buildUri(bigEntries, nowMs: tMs),
      throwsA(
        isA<QrExportCapacityException>().having(
          (e) => e.message,
          'message',
          '账号数据超出单码容量，请使用备份文件导出',
        ),
      ),
    );
    session.destroy();
  });

  test('轮换：新时间戳 + 新 nonce 生成完全不同的码，且均可解密', () async {
    final session = await establishedSession();
    final entries = sampleEntries();
    final uri1 = await session.buildUri(entries, nowMs: tMs);
    final uri2 = await session.buildUri(entries, nowMs: (t + 5) * 1000);
    expect(uri1, isNot(uri2));
    final content1 = await QrExportProtocol.decode(
      uri1,
      password,
      nowMs: tMs,
      kdf: kdf,
    );
    final content2 = await QrExportProtocol.decode(
      uri2,
      password,
      nowMs: (t + 5) * 1000,
      kdf: kdf,
    );
    expect(content1.entries.length, content2.entries.length);
    expect(content2.generatedAt, t + 5);
    expect(content2.expiresAt, t + 5 + validSeconds);
    session.destroy();
  });

  test('会话销毁后不可再生成，isActive 归位', () async {
    final session = await establishedSession();
    expect(session.isActive, isTrue);
    session.destroy();
    expect(session.isActive, isFalse);
    expect(
      () => session.buildPayload(sampleEntries(), nowMs: tMs),
      throwsA(isA<StateError>()),
    );
  });

  test('分流识别：vlyx:// 命中，otpauth:// 与其余文本不命中', () {
    expect(
      QrExportProtocol.isExportUri(
        'vlyx://export/v1?d=AAECAwQFBgcICQ',
      ),
      isTrue,
    );
    expect(
      QrExportProtocol.isExportUri(
        'otpauth://totp/Vaultly:me?secret=JBSWY3DPEHPK3PXP',
      ),
      isFalse,
    );
    expect(QrExportProtocol.isExportUri('random text'), isFalse);
    expect(QrExportProtocol.isExportUri('vlyx://export/v2?d=x'), isFalse);
  });
}
