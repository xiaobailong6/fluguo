import 'package:duanju_app/ui/player/player_keyboard.dart';
import 'package:flutter/material.dart';
import 'package:flutter/services.dart';
import 'package:flutter_test/flutter_test.dart';

void main() {
  testWidgets('嵌套路由被根级无焦点弹窗覆盖时不接管快捷键', (tester) async {
    final root = GlobalKey<NavigatorState>();
    final focus = FocusNode();
    var actions = 0;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: root,
        home: Navigator(
          onGenerateRoute: (_) => MaterialPageRoute<void>(
            builder: (_) => PlayerKeyboard(
              enabled: () => true,
              onCancel: () {},
              onKey: (event) {
                if (event is KeyDownEvent) actions++;
                return KeyEventResult.handled;
              },
              child: Scaffold(
                body: TextButton(
                  focusNode: focus,
                  onPressed: () {},
                  child: const Text('选集'),
                ),
              ),
            ),
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(actions, 1);
    root.currentState!.push(
      DialogRoute<void>(
        context: root.currentContext!,
        requestFocus: false,
        builder: (_) => const AlertDialog(content: Text('覆盖')),
      ),
    );
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(actions, 1);
    root.currentState!.pop();
    await tester.pumpAndSettle();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(actions, 2);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });
  testWidgets('子控件有焦点时快捷键只处理一次，回车保留控件动作', (tester) async {
    final focus = FocusNode();
    var actions = 0, buttons = 0;
    await tester.pumpWidget(
      MaterialApp(
        home: Builder(
          builder: (context) => PlayerKeyboard(
            enabled: () => true,
            onCancel: () {},
            onKey: (event) {
              if (event.logicalKey != LogicalKeyboardKey.space) {
                return KeyEventResult.ignored;
              }
              if (event is KeyDownEvent) actions++;
              return KeyEventResult.handled;
            },
            child: Scaffold(
              body: TextButton(
                focusNode: focus,
                onPressed: () => buttons++,
                child: const Text('选集'),
              ),
            ),
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    await tester.pump();
    expect(actions, 1);
    expect(buttons, 0);
    await tester.sendKeyEvent(LogicalKeyboardKey.enter);
    await tester.pump();
    expect(buttons, 1);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
  });

  testWidgets('文本输入、覆盖路由和失活取消持键并放过输入', (tester) async {
    final focus = FocusNode(), input = FocusNode();
    final navigator = GlobalKey<NavigatorState>();
    var active = true, held = false, actions = 0;
    await tester.pumpWidget(
      MaterialApp(
        navigatorKey: navigator,
        home: Builder(
          builder: (context) => PlayerKeyboard(
            enabled: () => active,
            onCancel: () => held = false,
            onKey: (event) {
              if (event is KeyDownEvent) {
                actions++;
                held = true;
              }
              return KeyEventResult.handled;
            },
            child: Scaffold(
              body: Column(
                children: [
                  TextButton(
                    focusNode: focus,
                    onPressed: () {},
                    child: const Text('选集'),
                  ),
                  TextField(focusNode: input),
                ],
              ),
            ),
          ),
        ),
      ),
    );
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    expect(held, isTrue);
    input.requestFocus();
    await tester.pump();
    expect(held, isFalse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(actions, 1);
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    expect(held, isTrue);
    navigator.currentState!.push(
      DialogRoute<void>(
        context: navigator.currentContext!,
        builder: (_) => const AlertDialog(content: Text('设置')),
      ),
    );
    await tester.pumpAndSettle();
    expect(held, isFalse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(actions, 2);
    navigator.currentState!.pop();
    await tester.pumpAndSettle();
    focus.requestFocus();
    await tester.pump();
    await tester.sendKeyDownEvent(LogicalKeyboardKey.arrowRight);
    expect(held, isTrue);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.inactive);
    expect(held, isFalse);
    await tester.sendKeyUpEvent(LogicalKeyboardKey.arrowRight);
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(actions, 3);
    tester.binding.handleAppLifecycleStateChanged(AppLifecycleState.resumed);
    active = false;
    await tester.sendKeyEvent(LogicalKeyboardKey.space);
    expect(actions, 3);
    await tester.pumpWidget(const SizedBox());
    focus.dispose();
    input.dispose();
  });
}
