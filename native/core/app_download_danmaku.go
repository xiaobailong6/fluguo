package core

import (
	"context"
	"crypto/rand"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"time"
)

const offlineDanmakuLimit = 8 << 20
const offlineDanmakuPages = 240

type offlineDanmaku struct {
	Version  int                  `json:"version"`
	Created  int64                `json:"created"`
	Video    string               `json:"video"`
	Duration int64                `json:"duration"`
	Items    []hongguoDanmakuItem `json:"items"`
}

func (manager *nativeDownloads) danmakuFile(job nativeDownloadJob) string {
	return filepath.Join(manager.root, "danmaku", fmt.Sprintf("%s-%d.json", job.ID, job.Created))
}

// 网络、序列化及文件写入均在下载锁外。workers 租约让迁移等待暂存文件收尾；
// 删除/重下/规范化后必须重新核对任务身份，旧请求不能补写缓存。
func (manager *nativeDownloads) cacheDanmaku(ctx context.Context, input nativeInput) (nativeDownloadJob, error) {
	if input.DurationMS <= 0 || input.DurationMS > danmakuMaxDurationMS || input.DownloadIdentity == nil {
		return nativeDownloadJob{}, errors.New("弹幕缓存时长或下载身份无效")
	}
	manager.mu.Lock()
	record := manager.jobs[input.JobID]
	if manager.loadErr != nil || manager.closed || manager.moving || record == nil || record.State != "completed" || manager.processing[input.JobID] || manager.converting[input.JobID] {
		manager.mu.Unlock()
		return nativeDownloadJob{}, errors.New("分集未完成或正在处理，请稍后重试")
	}
	if !nativeDownloadAvailable(record.nativeDownloadJob) {
		manager.mu.Unlock()
		return nativeDownloadJob{}, errNativeBuildSource
	}
	job := cloneDownloadJob(record.nativeDownloadJob)
	series, video, supported := hongguoPlaybackIDs(Task{DramaID: job.Drama.ID, Chapter: job.Chapter})
	if !supported || job.Created != input.DownloadIdentity.Created || job.Revision != input.DownloadIdentity.Revision {
		manager.mu.Unlock()
		return nativeDownloadJob{}, errors.New("分集已变化或暂不支持缓存弹幕")
	}
	if manager.danmakuActive[input.JobID] != nil || len(manager.danmakuActive) >= 2 {
		manager.mu.Unlock()
		return nativeDownloadJob{}, errors.New("弹幕正在缓存，请稍后重试")
	}
	ctx, cancel := context.WithCancel(ctx)
	if manager.danmakuActive == nil {
		manager.danmakuActive = map[string]context.CancelFunc{}
	}
	manager.danmakuActive[job.ID] = cancel
	manager.workers.Add(1)
	root, target := manager.root, manager.danmakuFile(job)
	manager.mu.Unlock()
	defer func() {
		cancel()
		manager.mu.Lock()
		delete(manager.danmakuActive, job.ID)
		manager.mu.Unlock()
		manager.workers.Done()
	}()

	cache := offlineDanmaku{Version: 1, Created: job.Created, Video: video, Duration: input.DurationMS, Items: []hongguoDanmakuItem{}}
	seen := map[string]bool{}
	bytes := 0
	for start, pages := int64(0), 0; start < input.DurationMS; pages++ {
		if input.Force {
			client := manager.engine.downloader.hongguoClient()
			client.mu.Lock()
			delete(client.danmaku, fmt.Sprintf("%s:%s:%d:%d", series, video, start, input.DurationMS))
			client.mu.Unlock()
		}
		if pages >= offlineDanmakuPages {
			return job, errors.New("弹幕页数超出缓存上限，原缓存已保留")
		}
		page, err := manager.engine.downloader.hongguoDanmaku(ctx, series, video, start, input.DurationMS)
		if err != nil {
			return job, err
		}
		if page.NextMS <= start {
			return job, errors.New("弹幕分页未前进，原缓存已保留")
		}
		for _, item := range page.Items {
			if seen[item.ID] {
				continue
			}
			seen[item.ID] = true
			bytes += len(item.Text) + len(item.ID) + 100
			if bytes > offlineDanmakuLimit {
				return job, errors.New("弹幕大小超出缓存上限，原缓存已保留")
			}
			cache.Items = append(cache.Items, item)
		}
		start = page.NextMS
		if start < input.DurationMS {
			timer := time.NewTimer(100 * time.Millisecond)
			select {
			case <-ctx.Done():
				timer.Stop()
				return job, ctx.Err()
			case <-timer.C:
			}
		}
	}
	if err := ctx.Err(); err != nil {
		return job, err
	}
	sort.SliceStable(cache.Items, func(i, j int) bool { return cache.Items[i].TimeMS < cache.Items[j].TimeMS })
	body, err := json.Marshal(cache)
	if err != nil {
		return job, err
	}
	if len(body) > offlineDanmakuLimit {
		return job, errors.New("弹幕大小超出缓存上限")
	}
	if err := os.MkdirAll(filepath.Dir(target), 0700); err != nil {
		return job, err
	}
	file, err := os.CreateTemp(filepath.Dir(target), ".danmaku-")
	if err != nil {
		return job, err
	}
	temporary := file.Name()
	defer os.Remove(temporary)
	if err = file.Chmod(0600); err == nil {
		_, err = file.Write(body)
	}
	if err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err != nil {
		return job, err
	}
	if closeErr != nil {
		return job, closeErr
	}

	manager.mu.Lock()
	defer manager.mu.Unlock()
	if err := ctx.Err(); err != nil {
		return job, err
	}
	if manager.closed || manager.moving || manager.root != root || manager.jobs[job.ID] != record || record.Created != job.Created || record.Revision != job.Revision || record.State != "completed" || manager.processing[job.ID] || manager.converting[job.ID] {
		return job, errNativeDownloadChanged
	}
	if err := os.Rename(temporary, target); err != nil {
		return job, err
	}
	previous := record.nativeDownloadJob
	record.DanmakuCached, record.DanmakuCount = true, len(cache.Items)
	record.DanmakuDuration = cache.Duration
	if err := manager.saveLocked(); err != nil {
		record.nativeDownloadJob = previous
		return job, err
	}
	return cloneDownloadJob(record.nativeDownloadJob), nil
}

func (manager *nativeDownloads) localDanmaku(ctx context.Context, choice nativePlaybackChoice, start, duration int64) (hongguoDanmakuPage, error) {
	manager.mu.Lock()
	record := manager.jobs[choice.offlineJob]
	if manager.closed || manager.moving || record == nil || record.Created != choice.offlineCreated || record.State != "completed" || !record.DanmakuCached || !nativeDownloadAvailable(record.nativeDownloadJob) {
		manager.mu.Unlock()
		return hongguoDanmakuPage{}, errors.New("离线弹幕已失效，请在下载页更新")
	}
	target, root := manager.danmakuFile(record.nativeDownloadJob), manager.root
	manager.mu.Unlock()
	file, err := os.Open(target)
	if err != nil {
		return hongguoDanmakuPage{}, errors.New("离线弹幕缺失，请在下载页更新")
	}
	body, err := io.ReadAll(io.LimitReader(file, offlineDanmakuLimit+1))
	file.Close()
	var cache offlineDanmaku
	if err != nil || len(body) > offlineDanmakuLimit || json.Unmarshal(body, &cache) != nil || cache.Version != 1 || cache.Created != choice.offlineCreated || cache.Video != choice.danmakuVideo || cache.Duration <= 0 || cache.Duration > danmakuMaxDurationMS || len(cache.Items) > offlineDanmakuPages*90 {
		return hongguoDanmakuPage{}, errors.New("离线弹幕损坏，请在下载页更新")
	}
	page := hongguoDanmakuPage{EpisodeID: cache.Video, StartMS: start, NextMS: min(start+danmakuWindowMS, duration), Total: int64(len(cache.Items)), Items: []hongguoDanmakuItem{}}
	for _, item := range cache.Items {
		if item.TimeMS < 0 || item.TimeMS >= cache.Duration || item.ID == "" || len(item.ID) > 120 || item.Text == "" || len([]rune(item.Text)) > 181 {
			return hongguoDanmakuPage{}, errors.New("离线弹幕内容无效，请在下载页更新")
		}
		if item.TimeMS >= start && item.TimeMS < page.NextMS {
			page.Items = append(page.Items, item)
		}
	}
	manager.mu.Lock()
	valid := manager.jobs[choice.offlineJob] == record && record.State == "completed" && record.Created == choice.offlineCreated && manager.root == root && !manager.moving && !manager.closed
	manager.mu.Unlock()
	if !valid {
		return hongguoDanmakuPage{}, errNativeDownloadChanged
	}
	return page, ctx.Err()
}

// 导出/合并只取文件，不创建会话。旧核心忽略新增可选标记，继续正常播放。
func (engine *nativeEngine) attachLocalDanmaku(plan nativePlan, drama string, index int) (nativePlan, error) {
	if !plan.Local {
		return plan, nil
	}
	manager := engine.downloads
	manager.mu.Lock()
	record := manager.jobs[nativeDownloadID(drama, index)]
	var choice nativePlaybackChoice
	if record != nil && record.State == "completed" && record.DanmakuCached && !manager.moving {
		series, video, supported := hongguoPlaybackIDs(Task{DramaID: record.Drama.ID, Chapter: record.Chapter})
		if supported {
			choice = nativePlaybackChoice{source: record.Drama.Source, danmakuSeries: series, danmakuVideo: video, offlineJob: record.ID, offlineCreated: record.Created, created: time.Now()}
		}
	}
	manager.mu.Unlock()
	if choice.offlineJob == "" {
		return plan, nil
	}
	var token [24]byte
	if _, err := rand.Read(token[:]); err != nil {
		return plan, err
	}
	plan.Session, plan.DanmakuID, plan.DanmakuLocal = hex.EncodeToString(token[:]), choice.danmakuVideo, true
	engine.rememberPlayback(plan.Session, choice)
	return plan, nil
}
