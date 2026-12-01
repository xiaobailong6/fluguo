import 'dart:async';

import 'package:duanju_app/models.dart';
import 'package:duanju_app/ui/app_scope.dart';
import 'package:duanju_app/ui/explore/explore_page.dart';
import 'package:duanju_app/ui/explore/explore_hero.dart';
import 'package:duanju_app/ui/shell/app_shell.dart';
import 'package:duanju_app/ui/widgets/category_tabs.dart';
import 'package:duanju_app/ui/widgets/drama_grid.dart';
import 'package:duanju_app/ui/widgets/drama_tile.dart';
import 'package:duanju_app/ui/widgets/skeleton_pulse.dart';
import 'package:flutter/material.dart';
import 'package:flutter_test/flutter_test.dart';

import 'support/fakes.dart';

class _HeldRepository extends FakeRepository {
  var result = Completer<CatalogPage>();
  @override
  Future<CatalogPage> recommendations(
    String genre, {
    bool more = false,
    bool force = false,
  }) => result.future;
}

void main() {
  for (final form in FormFactor.values) {
    testWidgets('探索页首屏骨架适配 $form，刷新保留内容与滚动位置', (tester) async {
      tester.view.devicePixelRatio = 1;
      tester.view.physicalSize = form == FormFactor.phone
          ? const Size(390, 844)
          : const Size(1280, 800);
      addTearDown(tester.view.resetDevicePixelRatio);
      addTearDown(tester.view.resetPhysicalSize);
      final repo = _HeldRepository();
      final store = await openStore();
      await tester.pumpWidget(
        MaterialApp(
          theme: ThemeData(
            colorSchemeSeed: Colors.pink,
            brightness: Brightness.dark,
          ),
          home: MediaQuery(
            data: MediaQueryData(
              size: tester.view.physicalSize,
              textScaler: TextScaler.linear(form == FormFactor.phone ? 2 : 1),
            ),
            child: AppScope(
              repository: repo,
              formFactor: form,
              child: ExplorePage(store: store),
            ),
          ),
        ),
      );
      // 加载期间有意持续呼吸，不能等待所有动画停止。
      await tester.pump();
      await tester.pump(const Duration(milliseconds: 400));
      expect(find.byType(DramaSkeletonGrid), findsWidgets);
      expect(find.byType(CircularProgressIndicator), findsNothing);
      expect(find.byType(DramaTile), findsNothing);
      expect(tester.takeException(), isNull);
      final heroRect = tester.getRect(find.byType(ExploreHeroSkeleton));
      final hero = tester.widget<ExploreHeroSkeleton>(
        find.byType(ExploreHeroSkeleton),
      );
      final grid = tester.widget<DramaSkeletonGrid>(
        find.byType(DramaSkeletonGrid).first,
      );
      expect(hero.opacity, same(grid.opacity));
      final opacity = hero.opacity.value;
      await tester.pump(const Duration(milliseconds: 200));
      expect(tester.getRect(find.byType(ExploreHeroSkeleton)), heroRect);
      if (form == FormFactor.television) {
        expect(hero.opacity.value, 1);
      } else {
        expect(hero.opacity.value, isNot(opacity));
      }
      repo.result.complete(
        CatalogPage(List.generate(30, (i) => drama('poster-$i'))),
      );
      await tester.pump();
      expect(find.byType(DramaSkeletonGrid).hitTestable(), findsNothing);
      await tester.pumpAndSettle();
      expect(find.byType(DramaTile), findsWidgets);
      expect(tester.getRect(find.byType(ExploreHero)), heroRect);
      expect(find.byType(DramaSkeletonGrid).hitTestable(), findsNothing);
      expect(
        tester
            .widgetList<SkeletonPulse>(find.byType(SkeletonPulse))
            .every((pulse) => !pulse.active),
        isTrue,
      );
      final scroll = tester
          .widget<CustomScrollView>(find.byType(CustomScrollView).first)
          .controller!;
      scroll.jumpTo(100);
      await tester.pumpAndSettle();
      final offset = scroll.offset;
      if (form != FormFactor.television) {
        repo.result = Completer<CatalogPage>();
        final refreshed = tester
            .widget<RefreshIndicator>(find.byType(RefreshIndicator))
            .onRefresh();
        await tester.pump();
        expect(find.byType(DramaTile), findsWidgets);
        expect(find.byType(DramaSkeletonGrid).hitTestable(), findsNothing);
        expect(scroll.offset, offset);
        repo.result.complete(
          CatalogPage(List.generate(30, (i) => drama('poster-$i'))),
        );
        await refreshed;
        await tester.pumpAndSettle();
      }
      expect(tester.takeException(), isNull);
      await tester.pumpWidget(const SizedBox());
    });
  }

  testWidgets('骨架沿用网格的列宽与字号高度，布局无常驻 ticker', (tester) async {
    await tester.pumpWidget(
      MaterialApp(
        home: AppScope(
          repository: FakeRepository(),
          formFactor: FormFactor.phone,
          child: CustomScrollView(
            slivers: const [DramaSkeletonGrid(width: 800)],
          ),
        ),
      ),
    );
    await tester.pumpAndSettle();
    final grid = tester.widget<SliverGrid>(find.byType(SliverGrid));
    final expected =
        dramaGridDelegate(tester.element(find.byType(DramaSkeletonGrid)), 800)
            as SliverGridDelegateWithFixedCrossAxisCount;
    final actual =
        grid.gridDelegate as SliverGridDelegateWithFixedCrossAxisCount;
    expect(actual.crossAxisCount, expected.crossAxisCount);
    expect(actual.mainAxisExtent, expected.mainAxisExtent);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
  });

  testWidgets('真实外壳切分类和底栏后隐藏骨架停止，返回继续呼吸', (tester) async {
    await tester.binding.setSurfaceSize(const Size(390, 844));
    addTearDown(() => tester.binding.setSurfaceSize(null));
    final store = await openStore();
    final repo = _HeldRepository();
    await tester.pumpWidget(
      MaterialApp(
        builder: (_, child) => AppScope(
          repository: repo,
          formFactor: FormFactor.phone,
          child: child!,
        ),
        home: AppShell(store: store),
      ),
    );
    await tester.pump();
    await tester.pump(const Duration(milliseconds: 500));
    var hero = tester.widget<ExploreHeroSkeleton>(
      find.byType(ExploreHeroSkeleton),
    );
    expect(hero.opacity.value, lessThan(1));
    tester
        .widget<CategoryTabs<String>>(find.byType(CategoryTabs<String>))
        .onSelected('');
    await tester.pumpAndSettle();
    // 分类页允许被 PageView 回收；不读取已销毁动画的最后一帧。
    expect(tester.binding.transientCallbackCount, 0);
    tester
        .widget<CategoryTabs<String>>(find.byType(CategoryTabs<String>))
        .onSelected('app:recommend');
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }
    hero = tester.widget<ExploreHeroSkeleton>(find.byType(ExploreHeroSkeleton));
    final scroll = tester
        .widget<CustomScrollView>(
          find.ancestor(
            of: find.byType(ExploreHeroSkeleton),
            matching: find.byType(CustomScrollView),
          ),
        )
        .controller;
    await tester.tap(find.text('追剧').last);
    await tester.pumpAndSettle();
    expect(hero.opacity.value, 1);
    expect(tester.binding.transientCallbackCount, 0);
    await tester.tap(find.text('短剧').last);
    for (var i = 0; i < 20; i++) {
      await tester.pump(const Duration(milliseconds: 25));
    }
    expect(
      tester
          .widget<ExploreHeroSkeleton>(find.byType(ExploreHeroSkeleton))
          .opacity
          .value,
      lessThan(1),
    );
    expect(
      tester
          .widget<CustomScrollView>(
            find.ancestor(
              of: find.byType(ExploreHeroSkeleton),
              matching: find.byType(CustomScrollView),
            ),
          )
          .controller,
      same(scroll),
    );
    repo.result.completeError(StateError('offline'));
    await tester.pumpAndSettle();
    expect(find.byType(DramaSkeletonGrid).hitTestable(), findsNothing);
    expect(tester.binding.transientCallbackCount, 0);
    expect(tester.takeException(), isNull);
    await tester.pumpWidget(const SizedBox());
  });
}
