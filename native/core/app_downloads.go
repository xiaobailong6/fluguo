package core

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"sync"
	"time"
)

var errNativeLocalFile = errors.New("本地文件缺失或不完整，请重新下载或选择在线播放")

type nativeDownloadEpisode struct {
	Chapter Chapter `json:"chapter"`
	Index   int     `json:"index"`
}

type nativeDownloadJob struct {
	ID              string      `json:"id"`
	Drama           nativeDrama `json:"drama"`
	Chapter         Chapter     `json:"chapter"`
	Index           int         `json:"index"`
	Quality         int         `json:"quality"`
	ActualQuality   int         `json:"actualQuality"`
	State           string      `json:"state"`
	Archived        bool        `json:"archived,omitempty"`
	Folder          string      `json:"folder,omitempty"`
	Bytes           int64       `json:"bytes"`
	Total           int64       `json:"total"`
	Progress        float64     `json:"progress"`
	Error           string      `json:"error,omitempty"`
	Created         int64       `json:"created"`
	Revision        int64       `json:"revision,omitempty"`
	DanmakuCached   bool        `json:"danmakuCached,omitempty"`
	DanmakuCount    int         `json:"danmakuCount,omitempty"`
	DanmakuDuration int64       `json:"danmakuDuration,omitempty"`
}

type nativeDownloadRecord struct {
	nativeDownloadJob
	File              string `json:"file,omitempty"`
	Key               string `json:"key,omitempty"`
	Output            string `json:"output,omitempty"`
	ConversionPending bool   `json:"conversionPending,omitempty"`
	ConversionSHA256  string `json:"conversionSHA256,omitempty"`
	ConversionSize    int64  `json:"conversionSize,omitempty"`

	NormalizationPending bool   `json:"normalizationPending,omitempty"`
	NormalizationSHA256  string `json:"normalizationSHA256,omitempty"`
	NormalizationSize    int64  `json:"normalizationSize,omitempty"`
}

type nativeDownloadResult struct {
	file    string
	key     string
	quality int
}

type nativeDownloads struct {
	mu            sync.Mutex
	root          string
	engine        *nativeEngine
	jobs          map[string]*nativeDownloadRecord
	active        map[string]context.CancelFunc
	danmakuActive map[string]context.CancelFunc
	converting    map[string]bool
	closed        bool
	moving        bool
	loadErr       error
	workers       sync.WaitGroup
	lastSaved     time.Time
	concurrency   int
	bySource      bool
	resolve       func(context.Context, nativeDownloadJob) (providerMedia, error)
	renameFile    func(string, string) error // nil 使用 os.Rename；实例级故障注入避免并行测试互相影响。
	writeIndex    func(string, []byte) error // nil 使用 nativeDownloadWrite；实例级注入统计索引提交并模拟失败。
	// 普通进度只有一个后台写入者和一个合并标记；事务以代次废弃旧暂存索引。
	lastAttempt         time.Time
	indexEpoch          uint64
	checkpointPending   bool
	checkpointRunning   bool
	checkpoints         sync.WaitGroup
	snapshotData        json.RawMessage
	snapshotFingerprint string
	snapshotEpoch       uint64
	delta               nativeDownloadDelta
	processing          map[string]bool // Go 收尾/恢复占用；与外部转换进程占用分开。
	hashFile            func(string) (string, int64, error)
	copyTree            func(context.Context, string, string) error
	removeTree          func(string) error
}

func nativeDownloadID(drama string, episode int) string {
	hash := sha256.Sum256([]byte(drama + "\x00" + strconv.Itoa(episode)))
	return hex.EncodeToString(hash[:16])
}

func (manager *nativeDownloads) unarchivedCountLocked() int {
	count := 0
	for _, job := range manager.jobs {
		if !job.Archived {
			count++
		}
	}
	return count
}

func newNativeDownloads(engine *nativeEngine) *nativeDownloads {
	manager := &nativeDownloads{root: nativeDownloadLocation(engine.directory, engine.defaultDownloads), engine: engine,
		jobs: map[string]*nativeDownloadRecord{}, active: map[string]context.CancelFunc{}, converting: map[string]bool{}}
	settings := engine.resourceSettings()
	manager.concurrency, manager.bySource = settings.DownloadConcurrency, settings.DownloadBySource
	manager.resolve = func(ctx context.Context, job nativeDownloadJob) (providerMedia, error) {
		return engine.downloader.resolveProviderMedia(ctx, Task{
			DramaID: job.Drama.ID, DramaTitle: job.Drama.Title, Chapter: job.Chapter, Index: job.Index})
	}
	manager.loadErr = manager.load()
	return manager
}

func (manager *nativeDownloads) load() error {
	defer manager.invalidateSnapshotLocked()
	if err := os.MkdirAll(manager.root, 0700); err != nil {
		return errors.New("无法创建下载目录，请检查存储空间和权限")
	}
	path := filepath.Join(manager.root, "index.json")
	info, err := os.Stat(path)
	if os.IsNotExist(err) {
		return nil
	}
	if err != nil || !info.Mode().IsRegular() || info.Size() > 32<<20 {
		return errors.New("无法读取下载记录，原文件已保留")
	}
	data, err := os.ReadFile(path)
	var records []*nativeDownloadRecord
	if err != nil || json.Unmarshal(data, &records) != nil || records == nil {
		return errors.New("下载记录无法解析，原文件已保留")
	}
	seen := map[string]bool{}
	for _, record := range records {
		if record == nil || record.Index < 1 || record.ID != nativeDownloadID(record.Drama.ID, record.Index) || seen[record.ID] {
			return errors.New("下载记录条目无效，原索引和文件已保留")
		}
		seen[record.ID] = true
		if record.Folder != "" && record.Folder != record.Drama.Source+"/"+record.ID {
			return errors.New("下载目录记录无效，原文件已保留")
		}
		if record.File != "" && record.File != "media.mp4" && record.File != "index.m3u8" {
			return errors.New("下载记录文件信息无效，原索引和文件已保留")
		}
		if record.Output != "" && !nativeDownloadOutputValid(record.nativeDownloadJob, record.Output) {
			return errors.New("下载记录文件信息无效，原索引和文件已保留")
		}
		if record.ConversionPending && (record.Output == "" || record.File == "") {
			return errors.New("下载转换记录无效，原索引和文件已保留")
		}
		if record.NormalizationPending && (record.Output == "" || record.State != "completed" && record.State != "removing") {
			return errors.New("下载标准化记录无效，原索引和文件已保留")
		}
		switch record.State {
		case "removing", "downloading", "queued", "paused", "failed", "completed", "converting":
		default:
			return errors.New("下载记录状态无效，原索引和文件已保留")
		}
	}
	for _, record := range records {
		record.Drama = migrateNativeDrama(record.Drama)
		if !nativeDownloadAvailable(record.nativeDownloadJob) {
			manager.jobs[record.ID] = record
			continue
		}
		switch record.State {
		case "downloading", "queued":
			record.State = "paused"
			record.Error = "上次下载已暂停，点击继续"
		case "removing", "paused", "failed", "completed", "converting":
		default:
			continue
		}
		manager.jobs[record.ID] = record
	}
	// 全部条目装入后再恢复，避免补写索引时丢失尚未加载的任务。
	for _, record := range manager.jobs {
		if nativeDownloadAvailable(record.nativeDownloadJob) {
			if err := manager.recoverNormalizationLocked(record); err != nil {
				record.Error = "标准化结果尚未提交，请稍后重试"
				continue
			}
			if err := manager.recoverConversionLocked(record); err != nil {
				// 记录本身已通过校验并装入。单项补交失败只影响这一集，
				// 升级成 loadErr 会让整个下载列表不可用，连删文件腾空间都做不到。
				record.Error = "转换结果尚未提交，请稍后重试"
			}
		}
	}
	// 删除恢复不能因单个文件占用而锁死整个队列，也不能丢掉尚未加载的条目。
	removed := map[string]*nativeDownloadRecord{}
	changed := false
	for id, record := range manager.jobs {
		if record.State != "removing" || !nativeDownloadAvailable(record.nativeDownloadJob) {
			continue
		}
		if err := manager.removeNormalizedDownloadFiles(*record); err != nil {
			message := "文件正在使用或无法删除，请退出播放后重试"
			changed = changed || record.Error != message
			record.Error = message
			continue
		}
		removed[id] = record
		delete(manager.jobs, id)
		changed = true
	}
	if changed {
		if err := manager.saveLocked(); err != nil {
			// 磁盘仍有 removing 记录；文件不复原，内存也保留明确的重试入口。
			for id, record := range removed {
				record.Error = "文件已删除，记录尚未清理，请重试"
				manager.jobs[id] = record
			}
		}
	}
	return nil
}

func nativeDownloadWrite(path string, data []byte) error {
	file, err := os.CreateTemp(filepath.Dir(path), ".download-write-")
	if err != nil {
		return err
	}
	temporary := file.Name()
	defer os.Remove(temporary)
	if err = file.Chmod(0600); err == nil {
		_, err = file.Write(data)
	}
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	return os.Rename(temporary, path)
}

func (manager *nativeDownloads) saveLocked() error {
	manager.invalidateSnapshotLocked()
	manager.indexEpoch++
	manager.checkpointPending = false
	manager.lastAttempt = time.Now()
	if manager.loadErr != nil {
		return manager.loadErr
	}
	data, err := nativeEncodeDownloadIndex(manager.recordsLocked())
	if err != nil {
		return err
	}
	write := manager.indexWriterLocked()
	if err = write(filepath.Join(manager.root, "index.json"), data); err != nil {
		return errors.New("保存下载记录失败，请检查剩余存储空间")
	}
	manager.lastSaved = time.Now()
	return nil
}

func (manager *nativeDownloads) snapshot() ([]nativeDownloadJob, error) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.loadErr != nil {
		return nil, manager.loadErr
	}
	return manager.snapshotJobsLocked(), nil
}

// snapshotSince 只返回摘要与本次快照的指纹；调用方带回上次指纹时可省掉
// 整包任务列表的传输与解析，下载页在高频轮询下不再反复重建。
func (manager *nativeDownloads) snapshotSince(since string) (map[string]any, error) {
	manager.mu.Lock()
	if manager.loadErr != nil {
		err := manager.loadErr
		manager.mu.Unlock()
		return nil, err
	}
	data, fingerprint := manager.snapshotData, manager.snapshotFingerprint
	if data == nil {
		epoch := manager.snapshotEpoch
		jobs := make([]nativeDownloadJob, 0, len(manager.jobs))
		for _, record := range manager.jobs {
			if nativeDownloadAvailable(record.nativeDownloadJob) {
				jobs = append(jobs, cloneDownloadJob(record.nativeDownloadJob))
			}
		}
		manager.mu.Unlock()
		sortDownloadJobs(jobs)
		encoded, err := json.Marshal(jobs)
		if err != nil {
			return nil, err
		}
		data = encoded
		sum := sha256.Sum256(data)
		fingerprint = hex.EncodeToString(sum[:8])
		manager.mu.Lock()
		if manager.snapshotEpoch == epoch {
			manager.snapshotData, manager.snapshotFingerprint = data, fingerprint
		}
	}
	manager.mu.Unlock()
	if since == fingerprint {
		return map[string]any{"fingerprint": fingerprint}, nil
	}
	return map[string]any{"jobs": data, "fingerprint": fingerprint}, nil
}

func (manager *nativeDownloads) enqueue(input nativeInput) (int, error) {
	return manager.enqueueContext(context.Background(), input)
}

func (manager *nativeDownloads) enqueueContext(ctx context.Context, input nativeInput) (int, error) {
	if !nativeDramaAvailable(input.Drama) {
		return 0, errNativeBuildSource
	}
	if _, _, valid := splitProviderDramaID(input.Drama.ID); !valid {
		return 0, errors.New("剧集信息无效")
	}
	if len(input.Entries) == 0 || len(input.Entries) > 500 {
		return 0, errors.New("请选择 1 至 500 集加入下载")
	}
	for _, entry := range input.Entries {
		if !nativeChapterAvailable(input.Drama, entry.Chapter) {
			return 0, errNativeBuildSource
		}
		if entry.Index < 1 || entry.Index > 100000 {
			return 0, errors.New("下载集数无效")
		}
	}
	manager.mu.Lock()
	defer manager.mu.Unlock()
	defer manager.invalidateSnapshotLocked()
	if manager.closed || manager.moving {
		return 0, errors.New("下载目录正在迁移或队列已关闭，请稍后重试")
	}
	if manager.loadErr != nil {
		return 0, manager.loadErr
	}
	added := []string{}
	previous := map[string]nativeDownloadRecord{}
	repaired := 0
	tasks := manager.unarchivedCountLocked()
	rollback := func() {
		for id, old := range previous {
			*manager.jobs[id] = old
		}
		for _, id := range added {
			delete(manager.jobs, id)
		}
	}
	for _, entry := range input.Entries {
		if err := ctx.Err(); err != nil {
			rollback()
			return 0, err
		}
		id := nativeDownloadID(input.Drama.ID, entry.Index)
		if existing := manager.jobs[id]; existing != nil {
			if manager.processing[id] {
				rollback()
				return 0, errors.New("该集正在处理，请稍后重试")
			}
			if input.Force {
				if _, changed := previous[id]; !changed {
					previous[id] = *existing
				}
				existing.Drama = mergeNativeDrama(existing.Drama, input.Drama)
			}
			if input.Force && (existing.State == "failed" || existing.State == "completed" && !manager.localFilesValid(*existing)) {
				if existing.Archived {
					if tasks >= 5000 {
						rollback()
						return 0, errors.New("下载任务已满，请先清理已完成任务")
					}
					tasks++
				}
				repaired++
				existing.Chapter, existing.Quality = entry.Chapter, input.Quality
				existing.State, existing.Error, existing.Archived = "queued", "", false
			}
			continue
		}
		if tasks >= 5000 {
			rollback()
			return 0, errors.New("下载记录已满，请清理不再需要的任务")
		}
		manager.jobs[id] = &nativeDownloadRecord{nativeDownloadJob: nativeDownloadJob{
			ID: id, Drama: input.Drama, Chapter: entry.Chapter, Index: entry.Index,
			Quality: input.Quality, State: "queued", Created: time.Now().UnixMilli()}}
		if manager.bySource {
			manager.jobs[id].Folder = input.Drama.Source + "/" + id
		}
		added = append(added, id)
		tasks++
	}
	if err := manager.saveLocked(); err != nil {
		rollback()
		return 0, err
	}
	manager.scheduleLocked()
	return len(added) + repaired, nil
}

type nativeDownloadIdentity struct {
	Created  int64 `json:"created"`
	Revision int64 `json:"revision"`
}

func (manager *nativeDownloads) control(id, action string) error {
	return manager.controlExpected(id, action, nil)
}

func (manager *nativeDownloads) controlExpected(id, action string, expected *nativeDownloadIdentity) error {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.loadErr != nil {
		return manager.loadErr
	}
	if manager.closed || manager.moving {
		return errors.New("下载目录正在迁移或队列已关闭，请稍后重试")
	}
	if expected != nil {
		job := manager.jobs[id]
		if job == nil {
			return nil // 已被删除，无需再次清理。
		}
		if job.Created != expected.Created || job.Revision != expected.Revision || job.State != "completed" {
			return errors.New("分集已变化，已保留当前下载，请刷新后重试")
		}
	}
	previous := map[string]nativeDownloadRecord{}
	cancelIDs := []string{}
	remember := func(job *nativeDownloadRecord) { previous[job.ID] = *job }
	switch action {
	case "pauseAll", "resumeAll", "pauseSource":
		for _, job := range manager.jobs {
			if manager.processing[job.ID] || !nativeDownloadAvailable(job.nativeDownloadJob) || action == "pauseSource" && job.Drama.Source != id {
				continue
			}
			if action != "resumeAll" && (job.State == "queued" || job.State == "downloading") {
				remember(job)
				job.State = "paused"
				cancelIDs = append(cancelIDs, job.ID)
			}
			if action == "resumeAll" && (job.State == "paused" || job.State == "failed") {
				remember(job)
				job.State, job.Error, job.Archived = manager.resumeState(*job), "", false
			}
		}
	case "pause", "resume", "remove", "archive", "restore":
		job := manager.jobs[id]
		if job == nil {
			return errors.New("下载任务不存在，请刷新列表")
		}
		if !nativeDownloadAvailable(job.nativeDownloadJob) {
			return errNativeBuildSource
		}
		if manager.processing[id] && action != "remove" {
			return errors.New("该集正在处理，请稍后重试")
		}
		remember(job)
		switch action {
		case "archive", "restore":
			if job.State != "completed" {
				return errors.New("只能清理已完成的下载任务，未完成的分集请先暂停或取消")
			}
			if action == "restore" && job.Archived && manager.unarchivedCountLocked() >= 5000 {
				return errors.New("下载任务已满，请先清理其他已完成任务；视频仍保留")
			}
			job.Archived = action == "archive"
		case "pause":
			if job.State == "queued" || job.State == "downloading" {
				job.State = "paused"
				cancelIDs = append(cancelIDs, id)
			}
		case "resume":
			if job.State == "paused" || job.State == "failed" {
				job.State, job.Error, job.Archived = manager.resumeState(*job), "", false
			}
		case "remove":
			job.State, job.Error = "removing", ""
			cancelIDs = append(cancelIDs, id)
		}
	default:
		return errors.New("不支持的下载操作")
	}
	if err := manager.saveLocked(); err != nil {
		for key, value := range previous {
			*manager.jobs[key] = value
		}
		return err
	}
	for _, key := range cancelIDs {
		if cancel := manager.danmakuActive[key]; cancel != nil {
			cancel()
		}
		if cancel := manager.active[key]; cancel != nil {
			cancel()
		}
	}
	if action == "remove" && manager.active[id] == nil && !manager.converting[id] {
		job := manager.jobs[id]
		if err := manager.removeNormalizedDownloadFiles(*job); err != nil {
			job.Error = "文件正在使用或无法删除，请退出播放后重试"
			_ = manager.saveLocked()
			return errors.New(job.Error)
		}
		delete(manager.jobs, id)
		if err := manager.saveLocked(); err != nil {
			job.Error = "文件已删除，记录尚未清理，请重试"
			manager.jobs[id] = job
			return err
		}
	}
	manager.scheduleLocked()
	return nil
}

func (manager *nativeDownloads) scheduleLocked() {
	if manager.closed || manager.moving {
		return
	}
	// 扫描排序一次填满空槽；保留每个 worker 启动前的原独立耐久提交语义。
	if len(manager.active) >= max(1, manager.concurrency) {
		return
	}
	queue := make([]*nativeDownloadRecord, 0)
	for _, candidate := range manager.jobs {
		if candidate.State == "queued" && manager.active[candidate.ID] == nil && !manager.converting[candidate.ID] && nativeDownloadAvailable(candidate.nativeDownloadJob) {
			queue = append(queue, candidate)
		}
	}
	sort.Slice(queue, func(i, j int) bool {
		if queue[i].Created == queue[j].Created {
			return queue[i].Index < queue[j].Index
		}
		return queue[i].Created < queue[j].Created
	})
	for _, next := range queue {
		if len(manager.active) >= max(1, manager.concurrency) {
			break
		}
		ctx, cancel := context.WithCancel(context.Background())
		next.State, next.Error = "downloading", ""
		manager.active[next.ID] = cancel
		if err := manager.saveLocked(); err != nil {
			next.State, next.Error = "failed", err.Error()
			delete(manager.active, next.ID)
			cancel()
			return
		}
		copy := next.nativeDownloadJob
		manager.workers.Add(1)
		go manager.run(ctx, copy)
	}
}

func (manager *nativeDownloads) progress(id string, downloaded, total int64, progress float64) {
	manager.mu.Lock()
	defer manager.mu.Unlock()
	job := manager.jobs[id]
	if job == nil || job.State != "downloading" {
		return
	}
	progress = max(0, min(progress, 1))
	if job.Bytes != downloaded || job.Total != total || job.Progress != progress {
		job.Bytes, job.Total, job.Progress = downloaded, total, progress
		manager.invalidateJobSnapshotLocked(id)
	}
	manager.requestCheckpointLocked()
}

func (manager *nativeDownloads) run(ctx context.Context, job nativeDownloadJob) {
	defer manager.workers.Done()
	result, err := manager.transfer(ctx, job)
	interrupted := ctx.Err() != nil
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if cancel := manager.active[job.ID]; cancel != nil {
		cancel()
	}
	delete(manager.active, job.ID)
	record := manager.jobs[job.ID]
	if record == nil {
		return
	}
	removing := record.State == "removing"
	switch {
	case record.State == "removing":
		if removeErr := manager.removeNormalizedDownloadFiles(*record); removeErr == nil {
			delete(manager.jobs, job.ID)
		} else {
			record.Error = "文件无法删除，请稍后重试"
		}
	case err == nil:
		record.State, record.Progress = "converting", 1
		record.File, record.Key, record.ActualQuality = result.file, result.key, result.quality
		// 新一轮下载不能沿用上一次转换的提交身份。
		record.clearConversionPending()
		record.Revision++
		record.Error = ""
	case record.State == "downloading":
		record.State = "failed"
		if interrupted {
			record.Error = "下载已中断，点击重试可继续"
		} else {
			record.Error = publicError(err).Error()
		}
	}
	if saveErr := manager.saveLocked(); saveErr != nil {
		if removing {
			if manager.jobs[job.ID] == nil {
				record.Error = "文件已删除，记录尚未清理，请重试"
				manager.jobs[job.ID] = record
			}
		} else {
			record.State, record.Error = "failed", saveErr.Error()
		}
	}
	manager.scheduleLocked()
}

func (manager *nativeDownloads) transfer(ctx context.Context, job nativeDownloadJob) (nativeDownloadResult, error) {
	ctx = withProxySource(ctx, firstNonEmpty(sourceFromDramaID(job.Drama.ID), job.Drama.Source))
	media, err := manager.resolve(ctx, job)
	if err != nil {
		return nativeDownloadResult{}, err
	}
	choices := nativePlaybackChoices(media, job.Quality).media
	if len(choices) == 0 {
		return nativeDownloadResult{}, errors.New("该集没有可用的下载地址")
	}
	var result nativeDownloadResult
	for _, option := range choices[:min(3, len(choices))] {
		if err = ctx.Err(); err != nil {
			break
		}
		result, err = manager.transferMedia(ctx, job, option)
		if err == nil {
			return result, nil
		}
	}
	return nativeDownloadResult{}, err
}

func (manager *nativeDownloads) localPlan(drama string, index int) (nativePlan, bool, error) {
	if !nativeDramaAvailable(nativeDrama{ID: drama}) {
		return nativePlan{}, false, errNativeBuildSource
	}
	manager.mu.Lock()
	defer manager.mu.Unlock()
	if manager.moving {
		return nativePlan{}, true, errors.New("下载目录正在迁移，请稍后播放本地视频")
	}
	record := manager.jobs[nativeDownloadID(drama, index)]
	if record == nil {
		return nativePlan{}, false, nil
	}
	if !nativeDownloadAvailable(record.nativeDownloadJob) {
		return nativePlan{}, false, errNativeBuildSource
	}
	if record.State != "completed" {
		if (record.File != "" || record.Output != "") && record.State != "converting" {
			return nativePlan{}, true, errNativeLocalFile
		}
		return nativePlan{}, false, nil
	}
	path := filepath.Join(manager.jobDirectory(record.nativeDownloadJob), record.File)
	if record.Output != "" {
		path = manager.outputFile(record.Output)
	}
	if manager.processing[record.ID] {
		return nativePlan{}, true, errors.New("该集正在处理，请稍后播放本地视频")
	}
	if !manager.localFilesValid(*record) {
		record.State, record.Error = "failed", "本地文件缺失，请重新下载"
		record.Archived = false
		_ = manager.saveLocked()
		return nativePlan{}, true, errNativeLocalFile
	}
	return nativePlan{URL: path, Key: record.Key, Local: true, Quality: record.ActualQuality,
		Qualities: []int{}, Headers: map[string]string{}, RouteCount: 1}, true, nil
}

func (manager *nativeDownloads) close() {
	manager.mu.Lock()
	manager.closed = true
	for _, cancel := range manager.danmakuActive {
		cancel()
	}
	for id, cancel := range manager.active {
		if job := manager.jobs[id]; job != nil && job.State == "downloading" {
			job.State = "paused"
		}
		cancel()
	}
	_ = manager.saveLocked()
	manager.mu.Unlock()
	manager.workers.Wait()
	manager.checkpoints.Wait()
}

func nativeDownloadError(status int) error {
	return fmt.Errorf("媒体服务器返回 HTTP %d，请稍后重试", status)
}
