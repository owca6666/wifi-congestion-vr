package main

import (
	"context"
	"encoding/json"
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"time"
)

// Starting with SteamVR uses SteamVR's own list of apps to launch, the same one shown in its
// Startup / Shutdown settings. Changing it means loading SteamVR's code, which also starts part of
// SteamVR for a few seconds. That happens in a short-lived second copy of this program, so if it
// goes wrong there, a running recording isn't touched. Reading it only takes SteamVR's files.

const (
	appKey  = "wifi-congestion-pc"
	quietly = "--steamvr"      // how SteamVR starts the app: record without a window
	helper  = "--steamvr-list" // the short-lived copy: on or off
)

// How the helper answers, as exit codes.
const (
	isOn      = 10
	isOff     = 11
	noSteamVR = 12
	failed    = 13
)

func manifestPath() string { return filepath.Join(dataDir(), "steamvr.vrmanifest") }

func manifest(exe string) []byte {
	b, _ := json.MarshalIndent(map[string]any{"applications": []any{map[string]any{
		"app_key": appKey, "launch_type": "binary", "binary_path_windows": exe, "arguments": quietly,
		"is_dashboard_overlay": true, // SteamVR only starts apps by itself if they say this
		"strings": map[string]any{"en_us": map[string]any{"name": appName,
			"description": "Records why streaming stutters, and quits when SteamVR does."}},
	}}}, "", "  ")
	return b
}

func writeManifest() error {
	exe, err := os.Executable()
	if err != nil {
		return err
	}
	if err := os.MkdirAll(dataDir(), 0o755); err != nil {
		return err
	}
	return os.WriteFile(manifestPath(), manifest(exe), 0o644)
}

// inTemp notices that the app was opened from inside the zip. Windows deletes that copy later.
func inTemp() bool {
	exe, err := os.Executable()
	if err != nil {
		return false
	}
	rel, err := filepath.Rel(os.TempDir(), exe)
	return err == nil && !strings.HasPrefix(rel, "..")
}

// savedAuto reads the setting from two of SteamVR's files: its list of apps, and what it keeps on this one.
func savedAuto(list, entry []byte) int {
	var l struct {
		Paths []string `json:"manifest_paths"`
	}
	var e struct {
		Auto bool `json:"autolaunch"`
	}
	json.Unmarshal(list, &l)
	json.Unmarshal(entry, &e)
	for _, p := range l.Paths {
		if e.Auto && strings.EqualFold(p, manifestPath()) {
			return isOn
		}
	}
	return isOff
}

func askSteamVR(what string) int {
	if what == "status" {
		return steamVRStatus()
	}
	exe, err := os.Executable()
	if err != nil {
		return failed
	}
	ctx, cancel := context.WithTimeout(context.Background(), 20*time.Second)
	defer cancel()
	c := exec.CommandContext(ctx, exe, helper, what)
	hide(c)
	c.Run()
	if c.ProcessState == nil {
		return failed
	}
	return c.ProcessState.ExitCode()
}

// autostart reads or changes whether the app starts with SteamVR, and keeps the answer for the page.
func (a *App) autostart(what string) {
	a.autoMu.Lock()
	defer a.autoMu.Unlock()
	state, problem := "", ""
	if what == "on" && inTemp() {
		state, problem = "off", "Move the app out of the zip into a folder first, then open it from there."
	} else {
		if what == "on" {
			if err := writeManifest(); err != nil {
				problem = "The app couldn't save its settings."
			}
		} else if _, err := os.Stat(manifestPath()); err == nil && what == "status" && !inTemp() {
			writeManifest() // the app may have been moved since
		}
		switch askSteamVR(what) {
		case isOn:
			state = "on"
		case isOff:
			state = "off"
		case noSteamVR:
			state = "missing"
		default:
			state = "unknown"
		}
		if (what == "on" && state != "on") || (what == "off" && state != "off") {
			problem = "SteamVR didn't accept the change. Close SteamVR and try again."
		}
		if what == "off" && state == "off" {
			os.Remove(manifestPath())
		}
	}
	a.mu.Lock()
	a.auto, a.autoProblem = state, problem
	a.mu.Unlock()
}
