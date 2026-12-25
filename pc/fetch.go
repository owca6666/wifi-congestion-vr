package main

import (
	"encoding/json"
	"fmt"
	"io"
	"net"
	"net/http"
	"os"
	"time"
)

// The Steam Frame's wireless adapter joins a private network that the headset runs itself. The
// headset always has this address there, and its app hands out stutter recordings on this port.
const headsetNet, headsetAddr, headsetPort = "10.35.78.0/24", "10.35.78.1", 47815

// onAdapter says whether this PC is connected to the headset through the adapter. Windows can keep
// the address after the link drops, and would then look for the headset on the home network.
func onAdapter() bool {
	_, private, _ := net.ParseCIDR(headsetNet)
	links, _ := net.Interfaces()
	for _, l := range links {
		if l.Flags&net.FlagUp == 0 {
			continue
		}
		addrs, _ := l.Addrs()
		for _, a := range addrs {
			if n, ok := a.(*net.IPNet); ok && private.Contains(n.IP) {
				return true
			}
		}
	}
	return false
}

func askHeadset(path string, wait time.Duration) ([]byte, error) {
	host := fmt.Sprintf("%s:%d", headsetAddr, headsetPort)
	if h := testHeadset(); h != "" {
		host = h
	} else if !onAdapter() {
		return nil, os.ErrNotExist
	}
	r, err := http.NewRequest("GET", "http://"+host+path, nil)
	if err != nil {
		return nil, err
	}
	r.Header.Set("X-Wifi-Congestion", "1")
	c := http.Client{Timeout: wait, Transport: &http.Transport{DisableKeepAlives: true}, // straight there, never through a proxy
		CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	res, err := c.Do(r)
	if err != nil {
		return nil, err
	}
	defer res.Body.Close()
	if res.StatusCode != 200 {
		return nil, fmt.Errorf("status %d", res.StatusCode)
	}
	return io.ReadAll(io.LimitReader(res.Body, 8<<20))
}

// fetch copies recordings from the headset that aren't here yet. Nothing is copied during a
// stream, so it can't get in the way of the video.
func (a *App) fetch(wait time.Duration, leaving bool) {
	a.mu.Lock()
	busy, ended := a.streaming() && !leaving, len(a.saved)
	if n := len(a.saved); n > 0 {
		ended = int(a.saved[0].When.Unix()) // a new stream has finished if this changes
	}
	a.mu.Unlock()
	if busy {
		return
	}
	b, err := askHeadset("/recordings", wait)
	var v struct {
		App        string
		Recordings []struct {
			When, Rows int64
			On         bool
		}
	}
	ok := err == nil && json.Unmarshal(b, &v) == nil && v.App == "wifi-congestion-vr"
	a.mu.Lock()
	a.linked = ok
	a.mu.Unlock()
	if !ok {
		return
	}
	for _, r := range v.Recordings {
		key := fmt.Sprintf("%d %d", r.Rows, ended)
		if r.On { // still recording: take what there is once per finished stream
			key = fmt.Sprintf("on %d", ended)
		}
		if a.fetched[r.When] == key && !(leaving && r.On) {
			continue
		}
		if a.has(r.When, int(r.Rows)) {
			a.fetched[r.When] = key
			continue
		}
		b, err := askHeadset(fmt.Sprintf("/recording/%d", r.When), wait+5*time.Second)
		if err != nil {
			return
		}
		a.fetched[r.When] = key
		if rec, err := readRecording(b); err == nil {
			a.mu.Lock()
			a.addRecording(b, rec)
			a.mu.Unlock()
		}
	}
}

func (a *App) has(when int64, rows int) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	for _, r := range a.recs {
		if int64(r.When) == when && len(r.Rows) >= rows {
			return true
		}
	}
	return false
}

func (a *App) fetchLoop() {
	defer close(a.fetchDone)
	for {
		select {
		case <-a.quit:
			a.fetch(1500*time.Millisecond, true)
			return
		case <-time.After(4 * time.Second):
			a.fetch(2*time.Second, false)
		}
	}
}
