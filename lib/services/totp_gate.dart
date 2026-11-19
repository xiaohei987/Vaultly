/// 登录二次验证连续失败限次与退避（ADR 0014 / features/0008 待定项定稿）。
///
/// 参数：连续失败 [maxAttempts] 次后进入退避，冷却时长自 [baseCooldown]
/// 起按连续超限次数翻倍，封顶 [maxCooldown]。验证成功即清零计数。
/// 内存态（不落盘）：应用重启后计数清零，退避为防爆破的软措施而非密钥。
class TotpGate {
  TotpGate({
    this.maxAttempts = 5,
    this.baseCooldown = const Duration(seconds: 30),
    this.maxCooldown = const Duration(minutes: 15),
    DateTime Function()? clock,
  })  : clock = clock ?? _systemClock;

  /// 允许的连续失败次数上限（第 [maxAttempts] 次失败后开始退避）。
  final int maxAttempts;

  /// 首次退避的基础冷却时长。
  final Duration baseCooldown;

  /// 冷却时长上限（连续多轮失败封顶）。
  final Duration maxCooldown;

  final DateTime Function() clock;

  int _consecutiveFailures = 0;

  /// 当前退避轮次：连续失败达到 [maxAttempts] 次内不退避，第
  /// maxAttempts+1 次失败进入第 1 轮（baseCooldown），此后每累计
  /// maxAttempts 次失败轮次加一（冷却翻倍），封顶 maxCooldown。
  int get _backoffRounds {
    final over = _consecutiveFailures - maxAttempts;
    if (over < 1) {
      return 0;
    }
    return (over - 1) ~/ maxAttempts + 1;
  }

  DateTime? _backoffUntil;

  DateTime _now() => clock();

  /// 剩余冷却毫秒数；不在退避中返回 0。
  int backoffRemainingMs([DateTime? now]) {
    final until = _backoffUntil;
    if (until == null) {
      return 0;
    }
    final current = now ?? _now();
    if (current.isBefore(until)) {
      return until.difference(current).inMilliseconds;
    }
    return 0;
  }

  /// 是否正处于退避冷却中。
  bool get isBackingOff => backoffRemainingMs() > 0;

  /// 记录一次验证失败：超限后按轮次翻倍冷却。
  void recordFailure([DateTime? now]) {
    _consecutiveFailures += 1;
    final rounds = _backoffRounds;
    if (rounds <= 0) {
      _backoffUntil = null;
      return;
    }
    var cooldown = baseCooldown * (1 << (rounds - 1));
    if (cooldown > maxCooldown) {
      cooldown = maxCooldown;
    }
    final current = now ?? _now();
    _backoffUntil = current.add(cooldown);
  }

  /// 记录一次验证成功：清零计数与退避状态。
  void recordSuccess() {
    _consecutiveFailures = 0;
    _backoffUntil = null;
  }

  /// 清空全部状态（锁定 / 换绑定等场景重置）。
  void reset() {
    _consecutiveFailures = 0;
    _backoffUntil = null;
  }
}

DateTime _systemClock() => DateTime.now();
