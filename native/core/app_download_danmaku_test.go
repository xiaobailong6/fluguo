package core

import (
	"context"
	"errors"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"
)

func offlineDanmakuFixture(t *testing.T, handler func(*http.Request) (*http.Response, error)) (*nativeDownloads, nativeInput) {
	t.Helper()
	m := downloadTestManager(t)
	id := convertingFixture(t, m, nativeDrama{ID: "hongguo:" + danmakuTestSeries, Source: "hongguo", Title: "离线弹幕"}, 1, false)
	convertFixture(t, m, id)
	r := m.jobs[id]
	r.Chapter.Source, r.Chapter.VideoURL = "hongguo", "hongguo-cenc://"+danmakuTestVideo
	m.engine.downloader = rankingTestDownloader(t, handler)
	return m, nativeInput{JobID: id, DurationMS: 60000, DownloadIdentity: &nativeDownloadIdentity{Created: r.Created, Revision: r.Revision}}
}

func TestOfflineDanmakuRoundTripWithoutNetworkAndCleanup(t *testing.T) {
	var calls atomic.Int32
	m, input := offlineDanmakuFixture(t, func(r *http.Request) (*http.Response, error) {
		n := calls.Add(1)
		return rankingHTTPResponse(r, 200, danmakuTestJSON(int(n)*30000, danmakuTestRow(danmakuTestVideo, strconv.Itoa(int(n)), "缓存内容", (n-1)*30000))), nil
	})
	before, _ := m.snapshotChanges("")
	job, err := m.cacheDanmaku(context.Background(), input)
	if err != nil || !job.DanmakuCached || job.DanmakuCount != 2 || job.Revision != input.DownloadIdentity.Revision {
		t.Fatalf("cache: %+v %v", job, err)
	}
	delta, _ := m.snapshotChanges(before["fingerprint"].(string))
	if len(delta["changed"].([]nativeDownloadJob)) != 1 {
		t.Fatal("cache metadata missing from delta")
	}
	plan, _, err := m.localPlan(job.Drama.ID, job.Index)
	if err != nil || plan.Session != "" {
		t.Fatal("file-only lookup allocated a session")
	}
	plan, err = m.engine.attachLocalDanmaku(plan, job.Drama.ID, job.Index)
	if err != nil || !plan.DanmakuLocal || plan.Session == "" {
		t.Fatalf("offline plan: %+v %v", plan, err)
	}
	for _, start := range []int64{0, 30000} {
		page, err := m.engine.nativeDanmaku(context.Background(), nativeInput{PlaybackSession: plan.Session, StartMS: start, DurationMS: 60000})
		if err != nil || len(page.Items) != 1 || page.Items[0].TimeMS != start || page.Total != 2 {
			t.Fatalf("offline page: %+v %v", page, err)
		}
	}
	if calls.Load() != 2 {
		t.Fatal("offline playback contacted network")
	}
	work, err := m.beginNormalization(job.ID, input.DownloadIdentity)
	if err != nil {
		t.Fatal(err)
	}
	normalizationWrite(t, work.Output, "new-video-content")
	if _, err := m.finishNormalization(job.ID, input.DownloadIdentity, "done"); err != nil {
		t.Fatal(err)
	}
	if _, err := os.Stat(m.danmakuFile(job)); err != nil {
		t.Fatal("normalization removed cache", err)
	}
	if err := m.control(job.ID, "remove"); err != nil {
		t.Fatal(err)
	}
	normalizationAbsent(t, m.danmakuFile(job))
	if _, err := m.engine.nativeDanmaku(context.Background(), nativeInput{PlaybackSession: plan.Session, DurationMS: 60000}); err == nil {
		t.Fatal("deleted cache remained playable")
	}
	if calls.Load() != 2 {
		t.Fatal("missing cache fell back online")
	}
	m.engine.nativeReleasePlayback(plan.Session)
}

func TestOfflineDanmakuEmptyAndCorruptCache(t *testing.T) {
	m, input := offlineDanmakuFixture(t, func(r *http.Request) (*http.Response, error) {
		return rankingHTTPResponse(r, 200, danmakuTestJSON(60000)), nil
	})
	job, err := m.cacheDanmaku(context.Background(), input)
	if err != nil || !job.DanmakuCached || job.DanmakuCount != 0 {
		t.Fatalf("empty cache: %+v %v", job, err)
	}
	plan, _, _ := m.localPlan(job.Drama.ID, job.Index)
	plan, _ = m.engine.attachLocalDanmaku(plan, job.Drama.ID, job.Index)
	for _, body := range []string{"{broken", strings.Repeat("x", offlineDanmakuLimit+1)} {
		normalizationWrite(t, m.danmakuFile(job), body)
		if _, err := m.engine.nativeDanmaku(context.Background(), nativeInput{PlaybackSession: plan.Session, DurationMS: 60000}); err == nil {
			t.Fatal("corrupt cache accepted")
		}
	}
}

func TestOfflineDanmakuCancelledRefreshPreservesCache(t *testing.T) {
	m, input := offlineDanmakuFixture(t, func(r *http.Request) (*http.Response, error) {
		return rankingHTTPResponse(r, 200, danmakuTestJSON(60000)), nil
	})
	job, err := m.cacheDanmaku(context.Background(), input)
	if err != nil {
		t.Fatal(err)
	}
	before, _ := os.ReadFile(m.danmakuFile(job))
	ctx, cancel := context.WithCancel(context.Background())
	cancel()
	if _, err := m.cacheDanmaku(ctx, input); !errors.Is(err, context.Canceled) {
		t.Fatal(err)
	}
	after, _ := os.ReadFile(m.danmakuFile(job))
	if string(before) != string(after) {
		t.Fatal("cancelled refresh replaced cache")
	}
	input.DownloadIdentity.Revision++
	if _, err := m.cacheDanmaku(context.Background(), input); err == nil {
		t.Fatal("stale download identity accepted")
	}
}

func TestOfflineDanmakuDeleteCancelsWriter(t *testing.T) {
	started := make(chan struct{})
	m, input := offlineDanmakuFixture(t, func(r *http.Request) (*http.Response, error) {
		close(started)
		<-r.Context().Done()
		return nil, r.Context().Err()
	})
	job := m.jobs[input.JobID].nativeDownloadJob
	done := make(chan error, 1)
	go func() { _, err := m.cacheDanmaku(context.Background(), input); done <- err }()
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("request did not start")
	}
	result, err := m.controlBatch(context.Background(), []string{job.ID}, "remove")
	if err != nil || len(result.Completed) != 1 {
		t.Fatalf("delete blocked: %+v %v", result, err)
	}
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("deleted job committed")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("delete did not cancel network")
	}
	normalizationAbsent(t, m.danmakuFile(job))
}

func TestOfflineDanmakuMigrationCancelsWriterAndMovesCache(t *testing.T) {
	started := make(chan struct{})
	var block atomic.Bool
	m, input := offlineDanmakuFixture(t, func(r *http.Request) (*http.Response, error) {
		if block.Load() {
			close(started)
			<-r.Context().Done()
			return nil, r.Context().Err()
		}
		return rankingHTTPResponse(r, 200, danmakuTestJSON(60000)), nil
	})
	job, err := m.cacheDanmaku(context.Background(), input)
	if err != nil {
		t.Fatal(err)
	}
	block.Store(true)
	input.DurationMS = 61000 // 与首次缓存不同，确保发起网络请求。
	done := make(chan error, 1)
	go func() { _, err := m.cacheDanmaku(context.Background(), input); done <- err }()
	select {
	case <-started:
	case <-time.After(5 * time.Second):
		t.Fatal("request did not start")
	}
	old := m.root
	parent := t.TempDir()
	if err := m.engine.moveDownloads(context.Background(), parent); err != nil {
		t.Fatal(err)
	}
	select {
	case err := <-done:
		if err == nil {
			t.Fatal("migration accepted active writer")
		}
	case <-time.After(5 * time.Second):
		t.Fatal("migration did not drain writer")
	}
	if m.root != filepath.Join(parent, "zhenguojian-downloads") {
		t.Fatal("migration did not commit")
	}
	normalizationAbsent(t, old)
	if _, err := os.Stat(m.danmakuFile(job)); err != nil {
		t.Fatal("cache did not migrate", err)
	}
}
