import 'dart:math' as math;

import 'package:flutter/material.dart';
import 'package:flutter/services.dart';

import '../../drama_feed.dart';
import '../../local_store.dart';
import '../../models.dart';
import '../app_scope.dart';
import 'drama_tile.dart';
import 'failure_recovery.dart';
import 'favorite_builder.dart';

(int, double, double) _gridLayout(BuildContext context, double width) =>
    switch (AppScope.formFactorOf(context)) {
      FormFactor.phone => (3, 10.0, 22.0),
      FormFactor.television => (
        ((width + 20) / 120).floor().clamp(3, 8),
        20.0,
        24.0,
      ),
      FormFactor.window => (
        math.max(2, ((width + 18) / 178).floor()),
        18.0,
        24.0,
      ),
      FormFactor.pad => ((width / 180).floor().clamp(4, 9), 18.0, 22.0),
    };

double dramaTileWidth(BuildContext context, double width) {
  final (columns, spacing, _) = _gridLayout(context, width);
  return (width - (columns - 1) * spacing) / columns;
}

/// 由已算好的列数/间距拼出 grid delegate。
///
/// 拆成两层是为了让调用方只走一次 _gridLayout：`DramaSliverGrid.build`
/// 已经需要列数来包 `wrapGridRow`，这里再让 delegate 自己算一遍就等于
/// 每次 build 多做一次 formFactor 查询。
SliverGridDelegate _gridDelegate(
  BuildContext context, {
  required int columns,
  required double spacing,
  required double runSpacing,
  required double width,
}) {
  final tile = (width - (columns - 1) * spacing) / columns;
  return SliverGridDelegateWithFixedCrossAxisCount(
    crossAxisCount: columns,
    crossAxisSpacing: spacing,
    mainAxisSpacing: runSpacing,
    mainAxisExtent: DramaTile.extentFor(context, tile),
  );
}

SliverGridDelegate dramaGridDelegate(BuildContext context, double width) {
  final (columns, spacing, runSpacing) = _gridLayout(context, width);
  return _gridDelegate(
    context,
    columns: columns,
    spacing: spacing,
    runSpacing: runSpacing,
    width: width,
  );
}

KeyEventResult wrapGridRow(int index, int columns, int count, KeyEvent event) {
  if (event is KeyUpEvent) return KeyEventResult.ignored;
  final primary = FocusManager.instance.primaryFocus;
  final last = count - 1;
  switch (event.logicalKey) {
    case LogicalKeyboardKey.arrowRight
        when index % columns == columns - 1 || index == last:
      if (index < last) primary?.nextFocus();
      return KeyEventResult.handled;
    case LogicalKeyboardKey.arrowLeft when index % columns == 0 && index > 0:
      primary?.previousFocus();
      return KeyEventResult.handled;
    default:
      return KeyEventResult.ignored;
  }
}

class DramaSliverGrid extends StatelessWidget {
  const DramaSliverGrid({
    super.key,
    required this.width,
    required this.items,
    required this.onOpen,
    this.onMore,
    this.rankOf,
    this.autofocus = false,
    this.store,
  });
  final LocalStore? store;
  final double width;
  final List<Drama> items;
  final ValueChanged<Drama> onOpen;

  final ValueChanged<(Drama, Offset)>? onMore;
  final int? Function(Drama drama)? rankOf;
  final bool autofocus;

  @override
  Widget build(BuildContext context) {
    final (columns, spacing, runSpacing) = _gridLayout(context, width);
    return SliverGrid.builder(
      gridDelegate: _gridDelegate(
        context,
        columns: columns,
        spacing: spacing,
        runSpacing: runSpacing,
        width: width,
      ),
      itemCount: items.length,
      itemBuilder: (context, index) {
        final drama = items[index];
        return Focus(
          key: ValueKey(drama.id),
          canRequestFocus: false,
          skipTraversal: true,
          onKeyEvent: (_, event) =>
              wrapGridRow(index, columns, items.length, event),
          child: FavoriteBuilder(
            store: store,
            id: drama.id,
            builder: (context, followed) => WatchedBuilder(
              store: store,
              id: drama.id,
              builder: (context, watched) => DramaTile(
                drama: drama,
                followed: followed,
                watched: watched,
                rank: rankOf?.call(drama),
                autofocus: autofocus && index == 0,
                onTap: () => onOpen(drama),
                onMore: onMore == null
                    ? null
                    : (point) => onMore!((drama, point)),
              ),
            ),
          ),
        );
      },
    );
  }
}

/// 首屏占位与真实网格共用列数、海报比例和字体高度；动画由加载区域共享。
class DramaSkeletonGrid extends StatelessWidget {
  const DramaSkeletonGrid({
    super.key,
    required this.width,
    this.showLabel = true,
    this.opacity = kAlwaysCompleteAnimation,
  });

  final double width;
  final bool showLabel;
  final Animation<double> opacity;

  @override
  Widget build(BuildContext context) {
    final (columns, spacing, runSpacing) = _gridLayout(context, width);
    final colors = Theme.of(context).colorScheme;
    final scaler = MediaQuery.textScalerOf(context);
    final title = DramaTile.titleStyle(context);
    final subtitle = DramaTile.subtitleStyle(context);
    final titleHeight = scaler.scale(title.fontSize!) * title.height!;
    final subtitleHeight = scaler.scale(subtitle.fontSize!) * subtitle.height!;
    Widget bar(double fraction, double height) => Align(
      alignment: AlignmentDirectional.centerStart,
      child: FractionallySizedBox(
        widthFactor: fraction,
        child: Container(
          height: height,
          alignment: AlignmentDirectional.centerStart,
          child: FractionallySizedBox(
            heightFactor: .55,
            child: DecoratedBox(
              decoration: BoxDecoration(
                color: colors.surfaceContainerHighest,
                borderRadius: BorderRadius.circular(4),
              ),
              child: const SizedBox.expand(),
            ),
          ),
        ),
      ),
    );
    return SliverMainAxisGroup(
      slivers: [
        if (showLabel)
          SliverToBoxAdapter(
            child: Padding(
              padding: const EdgeInsets.only(bottom: 12),
              child: Semantics(
                liveRegion: true,
                child: Text(
                  '正在加载',
                  style: Theme.of(context).textTheme.bodySmall,
                ),
              ),
            ),
          ),
        SliverGrid.builder(
          gridDelegate: _gridDelegate(
            context,
            columns: columns,
            spacing: spacing,
            runSpacing: runSpacing,
            width: width,
          ),
          itemCount: columns * 3,
          itemBuilder: (context, index) => ExcludeSemantics(
            child: FadeTransition(
              opacity: opacity,
              child: Column(
                crossAxisAlignment: CrossAxisAlignment.stretch,
                children: [
                  AspectRatio(
                    aspectRatio: 2 / 3,
                    child: DecoratedBox(
                      decoration: BoxDecoration(
                        color: colors.surfaceContainerHighest,
                        borderRadius: BorderRadius.circular(12),
                      ),
                    ),
                  ),
                  const SizedBox(height: 9),
                  bar(.88, titleHeight),
                  bar(.6, titleHeight),
                  const SizedBox(height: 4),
                  bar(.42, subtitleHeight),
                ],
              ),
            ),
          ),
        ),
      ],
    );
  }
}

class AutoLoadMore extends StatefulWidget {
  const AutoLoadMore({
    super.key,
    required this.feed,
    required this.child,
    this.enabled = true,
  });
  final bool enabled;
  final DramaFeed feed;
  final Widget child;

  @override
  State<AutoLoadMore> createState() => _AutoLoadMoreState();
}

class _AutoLoadMoreState extends State<AutoLoadMore> {
  BuildContext? _scrollable;

  /// 是否已经排了一个帧末的加载回调，避免滚动期间重复排队。
  bool _queued = false;

  @override
  void initState() {
    super.initState();
    widget.feed.addListener(_feedChanged);
  }

  @override
  void didUpdateWidget(covariant AutoLoadMore oldWidget) {
    super.didUpdateWidget(oldWidget);
    if (oldWidget.feed != widget.feed) {
      oldWidget.feed.removeListener(_feedChanged);
      widget.feed.addListener(_feedChanged);
    }
    if (!oldWidget.enabled && widget.enabled) _feedChanged();
  }

  @override
  void dispose() {
    widget.feed.removeListener(_feedChanged);
    super.dispose();
  }

  void _feedChanged() {
    if (!widget.enabled || !widget.feed.canLoadMore) return;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      final scrollable = _scrollable;
      if (!mounted || scrollable == null || !scrollable.mounted) return;
      final state = scrollable.findAncestorStateOfType<ScrollableState>();
      if (state?.position case final position?
          when position.hasContentDimensions) {
        _check(position, 0, scrollable);
      }
    });
    WidgetsBinding.instance.ensureVisualUpdate();
  }

  bool _check(ScrollMetrics metrics, int depth, BuildContext? context) {
    if (depth != 0 || metrics.axis != Axis.vertical) return false;
    _scrollable = context;
    final feed = widget.feed;
    // 触底判定每一帧都会被滚动通知调到：同一时刻只排一个帧末回调，
    // 否则滚动期间会不停堆积（`loadMore` 自身另有并发保护）。
    if (!widget.enabled ||
        _queued ||
        !feed.canLoadMore ||
        metrics.extentAfter >= 600) {
      return false;
    }
    _queued = true;
    WidgetsBinding.instance.addPostFrameCallback((_) {
      _queued = false;
      // 切分类保留纵向子树；已停用页的排队回调也不能继续请求。
      if (!mounted || !widget.enabled || !identical(feed, widget.feed)) return;
      feed.loadMore();
    });
    // 激活检查可能就在帧末执行，显式约下一帧，不能等用户再滚一下。
    WidgetsBinding.instance.ensureVisualUpdate();
    return false;
  }

  @override
  Widget build(BuildContext context) =>
      NotificationListener<ScrollMetricsNotification>(
        onNotification: (notification) => _check(
          notification.metrics,
          notification.depth,
          notification.context,
        ),
        child: NotificationListener<ScrollUpdateNotification>(
          onNotification: (notification) => _check(
            notification.metrics,
            notification.depth,
            notification.context,
          ),
          child: widget.child,
        ),
      );
}

class FeedFooter extends StatelessWidget {
  const FeedFooter({super.key, required this.feed, this.store, this.source});
  final DramaFeed feed;
  final LocalStore? store;
  final SourceSite? source;

  @override
  Widget build(BuildContext context) {
    final theme = Theme.of(context);
    final caption = theme.textTheme.bodySmall?.copyWith(
      color: theme.colorScheme.onSurfaceVariant,
    );
    if (feed.failure case final failure?) {
      return FailureRecovery(
        failure: failure,
        onRetry: feed.retry,
        onRecovered: () => feed.reload(force: true),
        store: store,
        source: source,
      );
    }
    return SizedBox(
      height: 72,
      child: Center(
        child: feed.loadingMore
            ? const SizedBox.square(
                dimension: 24,
                child: CircularProgressIndicator(strokeWidth: 3),
              )
            : feed.loading
            ? const Text('正在更新')
            : feed.hasMore
            ? null
            : Text('已经到底了', style: caption),
      ),
    );
  }
}
