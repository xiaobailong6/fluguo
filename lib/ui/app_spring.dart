import 'package:flutter/foundation.dart';
import 'package:flutter/physics.dart';
import 'package:flutter/scheduler.dart';
import 'package:flutter/widgets.dart';

/// 连续改目标时保留位置、速度和正在运行的 ticker。
///
/// 借鉴 prism_ui 0.1.3 navigation_dock.dart 的 _Spring（GPL-3.0）：
/// https://github.com/chen08209/prism_ui
/// 本地增加有限时长收尾、隐藏/失活降级；不带其手势、命中或主题代码。
class AppSpring extends ChangeNotifier
    with WidgetsBindingObserver
    implements ValueListenable<double> {
  AppSpring({required TickerProvider vsync, required double value})
    : _value = value,
      _target = value {
    _ticker = vsync.createTicker(_tick);
    WidgetsBinding.instance.addObserver(this);
    final state = WidgetsBinding.instance.lifecycleState;
    _active = state == null || state == AppLifecycleState.resumed;
  }

  late final Ticker _ticker;
  double _value;
  double _target;
  _TimedSpring? _simulation;
  Duration _elapsed = Duration.zero;
  Duration _started = Duration.zero;
  bool _enabled = true;
  bool _active = true;

  @override
  double get value => _value;
  double get target => _target;
  bool get isAnimating => _simulation != null;
  double get velocity => _simulation?.dx(_secondsSinceStart) ?? 0;

  double get _secondsSinceStart =>
      (_elapsed - _started).inMicroseconds / Duration.microsecondsPerSecond;

  set enabled(bool value) {
    _enabled = value;
    if (!value) jumpTo(_target);
  }

  void animateTo(
    double target, {
    required Duration duration,
    double bounce = .18,
    double? initialVelocity,
  }) {
    assert(target.isFinite);
    assert(bounce >= 0 && bounce < 1);
    if (!_enabled || !_active || duration <= Duration.zero) {
      jumpTo(target);
      return;
    }
    final seconds = duration.inMicroseconds / Duration.microsecondsPerSecond;
    assert(initialVelocity == null || initialVelocity.isFinite);
    if (initialVelocity == null &&
        target == _target &&
        (_simulation?.seconds == seconds ||
            (_simulation == null && _value == target))) {
      return;
    }
    final speed = initialVelocity ?? velocity;
    _target = target;
    _simulation = _TimedSpring(
      from: _value,
      to: target,
      velocity: speed,
      duration: duration,
      bounce: bounce,
    );
    if (_ticker.isActive) {
      _started = _elapsed;
    } else {
      _elapsed = _started = Duration.zero;
      _ticker.start();
    }
  }

  void jumpTo(double value) {
    assert(value.isFinite);
    final changed = _value != value || isAnimating;
    _simulation = null;
    _ticker.stop();
    _value = _target = value;
    if (changed) notifyListeners();
  }

  void _tick(Duration elapsed) {
    _elapsed = elapsed;
    final simulation = _simulation!;
    final time = _secondsSinceStart;
    if (time >= simulation.seconds) {
      jumpTo(_target);
    } else {
      _value = simulation.x(time);
      notifyListeners();
    }
  }

  @override
  void didChangeAppLifecycleState(AppLifecycleState state) {
    _active = state == AppLifecycleState.resumed;
    if (!_active) jumpTo(_target);
  }

  @override
  void dispose() {
    WidgetsBinding.instance.removeObserver(this);
    _ticker.dispose();
    super.dispose();
  }
}

/// 弹簧的尾部用 Hermite 残差修正：起点位置/速度不变，期限处精确到位且速度为零。
/// Duration 是实际结束上限，电视端不会在 200ms 之后继续等物理弹簧收敛。
class _TimedSpring {
  _TimedSpring({
    required double from,
    required double to,
    required double velocity,
    required Duration duration,
    required double bounce,
  }) : seconds = duration.inMicroseconds / Duration.microsecondsPerSecond,
       _spring = SpringSimulation(
         SpringDescription.withDurationAndBounce(
           duration: Duration(
             microseconds: (duration.inMicroseconds * .7).round(),
           ),
           bounce: bounce,
         ),
         from,
         to,
         velocity,
       ) {
    _positionResidual = to - _spring.x(seconds);
    _velocityResidual = -_spring.dx(seconds) * seconds;
  }

  final double seconds;
  final SpringSimulation _spring;
  late final double _positionResidual;
  late final double _velocityResidual;

  double x(double time) {
    final u = time / seconds;
    return _spring.x(time) +
        _positionResidual * u * u * (3 - 2 * u) +
        _velocityResidual * u * u * (u - 1);
  }

  double dx(double time) {
    final u = time / seconds;
    return _spring.dx(time) +
        (_positionResidual * 6 * u * (1 - u) +
                _velocityResidual * u * (3 * u - 2)) /
            seconds;
  }
}
