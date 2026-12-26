package main

import (
	"os"
	"path/filepath"
	"strings"
	"testing"
	"time"
)

func has(s *Session, kind string, t, to float64) bool {
	for _, m := range s.Marks {
		if m.Kind == kind && m.T == t && m.To == to {
			return true
		}
	}
	return false
}

// The second flag is the SteamVR menu. Without it, the first says the game has stopped drawing.
func TestMenuMarks(t *testing.T) {
	const flags = "received VTE_DRIVER_SYSTEM_FLAGS "
	x := at(0, "vrserver 2.19.7 startup with PID=1") + at(0.5, flags+"1 1 1") + at(1, "Connection active at 1.3") + at(1.2, flags+"1 1 1") +
		at(6, flags+"0 0 0") + at(20, flags+"1 0 1") + at(20.1, flags+"0 0 0") + at(20.6, "driver_vrlink: client room view disabled") +
		at(30, "[ProblemAttribution] 1800 frames, outcomes:") + at(40, flags+"1 1 1") + at(50, "Connection inactive at 49")
	s := finish(parse(x).Sessions[0], nil)
	if len(s.Marks) != 3 || !has(s, "menu", 0, 5) || !has(s, "load", 19, 19.6) || !has(s, "menu", 39, 49) {
		t.Errorf("%+v", s.Marks)
	}
	// it stays open through a dropout, but not through a restart
	s = finish(parse(x + at(55, "Connection active at 55") + at(60, flags+"0 0 0") + at(65, "Connection inactive at 65")).Sessions[0], nil)
	if !has(s, "menu", 54, 59) {
		t.Errorf("%+v", s.Marks)
	}
	p := parse(x + at(55, "vrserver 2.19.7 startup with PID=2") + at(56, "Connection active at 1") + at(70, "Connection inactive at 14"))
	if s = finish(p.Sessions[1], nil); len(s.Marks) != 0 {
		t.Errorf("%+v", s.Marks)
	}
}

func TestGames(t *testing.T) {
	const exe = `C:\Users\someone\Games\Some Game, Deluxe.exe`
	start := func(sec float64, pid, exe, key string) string {
		return at(sec, "StartSceneApplicationTransitionFromProcess( "+pid+", "+exe+", "+key+")")
	}
	g := &Games{}
	for _, l := range strings.Split(start(2, "9", `C:\x\steamtours.exe`, "openvr.tool.steamvr_environments")+
		start(10, "5", exe, "steam.app.4000000001")+at(12, "Process 5: Some Game disconnected (Thread(0x1)")+start(12.1, "5", exe, "steam.app.4000000001")+
		at(20, "Process 77: vrmonitor disconnected (Thread(0x1)")+
		at(50, "Changing app type for 5: Some Game: Transition from VRApplication_OpenXRScene to VRApplication_OpenXRInstance")+
		start(55, "6", "/opt/other/other", "local.other"), "\n") {
		g.line(l)
	}
	s := &Session{When: base, Secs: 60, Marks: []Mark{{50.1, 54, "load", ""}, {30, 31, "load", ""}}}
	g.mark(s)
	if s.Game != "Some Game, Deluxe" || len(s.Marks) != 4 || !has(s, "start", 10, 10) || !has(s, "load", 30, 31) || !has(s, "quit", 50, 50) || !has(s, "start", 55, 55) {
		t.Errorf("%q %+v", s.Game, s.Marks)
	}
	for _, m := range s.Marks {
		if strings.ContainsAny(m.Name, `\/`) {
			t.Error("a folder was kept", m.Name)
		}
	}
	s = &Session{When: base.Add(time.Hour), Secs: 60}
	if g.mark(s); s.Game != "other" || len(s.Marks) != 0 { // still running, started long ago
		t.Errorf("%q %+v", s.Game, s.Marks)
	}
}

func TestGamesFile(t *testing.T) {
	f, g := filepath.Join(t.TempDir(), "vrserver.txt"), &Games{}
	one := at(1, "vrserver 2.19.7 startup with PID=1") + at(5, `StartSceneApplicationTransitionFromProcess( 5, C:\a\One.exe, local.one)`)
	os.WriteFile(f, []byte(one[:len(one)-20]), 0o600)
	g.read(f)
	os.WriteFile(f, []byte(one), 0o600)
	g.read(f)
	g.read(f)
	if len(g.runs) != 1 || g.runs[0].name != "One" {
		t.Fatalf("%+v", g.runs)
	}
	os.WriteFile(f, []byte(at(100, "vrserver 2.19.7 startup with PID=2")+at(105, `StartSceneApplicationTransitionFromProcess( 6, C:\a\Two.exe, local.two)`)), 0o600)
	g.read(f)
	if len(g.runs) != 2 || g.runs[0].to.IsZero() || g.runs[1].name != "Two" {
		t.Errorf("%+v", g.runs)
	}
}

// The log of a real game launch: the headset starts over, and the picture freezes for two seconds.
func TestHeadsetRestart(t *testing.T) {
	win := at(75, "[ProblemAttribution] 1800 frames, outcomes:")
	x := at(50, "Bad link event: d=90 ms 210.0 mbit/s -> 210.0 mbit/s, ping 2 ms, holdoff 1, auto 0")
	for i := 0; i < 7; i++ {
		x += at(69+0.31*float64(i), "THROTTLE EVENT: 300000")
	}
	x += at(71, "Reset video stream because frame ID was not what we expected.") + at(71, "New Session detected; Invalidating.") +
		at(71.01, "Bad link event: d=1954 ms 210.0 mbit/s -> 210.0 mbit/s, ping 2 ms, holdoff 1, auto 0") +
		at(75, "[ProblemAttribution] 1800 frames, outcomes: NotEncoded 286") + at(75, "[ProblemAttribution]   NotEncoded (286) with: Holdoff 286")
	s := finish(parse(strings.Replace(session(600), win, x, 1) + at(601, "Connection inactive at 600")).Sessions[0], nil)
	if len(s.Marks) != 1 || !has(s, "restart", 67.7, 70) || s.Felt != 1 || s.Bad != 0 || !s.Windows[4].Start || s.Windows[5].Start || s.Verdict != "smooth" {
		t.Errorf("%s, felt %d, bad %d, %+v %+v", s.Verdict, s.Felt, s.Bad, s.Marks, s.Hiccups)
	}
	// after a lost connection, the headset starts over too, and that still counts
	x = at(66, "Connection inactive at 66") + at(69, "Connection active at 69") + at(69.5, "New Session detected; Invalidating.") + win
	s = finish(parse(strings.Replace(session(600), win, x, 1) + at(601, "Connection inactive at 600")).Sessions[0], nil)
	if len(s.Marks) != 0 || s.Felt != 1 || s.Hiccups[0].Kind != "lost" || s.Verdict == "smooth" {
		t.Errorf("%s, felt %d, %+v %+v", s.Verdict, s.Felt, s.Marks, s.Hiccups)
	}
}

// Trouble in the SteamVR menu is shown, but doesn't count unless the menu was most of the stream.
func TestMenuNotCounted(t *testing.T) {
	const flags = "received VTE_DRIVER_SYSTEM_FLAGS "
	pause := func(sec float64) string {
		return at(sec, "Bad link event: d=90 ms 350.0 mbit/s -> 350.0 mbit/s, ping 2 ms, holdoff 1, auto 0")
	}
	reset := "Reset video stream because we had a stream reset request"
	win := at(60, "[ProblemAttribution] 1800 frames, outcomes:")
	x := pause(40) + pause(44) + pause(48) + at(50, reset) + at(50.02, reset) + at(50.04, reset) + at(55, reset) +
		at(60, "[ProblemAttribution] 1800 frames, outcomes: NotEncoded 400") + at(60, "[ProblemAttribution]   NotEncoded (400) with: Holdoff 400")
	in := func(menu, more string) *Session {
		return finish(parse(strings.Replace(session(600), win, menu+x+more, 1) + at(601, "Connection inactive at 600")).Sessions[0], nil)
	}
	shut := at(61, flags+"0 0 0")
	s := in(at(35, flags+"1 1 1"), shut)
	if s.Verdict != "smooth" || s.Felt != 0 || !s.Skipped || len(s.Hiccups) != 5 || len(s.Advice) != 0 || s.Bad != 400 {
		t.Errorf("in the menu: %s, felt %d, bad %d, %+v %+v", s.Verdict, s.Felt, s.Bad, s.Hiccups, s.Advice)
	}
	if s = in("", ""); s.Verdict == "smooth" || s.Felt != 5 || s.Skipped {
		t.Errorf("without the menu: %s, felt %d", s.Verdict, s.Felt)
	}
	if s = in(at(35, flags+"1 1 1"), ""); s.Verdict == "smooth" || s.Felt != 5 || s.Skipped {
		t.Errorf("only the desktop: %s, felt %d", s.Verdict, s.Felt)
	}
	if s = in(at(35, flags+"1 1 1"), shut+pause(300)+pause(400)+pause(500)); s.Verdict == "smooth" || s.Felt != 3 {
		t.Errorf("and while playing: %s, felt %d", s.Verdict, s.Felt)
	}
	lost := at(62, "Connection inactive at 62") + at(66, "Connection active at 66")
	if s = in(at(35, flags+"1 1 1"), lost+at(70, flags+"0 0 0")); s.Verdict == "smooth" || s.Felt != 1 {
		t.Errorf("a lost connection counts: %s, felt %d", s.Verdict, s.Felt)
	}
}

// Taking the headset off freezes the picture. This follows a real log.
func TestStandby(t *testing.T) {
	t.Setenv("LOCALAPPDATA", t.TempDir())
	t.Setenv("HOME", t.TempDir())
	win := at(75, "[ProblemAttribution] 1800 frames, outcomes:")
	x := at(69.4, "THROTTLE EVENT: 308281") + at(69.7, "THROTTLE EVENT: 308355") + at(70.2, "Bad link event: d=810.0 ms 350.0 mbit/s -> 350.0 mbit/s, ping 0.7 ms, holdoff 3, auto 0") +
		at(75, "[ProblemAttribution] 1800 frames, outcomes: NotEncoded 174") + at(75, "[ProblemAttribution]   NotEncoded (174) with: Holdoff 174")
	in := func(more string, rests ...string) *Session {
		a := &App{parser: parse(strings.Replace(session(600), win, x+more, 1) + at(601, "Connection inactive at 600"))}
		for _, l := range rests {
			a.games.line(strings.TrimSpace(l))
		}
		return a.complete(a.parser.Sessions[0])
	}
	off, on := at(70, "0 - entering standby"), at(72.3, "0 - leaving standby")
	s := in("", off, on, on)
	if len(s.Marks) != 1 || !has(s, "standby", 69, 71.3) || s.Verdict != "smooth" || s.Felt != 0 || s.Bad != 0 || !s.Skipped || len(s.Hiccups) != 3 || !s.Windows[4].Start || s.Windows[3].Start || s.Windows[5].Start {
		t.Errorf("%s, felt %d, bad %d, %+v %+v", s.Verdict, s.Felt, s.Bad, s.Marks, s.Hiccups)
	}
	before := s.Frames
	if rest(s); s.Frames != before {
		t.Error("left out twice")
	}
	if s = in("", at(70, "3 - entering standby"), at(72, "3 - leaving standby")); s.Verdict == "smooth" || s.Felt != 3 || len(s.Marks) != 0 {
		t.Errorf("a controller asleep: %s, felt %d %+v", s.Verdict, s.Felt, s.Marks)
	}
	if s = in(at(300, "Bad link event: d=90 ms 350.0 mbit/s -> 350.0 mbit/s, ping 2 ms, holdoff 1, auto 0"), off, on); s.Felt != 1 {
		t.Errorf("a pause at another time counts: felt %d", s.Felt)
	}
	if s = in(at(76, "Connection inactive at 76")+at(80, "Connection active at 80"), off, at(82, "0 - leaving standby")); s.Felt != 1 || s.Verdict == "smooth" {
		t.Errorf("a lost connection counts: %s, felt %d", s.Verdict, s.Felt)
	}
	if s = in("", off); !has(s, "standby", 69, 600) {
		t.Errorf("still off at the end: %+v", s.Marks)
	}
	if s = in("", off, at(90, "vrserver 2.19.7 startup with PID=2")); !has(s, "standby", 69, 89) {
		t.Errorf("SteamVR restarted: %+v", s.Marks)
	}
}

// Sessions saved by an older version get their marks while SteamVR still has its logs.
func TestMarksAddedLater(t *testing.T) {
	t.Setenv("LOCALAPPDATA", t.TempDir())
	t.Setenv("HOME", t.TempDir())
	x := session(60) + at(61, "Connection inactive at 61")
	old := finish(parse(x).Sessions[0], nil)
	old.Windows[2].PC, old.Marks = &Load{GPU: 7}, nil
	a := &App{saved: []*Session{old}, parser: parse(x)}
	a.games.runs = []run{{"5", "One", base.Add(-time.Minute), base.Add(30 * time.Second)}}
	a.keepFinished(false)
	if s := a.saved[0]; len(a.saved) != 1 || s.Game != "One" || len(s.Marks) != 1 || s.Windows[2].PC == nil {
		t.Fatalf("%+v", s)
	}
	a.games = Games{}
	if d := a.complete(a.parser.Sessions[0]); d.Game != "One" || len(d.Marks) != 1 {
		t.Errorf("lost once SteamVR's log is gone: %q %+v", d.Game, d.Marks)
	}
}

// A single burst weighs too much in a minute to change the bitrate for.
func TestShortStream(t *testing.T) {
	for secs, tips := range map[int]int{60: 0, 600: 1} {
		x := session(secs)
		for s := 30; s <= secs; s += 15 {
			w := at(float64(s), "[ProblemAttribution] 1800 frames, outcomes:")
			x = strings.Replace(x, w, at(float64(s), "[ProblemAttribution] 1800 frames, outcomes: NotEncoded 40")+at(float64(s), "[ProblemAttribution]   NotEncoded (40) with: Holdoff 40"), 1)
		}
		s := finish(parse(x + at(float64(secs), "Link BW: Est 210.0 Mbit/s (auto: 0)") + at(float64(secs)+1, "Connection inactive at 1")).Sessions[0], nil)
		if s.Verdict != "minor" || len(s.Advice) != tips {
			t.Errorf("%d s: %s %+v", secs, s.Verdict, s.Advice)
		}
	}
}
