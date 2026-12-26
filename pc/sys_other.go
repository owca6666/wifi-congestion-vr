//go:build !windows

package main

import (
	"bufio"
	"fmt"
	"io"
	"os"
	"os/exec"
	"path/filepath"
	"strconv"
	"strings"
)

func home(p ...string) string {
	h, _ := os.UserHomeDir()
	return filepath.Join(append([]string{h}, p...)...)
}

func steamDirs() []string {
	return []string{home(".local", "share", "Steam"), home(".steam", "steam"), home(".steam", "root")}
}

func openShared(path string) (*os.File, error) { return os.Open(path) }

func cpuTimes() (idle, total uint64, ok bool) {
	f, err := os.Open("/proc/stat")
	if err != nil {
		return 0, 0, false
	}
	defer f.Close()
	r := bufio.NewScanner(f)
	r.Scan()
	for i, s := range strings.Fields(r.Text()) {
		n, _ := strconv.ParseUint(s, 10, 64)
		if i >= 1 && i <= 8 {
			total += n
		}
		if i == 4 || i == 5 {
			idle += n
		}
	}
	return idle, total, total > 0
}

func memoryUsed() float64 {
	b, err := os.ReadFile("/proc/meminfo")
	if err != nil {
		return -1
	}
	var total, avail float64
	for _, l := range strings.Split(string(b), "\n") {
		fmt.Sscanf(l, "MemTotal: %f", &total)
		fmt.Sscanf(l, "MemAvailable: %f", &avail)
	}
	if total == 0 {
		return -1
	}
	return 100 * (1 - avail/total)
}

func smiPath() string {
	p, _ := exec.LookPath("nvidia-smi")
	return p
}

func hide(*exec.Cmd) {}

func openWindow(url string) bool { return exec.Command("xdg-open", url).Start() == nil }

// windowOpen is only known on Windows. The tests stand in for it with a file.
func windowOpen() bool {
	_, err := os.Stat(os.Getenv("WCPC_TEST_WINDOW"))
	return err == nil
}

func showError(text string) { fmt.Fprintln(os.Stderr, text) }

func dataDir() string { return home(".local", "share", "wifi-congestion-pc") }

// SteamVR's side is only real on Windows. The tests stand in for it with files.
func vrRunning() bool {
	_, err := os.Stat(os.Getenv("WCPC_TEST_VR"))
	return err == nil
}

func steamVRStatus() int { return steamVRList("status") }

func steamVRList(what string) int {
	f := os.Getenv("WCPC_TEST_LIST")
	if f == "" {
		return noSteamVR
	}
	switch what {
	case "on":
		b, _ := os.ReadFile(manifestPath())
		os.WriteFile(f, b, 0o600)
	case "off":
		os.Remove(f)
	case "crash":
		panic("test")
	}
	if _, err := os.Stat(f); err == nil {
		return isOn
	}
	return isOff
}

// steamVRFrames has nothing to read here.
func steamVRFrames(<-chan struct{}, io.Writer) int { return noSteamVR }

func testHeadset() string { return os.Getenv("WCPC_TEST_HEADSET") }

func testSite() string { return os.Getenv("WCPC_TEST_SITE") }
