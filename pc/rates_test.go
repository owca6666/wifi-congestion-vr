package main

import (
	"encoding/json"
	"net/http/httptest"
	"os"
	"strconv"
	"strings"
	"testing"
	"time"
)

func played(day int, game string, bitrate float64, auto int, mins float64, latePct float64, felt int) *Session {
	return &Session{When: base.AddDate(0, 0, day), Secs: mins * 60, Game: game, Bitrate: bitrate, Auto: auto, Frames: 100000, Bad: int(latePct * 1000), Felt: felt}
}

func TestRates(t *testing.T) {
	list := []*Session{
		played(1, "One", 210, 0, 15, 0.1, 0), played(2, "One", 209.6, 0, 15, 0.1, 1), // together 30 minutes
		played(3, "One", 350, 0, 25, 0.2, 10), played(4, "One", 90, 1, 5, 5, 9), // automatic, but not for long
		played(5, "Two", 100, 0, 60, 0, 0), played(6, "One", 500, 0, 1, 9, 9), played(7, "", 210, 0, 60, 0, 0),
	}
	list[0].Feel, list[1].Feel, list[2].Feel = "good", "good", "bad"
	r := rates(list, "One")
	if len(r) != 3 || r[0].Bitrate != 350 || r[1].Bitrate != 210 || r[2].Bitrate != 0 {
		t.Fatalf("%+v", r)
	}
	if x := r[1]; x.N != 2 || x.Secs != 1800 || !x.Enough || !x.Best || x.Good != 2 || x.Bad != 0 || r[0].Best || r[0].Bad != 1 || r[2].Enough || r[2].Best {
		t.Errorf("%+v %+v %+v", r[0], x, r[2])
	}
	list[2].Felt = 2 // about the same now, so neither is best
	if r = rates(list, "One"); r[0].Best || r[1].Best {
		t.Errorf("%+v %+v", r[0], r[1])
	}
	list[2].Felt, list[2].Bad = 0, 3000 // fewer pauses, but more late frames
	list[0].Felt = 6
	if r = rates(list, "One"); r[0].Best || r[1].Best {
		t.Errorf("%+v %+v", r[0], r[1])
	}
	if len(rates(list, "")) != 0 {
		t.Error("sessions without a game's name were compared")
	}
}

func TestSizes(t *testing.T) {
	const asks = "New result of GetRecommendedRenderTargetSize for current app: "
	z := &Sizes{}
	for _, l := range strings.Split(at(0, "vrcompositor 2.19.7 startup with PID=1, config=C")+at(1, asks+"2000x2100")+at(20, asks+"3268x3268")+at(21, asks+"3268x3268")+
		at(100, "vrcompositor 2.19.7 startup with PID=2, config=C"), "\n") {
		z.line(l)
	}
	for _, c := range []struct {
		from, secs float64
		want       string
	}{{0, 60, "3268x3268"}, {0, 25, "2000x2100"}, {30, 60, "3268x3268"}, {110, 60, ""}} {
		s := &Session{When: base.Add(time.Duration(c.from) * time.Second), Secs: c.secs}
		if got := z.of(s); got != c.want {
			t.Errorf("%+v: %q", c, got)
		}
	}
}

func TestNoteAndFeel(t *testing.T) {
	t.Setenv("LOCALAPPDATA", t.TempDir())
	t.Setenv("HOME", t.TempDir())
	x := session(60) + at(61, "Connection inactive at 61")
	a := &App{parser: parse(x)}
	a.keepFinished(false)
	id := strconv.FormatInt(a.saved[0].When.UnixMilli(), 10)
	post := func(path, body, origin string) int {
		r := httptest.NewRequest("POST", path, strings.NewReader(body))
		r.Host = "127.0.0.1:47814"
		r.Header.Set("Origin", origin)
		w := httptest.NewRecorder()
		a.ServeHTTP(w, r)
		return w.Code
	}
	const us = "http://127.0.0.1:47814"
	was := a.saved[0].Verdict
	if c := post("/note?id="+id, "  moved the\n adapter \x00"+strings.Repeat("é", 100), us); c != 200 {
		t.Fatal(c)
	}
	if n := a.saved[0].Note; !strings.HasPrefix(n, "moved the adapter é") || len([]rune(n)) != 80 {
		t.Errorf("%q", n)
	}
	if post("/feel/bad?id="+id, "", us) != 200 || a.saved[0].Feel != "bad" || a.saved[0].Verdict != was {
		t.Errorf("%+v", a.saved[0])
	}
	if post("/feel/good?id=1", "", us) != 404 || post("/feel/odd?id="+id, "", us) != 404 || post("/note?id="+id, "x", "http://example.com") != 403 ||
		post("/note?id="+id, strings.Repeat("x", 5000), us) != 413 || a.saved[0].Feel != "bad" {
		t.Error("something it should refuse went through")
	}
	// They stay when the session is worked out again, and are on disk.
	post("/note?id="+id, "350, looked sharper", us)
	if d := a.complete(a.parser.Sessions[0]); d.Note != "350, looked sharper" || d.Feel != "bad" {
		t.Errorf("%q %q", d.Note, d.Feel)
	}
	var disk []*Session
	b, _ := os.ReadFile(a.file())
	if json.Unmarshal(b, &disk); len(disk) != 1 || disk[0].Note != "350, looked sharper" || disk[0].Feel != "bad" {
		t.Errorf("%s", b)
	}
	if post("/feel/none?id="+id, "", us); a.saved[0].Feel != "" {
		t.Error("can't be taken back")
	}
}

func TestKeepsAHundred(t *testing.T) {
	t.Setenv("LOCALAPPDATA", t.TempDir())
	t.Setenv("HOME", t.TempDir())
	a := &App{parser: parse(session(60) + at(61, "Connection inactive at 61"))}
	for i := 1; i <= 100; i++ {
		a.saved = append(a.saved, played(-i, "One", 210, 0, 10, 0, 0))
	}
	a.keepFinished(false)
	if n := len(a.saved); n != 100 || !a.saved[0].When.After(a.saved[1].When) || a.saved[99].When != base.AddDate(0, 0, -99) {
		t.Errorf("%d kept, oldest %s", n, a.saved[n-1].When)
	}
}
