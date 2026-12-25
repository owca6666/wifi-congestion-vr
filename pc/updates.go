package main

import (
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path"
	"path/filepath"
	"regexp"
	"strconv"
	"strings"
	"time"
)

const project = "/owca6666/wifi-congestion-vr"

// Updates is off until you turn it on. It reads the newest release's name and the version number
// in it, and sends nothing about you or your streams. Getting the new version is up to you.
type Updates struct {
	On      bool   `json:"on"`
	New     string `json:"new"` // empty if this is the newest
	Checked bool   `json:"checked"`
	Failed  bool   `json:"failed"`
	at      time.Time
}

type settings struct {
	Updates bool `json:"updates"`
}

func settingsFile() string { return filepath.Join(dataDir(), "settings.json") }

func (a *App) loadSettings() {
	var s settings
	if b, err := os.ReadFile(settingsFile()); err == nil {
		json.Unmarshal(b, &s)
	}
	a.updates.On = s.Updates
}

func (a *App) setUpdates(on bool) {
	a.mu.Lock()
	a.updates = Updates{On: on}
	a.mu.Unlock()
	if b, err := json.Marshal(settings{on}); err == nil && os.MkdirAll(dataDir(), 0o755) == nil {
		os.WriteFile(settingsFile(), b, 0o600)
	}
	if on {
		a.checkUpdates()
	}
}

// checkUpdates looks at most once a day, unless it was only just turned on.
func (a *App) checkUpdates() {
	a.mu.Lock()
	due := a.updates.On && time.Since(a.updates.at) > 24*time.Hour
	if due {
		a.updates.at = time.Now()
	}
	a.mu.Unlock()
	if !due {
		return
	}
	v, err := newestVersion()
	a.mu.Lock()
	defer a.mu.Unlock()
	if !a.updates.On { // turned off in the meantime
		return
	}
	a.updates.Failed, a.updates.Checked, a.updates.New = err != nil, err == nil, ""
	if err != nil {
		a.updates.at = time.Now().Add(-23 * time.Hour) // try again in an hour
	} else if newer(v, version) {
		a.updates.New = v
	}
}

var versionRe = regexp.MustCompile(`^\d{1,4}(\.\d{1,4}){1,3}$`)

// newestVersion reads the version from the newest published release rather than from the latest
// code, so it never announces something that can't be downloaded yet.
func newestVersion() (string, error) {
	site, raw := "https://github.com", "https://raw.githubusercontent.com"
	if t := testSite(); t != "" {
		site, raw = t, t
	}
	c := http.Client{Timeout: 10 * time.Second, CheckRedirect: func(*http.Request, []*http.Request) error { return http.ErrUseLastResponse }}
	r, err := c.Get(site + project + "/releases/latest") // answers with the address of the newest one
	if err != nil {
		return "", err
	}
	r.Body.Close()
	tag := path.Base(r.Header.Get("Location"))
	if !versionRe.MatchString(strings.TrimPrefix(tag, "v")) {
		return "", errors.New("no release")
	}
	r, err = c.Get(raw + project + "/" + tag + "/PC_VERSION")
	if err != nil {
		return "", err
	}
	defer r.Body.Close()
	if r.StatusCode == 404 { // a release from before this check existed
		return "0.0", nil
	}
	b, err := io.ReadAll(io.LimitReader(r.Body, 100))
	v := strings.TrimSpace(string(b))
	if err != nil || r.StatusCode != 200 || !versionRe.MatchString(v) {
		return "", errors.New("no version")
	}
	return v, nil
}

func newer(a, b string) bool {
	x, y := strings.Split(a, "."), strings.Split(b, ".")
	for i := 0; i < max(len(x), len(y)); i++ {
		var m, n int
		if i < len(x) {
			m, _ = strconv.Atoi(x[i])
		}
		if i < len(y) {
			n, _ = strconv.Atoi(y[i])
		}
		if m != n {
			return m > n
		}
	}
	return false
}
