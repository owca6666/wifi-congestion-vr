package main

import (
	"encoding/json"
	"math"
	"testing"
	"time"
)

func rec(when float64, secs int, faults []float64, scans ...float64) *Recording {
	r := &Recording{Kind: "wifi-congestion-recording", Format: 1, When: when, Source: "pc"}
	for i := 0; i < secs; i++ {
		scan := 0.0
		for _, s := range scans {
			if math.Abs(float64(i)-s) < 2 {
				scan = 1
			}
		}
		r.Rows = append(r.Rows, []*float64{ptr(float64(i)), ptr(200), ptr(-50), ptr(scan), ptr(20), ptr(5), ptr(40), nil})
	}
	for _, f := range faults {
		r.Faults = append(r.Faults, Fault{f, "retry"})
	}
	return r
}

func TestLineUp(t *testing.T) {
	when := time.Unix(1766000000, 0)
	pauses := []float64{31.2, 88.7, 140.1, 199.9, 260.4, 333.3}
	s := &Session{When: when, Secs: 400}
	for _, p := range pauses {
		s.Hiccups = append(s.Hiccups, Hiccup{T: p, Ms: 90, Kind: "hiccup"})
	}
	for _, off := range []float64{0, 0.3, 4.6, -11.2} { // how wrong the headset's clock is
		var f, scans []float64
		start := 20.0 // recording begins 20 s into the stream
		for _, p := range pauses[:] {
			if p > start {
				f = append(f, p-start)
			}
		}
		scans = []float64{pauses[1] - start, pauses[2] - start, pauses[4] - start}
		h := rec(1766000000+start+off, 370, f, scans...).lay(s)
		if math.Abs(h.Shift+off) > 0.05 || h.Matched != 6 {
			t.Errorf("clock off by %.1f: moved %.2f with %d matches", off, h.Shift, h.Matched)
		}
		if len(h.Reasons) != 1 || h.Reasons[0] != (Share{"scan", 3}) || h.Rough != 6 {
			t.Errorf("reasons %v of %d", h.Reasons, h.Rough)
		}
	}
	// Unrelated or too few faults must not move anything.
	if h := rec(1766000000, 400, []float64{12, 60, 170, 230, 300, 380}).lay(s); h.Shift != 0 {
		t.Errorf("moved by chance: %.2f, %d", h.Shift, h.Matched)
	}
	if h := rec(1766000000, 400, []float64{33.2, 90.7}).lay(s); h.Shift != 0 {
		t.Error("moved on two matches")
	}
	var many []float64
	for x := 0.0; x < 400; x += 0.7 {
		many = append(many, x)
	}
	if h := rec(1766000000, 400, many).lay(s); h.Shift != 0 {
		t.Errorf("moved among constant faults: %.2f", h.Shift)
	}
}

func TestReadRecording(t *testing.T) {
	good, _ := json.Marshal(rec(1766000000, 60, nil))
	if _, err := readRecording(good); err != nil {
		t.Fatal(err)
	}
	for _, b := range []string{`{}`, `{"kind":"wifi-congestion-recording"}`, `{"kind":"x"`, `[1]`,
		`{"kind":"wifi-congestion-recording","format":1,"when":1766000000,"rows":[[1,2]]}`,
		`{"kind":"wifi-congestion-recording","format":1,"when":1766000000,"rows":[[null,1,1,1,1,1,1,1]]}`,
		`{"kind":"wifi-congestion-recording","format":1,"when":1766000000,"rows":[[5,1,1,1,1,1,1,1],[4,1,1,1,1,1,1,1]]}`} {
		if _, err := readRecording([]byte(b)); err == nil {
			t.Error("accepted", b)
		}
	}
	if _, err := readRecording([]byte(`{"kind":"wifi-congestion-recording","format":2,"when":1766000000,"rows":[[1]]}`)); err == nil || err == errNotRecording {
		t.Error("newer format", err)
	}
}

func TestSavedAuto(t *testing.T) {
	ours, _ := json.Marshal(map[string]any{"manifest_paths": []string{"steamapps.vrmanifest", manifestPath()}})
	on, off, others := `{"autolaunch" : true, "last_launch_time" : "0"}`, `{"autolaunch" : false}`, `{"manifest_paths" : ["steamapps.vrmanifest"]}`
	for i, c := range []struct {
		list, entry string
		want        int
	}{{string(ours), on, isOn}, {string(ours), off, isOff}, {others, on, isOff}, {string(ours), "", isOff}, {"", "", isOff}, {"{", on, isOff}} {
		if got := savedAuto([]byte(c.list), []byte(c.entry)); got != c.want {
			t.Errorf("%d: got %d, want %d", i, got, c.want)
		}
	}
}

func TestManifest(t *testing.T) {
	var v struct {
		Applications []struct {
			Key  string `json:"app_key"`
			Path string `json:"binary_path_windows"`
			Args string `json:"arguments"`
			Dash bool   `json:"is_dashboard_overlay"`
		}
	}
	p := `C:\Users\Zoë\My Apps\wifi-congestion-pc.exe`
	if json.Unmarshal(manifest(p), &v) != nil || len(v.Applications) != 1 || v.Applications[0].Path != p || v.Applications[0].Args != quietly || !v.Applications[0].Dash || v.Applications[0].Key != appKey {
		t.Errorf("%+v", v)
	}
}
