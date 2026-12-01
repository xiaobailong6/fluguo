import 'dart:async';

import 'package:flutter/widgets.dart';

import 'core_bridge.dart';
import 'download_overview.dart';
import 'media_pipeline.dart';
import 'models.dart';

Future<DownloadJob> cacheOfflineDanmaku(
  AppRepository repository,
  DownloadJob job, {
  required MediaExecutor executor,
  required void Function() checkCurrent,
  bool automatic = false,
}) async {
  checkCurrent();
  final plan = await repository.localPlayback(job.drama, job.episode);
  checkCurrent();
  if (plan == null || !plan.local) throw AppFailure('本地视频不可用');
  late MediaProbe probe;
  try {
    probe = await executor.probe(plan.url);
  } finally {
    if (executor case MediaExitAware aware) await aware.waitForIdle();
  }
  checkCurrent();
  final duration = probe.duration;
  if (!duration.isFinite || duration <= 0 || duration > 86400) {
    throw AppFailure('无法读取视频时长，弹幕缓存已停止');
  }
  return repository.cacheDownloadDanmaku(
    job,
    (duration * 1000).round(),
    automatic: automatic,
  );
}

/// 仅跟踪当前下载队列中新完成的分集，不追溯缓存整个历史库。
/// 缓存串行运行，失败保留视频并留给下载页手动重试。
class DownloadDanmakuCache {
  DownloadDanmakuCache(
    this.repository,
    this.downloads, {
    MediaExecutor? executor,
  }) : executor = executor ?? FFmpegExecutor() {
    _epoch = downloads.store.profileEpoch;
    downloads.ui.structure.addListener(_sync);
    downloads.store.addListener(_sync);
    try {
      _lifecycle = AppLifecycleListener(onPause: _pause, onResume: _resume);
    } catch (_) {
      // 纯逻辑测试可以没有 WidgetsBinding。
    }
    _sync();
  }

  final AppRepository repository;
  final DownloadOverview downloads;
  final MediaExecutor executor;
  AppLifecycleListener? _lifecycle;
  late int _epoch;
  final _pending = <String, int>{};
  DownloadJob? _current;
  bool _closed = false, _paused = false, _cancelled = false;

  bool get _allowed =>
      !_closed &&
      downloads.available &&
      repository.supportsOfflineDanmaku &&
      downloads.store.downloadPreferences.danmaku &&
      !(downloads.store.autoExport && downloads.store.deleteAfterAutoExport);

  void _sync() {
    if (_closed) return;
    if (_epoch != downloads.store.profileEpoch || !_allowed) {
      _pending.clear();
      _cancel();
      _epoch = downloads.store.profileEpoch;
      return;
    }
    final current = _current;
    if (current != null) {
      final latest = downloads.jobById(current.id);
      if (latest == null ||
          !latest.sameFileVersion(current) ||
          !latest.completed ||
          !downloads.store.allowsSource(current.drama.source)) {
        _cancel();
      }
    }
    _pending.removeWhere((id, created) {
      final job = downloads.jobById(id);
      return job == null ||
          job.created != created ||
          job.danmakuCached ||
          !downloads.store.allowsSource(job.drama.source);
    });
    for (final job in downloads.structureJobs) {
      if (job.drama.source == 'hongguo' &&
          (job.active || job.converting) &&
          downloads.store.allowsSource(job.drama.source)) {
        _pending[job.id] = job.created;
      }
    }
    if (_current != null || _paused) return;
    for (final id in _pending.keys.toList()) {
      final job = downloads.jobById(id);
      if (job == null || !job.completed) continue;
      _pending.remove(id);
      unawaited(_cache(job));
      return;
    }
  }

  Future<void> _cache(DownloadJob job) async {
    _current = job;
    _cancelled = false;
    final epoch = _epoch;
    void check() {
      final latest = downloads.jobById(job.id);
      if (!_allowed ||
          _paused ||
          _cancelled ||
          epoch != downloads.store.profileEpoch ||
          !downloads.store.allowsSource(job.drama.source) ||
          latest == null ||
          !latest.completed ||
          !latest.sameFileVersion(job)) {
        throw AppFailure('弹幕缓存已取消');
      }
    }

    try {
      await cacheOfflineDanmaku(
        repository,
        job,
        executor: executor,
        checkCurrent: check,
        automatic: true,
      );
    } catch (_) {
      // 缓存是可选附属数据；不改变视频下载成功状态，不自动循环重试。
    } finally {
      _current = null;
      if (!_closed) {
        await downloads.refresh();
        _sync();
      }
    }
  }

  void _cancel() {
    if (_current == null || _cancelled) return;
    _cancelled = true;
    unawaited(repository.cancelDownloadDanmaku(automatic: true));
    unawaited(executor.cancel());
  }

  void _pause() {
    _paused = true;
    if (_current case final job?) _pending[job.id] = job.created;
    _cancel();
  }

  void _resume() {
    _paused = false;
    _sync();
  }

  void dispose() {
    _closed = true;
    downloads.ui.structure.removeListener(_sync);
    downloads.store.removeListener(_sync);
    _lifecycle?.dispose();
    _cancel();
  }
}
