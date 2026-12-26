package main

import (
	"context"
	"fmt"
	"math"
	"os"
	"os/exec"
	"strings"
	"testing"
	"time"
)

// The tests start this same program as the second copy, which then writes invented frames.
func TestMain(m *testing.M) {
	if len(os.Args) > 1 && os.Args[1] == framesHelper {
		stop := closed(os.Stdin)
		for i := 0; ; i++ {
			fmt.Printf("%.3f 2.50 5.25\n", 1000+float64(i)/100)
			select {
			case <-stop:
				os.Exit(0)
			case <-time.After(10 * time.Millisecond):
			}
		}
	}
	os.Exit(m.Run())
}

const fhz = 100.0

// drawn makes a stream in which the game takes 2 ms on the processor and 5 ms on the graphics card.
func drawn(secs float64, change func(t float64) (cpu, gpu float64, ok bool)) (*Session, *Frames) {
	s := &Session{When: time.Unix(1000, 0), Secs: secs, Hz: fhz}
	f := &Frames{}
	for i := 0; i < int(secs*fhz); i++ {
		t := (float64(i) + 0.5) / fhz
		c, g := 2.0, 5.0
		if x, y, ok := change(t); ok {
			c, g = x, y
		}
		f.add(1000+t, c, g)
	}
	for i := 1; i <= int(secs/15); i++ {
		s.Windows = append(s.Windows, Window{T: float64(i) * 15, Len: 15, Frames: 1500, Bad: 20, By: map[string]int{"wifi": 20}, Cause: "wifi", Start: i == 1})
	}
	return s, f
}

func pause(t, ms float64) Hiccup { return Hiccup{T: t, Ms: ms, Kind: "hiccup"} }

func isAt(t, x float64) bool { return math.Abs(t-x-0.005) < 0.002 }

func TestPace(t *testing.T) {
	s, f := drawn(120, func(t float64) (float64, float64, bool) {
		switch {
		case isAt(t, 40):
			return 22, 5, true // slow, and the stream paused
		case isAt(t, 70):
			return 3, 31, true // slow, and it didn't
		case isAt(t, 60):
			return 2, 12, true // over by a little, which the next frame makes up for
		}
		return 0, 0, false
	})
	s.Hiccups = []Hiccup{pause(20, 60), pause(20.02, 70), pause(40.05, 60), pause(60, 60), {T: 80, Kind: "reset"}}
	score(s)
	verdict, felt := s.Verdict, s.Felt
	f.pace(s, nil)
	score(s)
	if s.Verdict != verdict || s.Felt != felt {
		t.Error("frame times must not change a result", verdict, s.Verdict, felt, s.Felt)
	}
	p := s.Pace
	if p == nil || p.Need != 10 || p.Kept != 2 || p.Late != 1 {
		t.Fatalf("%+v", p)
	}
	if g := s.Hiccups[0].Game; g == nil || g.Slow != 0 || g.Ms != 5 || g.By != "gpu" {
		t.Errorf("%+v", g)
	}
	if g := s.Hiccups[2].Game; g == nil || g.Slow != 1 || g.Ms != 22 || g.By != "cpu" {
		t.Errorf("%+v", g)
	}
	if len(p.Own) != 1 || p.Own[0].Ms != 31 || p.Own[0].By != "gpu" || math.Abs(p.Own[0].T-70) > 0.2 {
		t.Errorf("%+v", p.Own)
	}
	if len(p.Loads) != 0 || len(s.Marks) != 0 {
		t.Error("no loads here", p.Loads, s.Marks)
	}
	if len(p.Pts) != 121 || p.Pts[10] != [2]float64{5, 5} || p.Pts[69][1]+p.Pts[70][1] != 36 {
		t.Error(len(p.Pts), p.Pts[10], p.Pts[69], p.Pts[70])
	}
	if g := s.Windows[2].Game; g == nil || g.Slow != 1 || g.Ms != 22 {
		t.Errorf("%+v", g)
	}
}

func TestLevelLoad(t *testing.T) {
	make := func() (*Session, *Frames) {
		s, f := drawn(300, func(t float64) (float64, float64, bool) {
			if t > 100 && t < 108 {
				return 0, 0, true // drawing nothing
			}
			if isAt(t, 108) {
				return 8000, 8003, true // SteamVR counts the whole load as one frame
			}
			return 0, 0, false
		})
		s.Hiccups = []Hiccup{pause(104, 200), pause(200, 80)}
		return s, f
	}
	s, f := make()
	f.pace(s, nil)
	score(s)
	if len(s.Marks) != 1 || s.Marks[0].Kind != "load" || math.Abs(s.Marks[0].T-100) > 0.2 || math.Abs(s.Marks[0].To-108) > 0.2 {
		t.Fatalf("%+v", s.Marks)
	}
	if s.Felt != 1 || !s.Skipped || s.Pace.Kept != 1 || s.Pace.Late != 0 || len(s.Pace.Own) != 0 {
		t.Errorf("%d %v %+v", s.Felt, s.Skipped, s.Pace)
	}
	for _, x := range s.Pace.Pts {
		if x[1] > 100 {
			t.Error("a load isn't a slow frame", x)
		}
	}
	// Working it out again, as the app does all the time, adds nothing.
	again, _ := make()
	f.pace(again, s.Pace)
	if len(again.Marks) != 1 || len(again.Pace.Loads) != 1 || again.Pace.Kept != 1 {
		t.Errorf("%+v %+v", again.Marks, again.Pace)
	}
	// Taking the headset off, or closing the game, stops it drawing too.
	for _, m := range []Mark{{T: 99, To: 109, Kind: "standby"}, {T: 101, To: 101, Kind: "quit"}, {T: 100, To: 108, Kind: "load"}} {
		s, f := make()
		s.Marks = []Mark{m}
		if f.pace(s, nil); len(s.Marks) != 1 {
			t.Errorf("%+v", s.Marks)
		}
	}
	// And so does the reading stopping, which says nothing about the game.
	s, f = make()
	kept := []slot{}
	for _, x := range f.slots {
		if x.game > 0 {
			kept = append(kept, x)
		}
	}
	f.slots = kept
	if f.pace(s, nil); len(s.Marks) != 0 {
		t.Errorf("%+v", s.Marks)
	}
}

func TestLongLoadCounts(t *testing.T) { // a game that stops drawing for minutes isn't loading
	s := &Session{Secs: 600, Marks: []Mark{{T: 100, To: 250, Kind: "load"}}}
	in, _ := menuTime(s)
	if in(pause(150, 90)) {
		t.Error("should count")
	}
	// The menu over half the stream counts, and a load must not change that either way.
	s.Marks = []Mark{{T: 0, To: 290, Kind: "menu"}, {T: 300, To: 340, Kind: "load"}}
	if in, _ = menuTime(s); !in(pause(150, 90)) || !in(pause(320, 90)) || in(pause(400, 90)) {
		t.Error("menu for less than half the stream")
	}
}

func TestReopenedPartway(t *testing.T) {
	none := func(float64) (float64, float64, bool) { return 0, 0, false }
	s, f := drawn(120, none)
	s.Hiccups = []Hiccup{pause(20, 60), pause(90, 60)}
	whole := f.slots
	f.slots = whole[:600] // the first minute, then the app was closed
	f.pace(s, nil)
	old := s.Pace
	if old.Kept != 1 || old.Pts[90][0] != -1 {
		t.Fatalf("%+v", old)
	}
	n, _ := drawn(120, none)
	n.Hiccups = append([]Hiccup{}, s.Hiccups...)
	(&Frames{whole[700:]}).pace(n, old)
	if n.Pace.Kept != 2 || n.Pace.Pts[30][0] != 5 || n.Pace.Pts[65][0] != -1 || n.Pace.Pts[90][0] != 5 || len(n.Marks) != 0 {
		t.Errorf("%+v %+v", n.Pace, n.Marks)
	}
	// Nothing was read at all: say nothing.
	e, _ := drawn(60, none)
	if (&Frames{}).pace(e, nil); e.Pace != nil {
		t.Error(e.Pace)
	}
}

func TestReadFrames(t *testing.T) {
	a := &App{}
	if n := a.readFrames(strings.NewReader("1000.010 2.50 5.00\nrubbish\n\n1000.020 0.00 0.00\n1000.120 3.00 4.00\n1000.1")); n != 3 {
		t.Error(n)
	}
	if x := a.frames.slots; len(x) != 2 || x[0].n != 2 || x[0].game != 1 || x[0].gpu != 5 || x[1].cpu != 3 {
		t.Errorf("%+v", x)
	}
	for i := 0; i < 7*36000; i++ {
		a.frames.add(2000+float64(i)/10, 1, 1)
	}
	if len(a.frames.slots) > 6*36000 {
		t.Error("it must not grow for ever")
	}
}

// The second copy must stop when it's asked to, and also when the app itself is gone.
func TestSecondCopy(t *testing.T) {
	exe, err := os.Executable()
	if err != nil {
		t.Skip(err)
	}
	a := &App{}
	ctx, stop := context.WithTimeout(context.Background(), 300*time.Millisecond)
	defer stop()
	began := time.Now()
	n := a.runFrames(ctx, exe)
	if n == 0 || len(a.frames.slots) == 0 || time.Since(began) > 5*time.Second {
		t.Error(n, time.Since(began))
	}
	c := exec.Command(exe, framesHelper)
	in, _ := c.StdinPipe()
	if err := c.Start(); err != nil {
		t.Fatal(err)
	}
	in.Close()
	done := make(chan error, 1)
	go func() { done <- c.Wait() }()
	select {
	case err := <-done:
		if err != nil {
			t.Error(err)
		}
	case <-time.After(5 * time.Second):
		c.Process.Kill()
		t.Error("still running")
	}
}
