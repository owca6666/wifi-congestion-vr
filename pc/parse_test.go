package main

import (
	"fmt"
	"math"
	"os"
	"strings"
	"testing"
	"time"
)

func parse(text string) *Parser {
	p := &Parser{}
	for _, l := range strings.Split(text, "\n") {
		p.Line(l)
	}
	return p
}

var base = time.Date(2026, 12, 25, 16, 0, 0, 0, time.Local)

func at(sec float64, msg string) string {
	return base.Add(time.Duration(sec*1000)*time.Millisecond).Format("Mon Jan 02 2006 15:04:05.000") + " [Info] - " + msg + "\n"
}

// session builds a log: a clean stream with extra lines put in.
func session(secs int, extra ...string) string {
	b := at(0, "vrserver 2.19.7 startup with PID=1") + at(0.1, "Using adapter NVIDIA GeForce RTX 4090 (vendor 0x10de) for GPU preference 2.") +
		at(0.2, "driver_vrlink: Display Frequency: 120.004799") + at(1, "Connection active at 1.8")
	for t := 15; t <= secs; t += 15 {
		b += at(float64(t), "[ProblemAttribution] 1800 frames, outcomes:")
		for _, e := range extra {
			if strings.HasPrefix(e, fmt.Sprint(t, "|")) {
				b += at(float64(t), strings.SplitN(e, "|", 2)[1])
			}
		}
	}
	return b
}

func TestRealLog(t *testing.T) {
	path := os.Getenv("REAL_LOG")
	if path == "" {
		t.Skip("set REAL_LOG to a driver_vrlink.txt")
	}
	b, err := os.ReadFile(path)
	if err != nil {
		t.Fatal(err)
	}
	p := parse(string(b))
	if len(p.Sessions) != 1 {
		t.Fatal("sessions", len(p.Sessions))
	}
	s := finish(p.Sessions[0], nil)
	t.Logf("%s %.0fs %v Hz %v Mbit auto=%d ping=%v frames=%d bad=%d felt=%d %s %v", s.GPU, s.Secs, s.Hz, s.Bitrate, s.Auto, s.Ping, s.Frames, s.Bad, s.Felt, s.Verdict, s.Causes)
	for _, w := range s.Windows {
		t.Log(w.T, w.Bad, w.By, w.Cause, w.Also)
	}
	for _, h := range s.Hiccups {
		t.Log(h.T, h.Ms, h.Kind)
	}
	t.Log(s.Advice)
	if len(s.Windows) != 15 || s.Bad != 99 || len(s.Hiccups) != 12 || s.Live || s.Auto != 0 || s.Verdict != "smooth" || len(s.Advice) != 0 {
		t.Fatal("unexpected totals", len(s.Windows), s.Bad, len(s.Hiccups))
	}
}

func TestCauses(t *testing.T) {
	for want, with := range map[string]string{
		"wifi": "Holdoff 20 RetransmitRequested 12 NetworkSlow 18", "game": "AppSlow 20 NetworkSlow 3", "gpu": "RenderGpuSlow 20",
		"encode": "EncodeSlow 20", "headset": "DecodeSlow 20 PreDecodeSlow 4", "unclear": "ClientRxLoss 20 WgpGap 3"} {
		x := strings.Replace(session(60), at(45, "[ProblemAttribution] 1800 frames, outcomes:"),
			at(45, "[ProblemAttribution] 1800 frames, outcomes: DisplayedLate 20 Mispredicted 20")+at(45, "[ProblemAttribution] causes: X 1")+
				at(45, "[ProblemAttribution]   DisplayedLate (20) with: "+with)+at(45, "[ProblemAttribution]   Mispredicted (20) with: AppSlow 20"), 1)
		s := finish(parse(x + at(70, "Connection inactive at 70")).Sessions[0], nil)
		if s.Bad != 20 || s.Windows[2].Cause != want || s.Causes[0].Cause != want {
			t.Errorf("%s: %+v", want, s.Windows[2])
		}
	}
}

func TestHiccups(t *testing.T) {
	x := session(120) + at(60, "THROTTLE EVENT: 44135") + at(60.01, "Bad link event: d=9.5 ms 350.0 mbit/s -> 350.0 mbit/s, ping 1.9 ms, holdoff 1, auto 0") +
		at(2, "Bad link event: d=9 ms 350.0 mbit/s -> 350.0 mbit/s, ping 1.9 ms, holdoff 1, auto 0") +
		at(118, "THROTTLE EVENT: 300614") + at(120, "Connection inactive at 120.0")
	s := finish(parse(x).Sessions[0], nil)
	if len(s.Hiccups) != 1 || s.Hiccups[0].Ms != 44.1 || s.Felt != 0 || s.Auto != 0 {
		t.Fatalf("%+v felt %d", s.Hiccups, s.Felt)
	}
	// the longer format, a bitrate that adapts, and Linux's prefix
	y := at(1, "Connection active at 1") + strings.Replace(at(60, "vrlink: Bad link event: d=83.1 ms 178.7 mbit/s -> 163.5 mbit/s, ping 32.1 ms, holdoff 1, auto 1"), ".000 ", ".000123 ", 1)
	s = finish(parse(y).Sessions[0], nil)
	if len(s.Hiccups) != 1 || s.Auto != 1 || s.Bitrate != 163.5 || !s.Live {
		t.Fatalf("%+v", s)
	}
}

func TestReconnect(t *testing.T) {
	x := session(60) + at(61, "Connection inactive at 61") + at(66, "Connection active at 66") + at(75, "[ProblemAttribution] 900 frames, outcomes:") + at(90, "Connection inactive at 90")
	p := parse(x)
	s := finish(p.Sessions[0], nil)
	if len(p.Sessions) != 1 || len(s.Hiccups) != 1 || s.Hiccups[0].Kind != "lost" || s.Hiccups[0].Ms != 5000 {
		t.Fatalf("%d %+v", len(p.Sessions), s.Hiccups)
	}
	p = parse(x + at(400, "Connection active at 400"))
	if len(p.Sessions) != 2 {
		t.Fatal("a later connection is a new session")
	}
}

// SteamVR closing and opening again is two sessions, however quick it was. The first real one of
// these ended without "Connection inactive", and was taken for a lost connection.
func TestRestart(t *testing.T) {
	again := at(70, "================") + at(70, "vrserver 2.19.7 startup with PID=2") + at(71, "Connection active at 1.3") +
		at(86, "[ProblemAttribution] 1800 frames, outcomes:") + at(100, "Connection inactive at 30")
	for name, c := range map[string]struct {
		close string
		secs  float64
	}{
		"closed":         {at(61, "Connection inactive at 60") + at(62, "SVLServer::Shutdown()"), 60},
		"closed quietly": {at(61, "SVLServer::Shutdown()") + at(61.5, "SVLRoot::Shutdown() complete"), 60},
		"crashed":        {"", 59},
	} {
		p := parse(session(60) + c.close + again)
		if len(p.Sessions) != 2 {
			t.Errorf("%s: %d sessions", name, len(p.Sessions))
			continue
		}
		for i, secs := range []float64{c.secs, 29} {
			if s := finish(p.Sessions[i], nil); s.Live || math.Abs(s.Secs-secs) > 0.01 || len(s.Hiccups) != 0 {
				t.Errorf("%s, session %d: %.2f s, %+v", name, i, s.Secs, s.Hiccups)
			}
		}
	}
}

// Version 1.5.6 saved those two as one. Reading the log again puts that right, and the PC readings
// follow the clock to the session they belong to.
func TestJoinedBefore(t *testing.T) {
	for _, v := range []string{"LOCALAPPDATA", "XDG_CONFIG_HOME", "HOME"} {
		t.Setenv(v, t.TempDir())
	}
	first, second := &Load{GPU: 11}, &Load{GPU: 22}
	joined := &Session{When: base.Add(time.Second), Secs: 99, Frames: 1800, Hiccups: []Hiccup{{T: 69, Ms: 1000, Kind: "lost"}},
		Windows: []Window{{T: 29, Frames: 1800, PC: first}, {T: 85, Frames: 1800, PC: second}}}
	other := &Session{When: base.Add(-time.Hour), Secs: 500, Frames: 9}
	a := &App{saved: []*Session{joined, other}}
	a.parser = parse(session(60) + at(61, "SVLServer::Shutdown()") + at(70, "vrserver 2.19.7 startup with PID=2") + at(71, "Connection active at 1.3") +
		at(80, "[ProblemAttribution] 1000 frames, outcomes:") + at(86, "[ProblemAttribution] 1800 frames, outcomes:") + at(100, "Connection inactive at 30"))
	a.keepFinished(false)
	if len(a.saved) != 3 || a.saved[0].Secs != 29 || a.saved[1].Secs != 60 || a.saved[2] != other {
		t.Fatalf("%d saved", len(a.saved))
	}
	if n, o := a.saved[0], a.saved[1]; len(n.Hiccups)+len(o.Hiccups) != 0 || n.Windows[1].PC != second || o.Windows[1].PC != first {
		t.Errorf("%+v %+v", n, o)
	}
}

// The log of a real unplugging: a pause every 0.3 s as the link fails, and a long one when it is back.
func TestOneDrop(t *testing.T) {
	win, x := at(75, "[ProblemAttribution] 1800 frames, outcomes:"), at(50, "Bad link event: d=90 ms 350.0 mbit/s -> 350.0 mbit/s, ping 2 ms, holdoff 1, auto 0")
	for i := 0; i < 9; i++ {
		x += at(62.8+0.31*float64(i), "THROTTLE EVENT: 300400")
	}
	x += at(66, "Connection inactive at 66") + at(69, "Connection active at 69") + at(69.1, "THROTTLE EVENT: 6300000") + win
	s := finish(parse(strings.Replace(session(120), win, x, 1) + at(130, "Connection inactive at 130")).Sessions[0], nil)
	if s.Felt != 2 || len(s.Hiccups) != 2 || s.Hiccups[1].Kind != "lost" || s.Verdict != "noticeable" {
		t.Errorf("%s, %d felt, %+v", s.Verdict, s.Felt, s.Hiccups)
	}
	if again := foldDrops(s.Hiccups); len(again) != 2 {
		t.Error("folding twice changes it")
	}
}

// When pauses are the problem, a handful of late frames mustn't decide the first tip.
func TestPauseAdvice(t *testing.T) {
	win := at(75, "[ProblemAttribution] 1800 frames, outcomes:")
	few := at(75, "[ProblemAttribution] 1800 frames, outcomes: DisplayedLate 6") + at(75, "[ProblemAttribution]   DisplayedLate (6) with: DecodeSlow 6")
	many := at(75, "[ProblemAttribution] 1800 frames, outcomes: DisplayedLate 900") + at(75, "[ProblemAttribution]   DisplayedLate (900) with: AppSlow 900")
	gap := at(66, "Connection inactive at 66") + at(69, "Connection active at 69")
	pauses := ""
	for i := 0; i < 6; i++ {
		pauses += at(76+float64(i), "Bad link event: d=90 ms 350.0 mbit/s -> 350.0 mbit/s, ping 2 ms, holdoff 1, auto 0")
	}
	down := []time.Time{base.Add(63 * time.Second)}
	for _, c := range []struct {
		name, with string
		drops      []time.Time
		tips       []string
	}{
		{"pauses", few + pauses, nil, []string{"lower bitrate"}}, {"dropped", gap + few + pauses, nil, []string{"connection dropped", "lower bitrate"}},
		{"adapter", gap + few + pauses, down, []string{"adapter lost", "lower bitrate"}}, {"one drop", gap + win, nil, []string{"connection dropped"}},
		{"another time", gap + win, []time.Time{base.Add(30 * time.Second)}, []string{"connection dropped"}}, {"mostly the game", gap + many, down, []string{"ran late", "adapter lost"}},
	} {
		s := finish(parse(strings.Replace(session(120), win, c.with, 1) + at(130, "Connection inactive at 130")).Sessions[0], nil)
		markDrops(s, c.drops)
		score(s)
		ok := len(s.Advice) == len(c.tips)
		for i := range c.tips {
			ok = ok && strings.Contains(s.Advice[i].Title, c.tips[i])
		}
		if !ok {
			t.Errorf("%s: %s %+v", c.name, s.Verdict, s.Advice)
		}
	}
}

func TestLoadAdvice(t *testing.T) {
	x := strings.Replace(session(60), at(45, "[ProblemAttribution] 1800 frames, outcomes:"),
		at(45, "[ProblemAttribution] 1800 frames, outcomes: DisplayedLate 400")+at(45, "[ProblemAttribution]   DisplayedLate (400) with: AppSlow 400"), 1)
	for want, l := range map[string]Load{"memory is full": {VRAM: 99, GPU: 99}, "graphics card can't": {GPU: 99, VRAM: 50}, "processor": {CPU: 96, GPU: 40}, "short of memory": {RAM: 97}, "ran late": {CPU: 20, GPU: 60}} {
		l.at = base.Add(40 * time.Second)
		s := finish(parse(x).Sessions[0], []Load{l})
		if len(s.Advice) == 0 || !strings.Contains(s.Advice[0].Title, want) {
			t.Errorf("%s: %+v", want, s.Advice)
		}
	}
}

func TestJunk(t *testing.T) {
	p := parse("\n\x00\xff garbage\nFri Dec 25 2026 [Info] - x\n" + at(5, "Bad link event: d=1") + at(6, "[ProblemAttribution] 10 frames"))
	if len(p.Sessions) != 0 {
		t.Fatal("made a session out of nothing")
	}
}

// It must be able to say all is well, and still speak up when it isn't.
func TestVerdicts(t *testing.T) {
	win := func(x string, sec, bad int, with string) string {
		return strings.Replace(x, at(float64(sec), "[ProblemAttribution] 1800 frames, outcomes:"), at(float64(sec), fmt.Sprintf("[ProblemAttribution] 1800 frames, outcomes: NotDisplayed %d", bad))+
			at(float64(sec), fmt.Sprintf("[ProblemAttribution]   NotDisplayed (%d) with: %s %d", bad, with, bad)), 1)
	}
	pauses := func(n int, ms float64) (x string) {
		for i := 0; i < n; i++ {
			x += at(20+float64(i)*1140/float64(n), fmt.Sprintf("Bad link event: d=%.1f ms 200.0 mbit/s -> 150.0 mbit/s, ping 3 ms, holdoff 1, auto 1", ms))
		}
		return
	}
	clean := session(1200)
	every := func(bad int) string {
		x := clean
		for s := 30; s <= 1200; s += 15 {
			x = win(x, s, bad, "NetworkSlow")
		}
		return x
	}
	for _, c := range []struct {
		name, log, want string
		advice          int
	}{
		{"perfect", clean, "smooth", 0}, {"many tiny hiccups", clean + pauses(60, 20), "smooth", 0}, {"one loading screen", win(clean, 300, 200, "AppSlow"), "smooth", 0},
		{"half a percent throughout", every(9), "smooth", 0}, {"a pause every 2 min", clean + pauses(10, 90), "minor", 1}, {"1.7% throughout", every(30), "minor", 1},
		{"a pause every 30 s", clean + pauses(40, 90), "noticeable", 1}, {"4% throughout", every(72), "noticeable", 1}, {"a pause every 10 s", clean + pauses(120, 90), "rough", 1}, {"10% throughout", every(180), "rough", 1},
	} {
		s := finish(parse(c.log + at(1210, "Connection inactive at 1210")).Sessions[0], nil)
		if s.Verdict != c.want || len(s.Advice) < c.advice || (c.advice == 0 && len(s.Advice) > 0) {
			t.Errorf("%s: %s, %d tips, %.2f%% bad, %d felt", c.name, s.Verdict, len(s.Advice), badPct(s), s.Felt)
		}
	}
}
