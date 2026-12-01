import 'package:duanju_app/ui/app_spring.dart';
import 'package:flutter/widgets.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('连续改目标保留当前位置和速度，每帧更新仍前进', (tester) async {
    final spring = AppSpring(vsync: tester, value: 0);
    addTearDown(spring.dispose);
    const duration = Duration(milliseconds: 360);
    spring.animateTo(2, duration: duration);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 48));
    final before = spring.value;
    final speed = spring.velocity;
    expect(before, greaterThan(0));
    expect(speed, greaterThan(0));
    spring.animateTo(-1, duration: duration);
    expect(spring.value, before);
    expect(spring.velocity, closeTo(speed, 1e-9));
    // 重定向不是新 ticker；下一帧便前进，并逐渐反向。
    await tester.pump(const Duration(milliseconds: 1));
    expect(spring.value, greaterThan(before));
    for (var i = 0; i < 20; i++) {
      spring.animateTo(2 + i / 20, duration: duration);
      await tester.pump(const Duration(milliseconds: 8));
    }
    expect(spring.value, greaterThan(before + .5));
    await tester.pump(duration);
    expect(spring.value, spring.target);
    expect(spring.velocity, 0);
    expect(spring.isAnimating, isFalse);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('有限时间内轻微回弹并精确落位，200ms 档不留尾巴', (tester) async {
    final spring = AppSpring(vsync: tester, value: 0);
    addTearDown(spring.dispose);
    const duration = Duration(milliseconds: 200);
    spring.animateTo(1, duration: duration, bounce: .24);
    await tester.pump();
    var peak = 0.0;
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 10));
      peak = spring.value > peak ? spring.value : peak;
    }
    expect(peak, greaterThan(1));
    expect(peak, lessThan(1.06));
    expect(spring.value, 1);
    expect(spring.velocity, 0);
    expect(tester.binding.transientCallbackCount, 0);
  });

  testWidgets('隐藏、零时长与生命周期失活立即落位，恢复不补播', (tester) async {
    final spring = AppSpring(vsync: tester, value: 0);
    addTearDown(spring.dispose);
    const duration = Duration(milliseconds: 200);
    spring.animateTo(1, duration: duration);
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 32));
    spring.enabled = false;
    expect(spring.value, 1);
    expect(spring.isAnimating, isFalse);
    spring.animateTo(2, duration: duration);
    expect(spring.value, 2);
    spring.enabled = true;
    spring.animateTo(3, duration: Duration.zero);
    expect(spring.value, 3);
    spring.animateTo(0, duration: duration);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(spring.value, 0);
    spring.animateTo(4, duration: duration);
    expect(spring.value, 4);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    await tester.pump();
    expect(spring.value, 4);
    expect(tester.binding.transientCallbackCount, 0);
  });
}
