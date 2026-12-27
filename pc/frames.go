package main

import (
	"bufio"
	"context"
	"fmt"
	"io"
	"math"
	"os"
	"os/exec"
	"slices"
	"sort"
	"time"
)

// SteamVR keeps how long the game worked on each frame. Reading that means loading SteamVR's code, so
// a second copy of this program does it, only during a stream. If that copy goes wrong, the recording
// isn't touched. It never starts SteamVR, and leaves when SteamVR closes.
//
// SteamVR also marks frames as dropped, but over Wi-Fi those marks follow the stream, not the game: in
// our tests they came with every pause, even while the game kept up. So they only show which missing
// frames to leave out of the game's own frame rate.

const framesHelper = "--steamvr-frames" // the second copy, which reads frame times until its input closes

const (
	slotSecs  = 0.1  // frames are kept as tenths of a second
	stallMs   = 1000 // SteamVR's time for the first frame after a load is the whole load
	loadSecs  = 1    // a game that draws nothing for this long is loading
	slowTimes = 1.5  // a frame this many times too long surely missed its turn
	pacePts   = 240  // points on the chart
	longMs    = 13   // times between frames that are kept one by one. The rest only need adding up
	fpsFrames = 3000 // frames needed before giving a frame rate, so that 1% of them is enough to go by
	warmUp    = 30   // seconds in which a game that has just started is never quick
)

// slot is a tenth of a second of frames.
type slot struct {
	at             int64 // tenths of a second since 1970
	n, game        int   // frames, and those the game drew
	cpu, gpu       float64
	cpuAll, gpuAll float64
	gaps           int     // frames drawn soon after another
	span           float64 // milliseconds between those, added up
	long           []float32
}

// Work is how the game did around a pause or a rough patch.
type Work struct {
	Ms   float64 `json:"ms"`             // its slowest frame
	By   string  `json:"by,omitempty"`   // what took that long: "cpu" or "gpu"
	Slow int     `json:"slow,omitempty"` // how many times it was slow
}

// Pace is the game's frame times through a session.
type Pace struct {
	Need  float64      `json:"need"` // milliseconds the game has for each frame
	Step  float64      `json:"step"` // seconds between points
	Pts   [][2]float64 `json:"pts"`  // usual and slowest frame in each step, or -1 if there was none
	Loads [][2]float64 `json:"loads,omitempty"`
	Kept  int          `json:"kept"` // pauses while the game kept up
	Late  int          `json:"late"` // pauses while it was slow
	Own   []OwnSlow    `json:"own,omitempty"`
	FPS   *FPS         `json:"fps,omitempty"`
}

// FPS is how many frames the game drew each second, on average and over its slowest 1% of frames.
type FPS struct {
	Avg    float64 `json:"avg"`
	Low    float64 `json:"low"`
	Frames int     `json:"frames"`
}

// OwnSlow is a moment when the game was slow and the stream had no pause.
type OwnSlow struct {
	T float64 `json:"t"`
	Work
}

type Frames struct {
	slots []slot
	drew  float64    // when the game last drew, on SteamVR's clock
	marks int        // frames for which a gap may still be the stream's
	works [4]float64 // how long the game worked on the last few
}

// add takes one frame: when it was, and how long the processor and the graphics card worked on it.
// Both are 0 if the game didn't draw it.
func (f *Frames) add(when, cpu, gpu float64) {
	at, n := int64(math.Floor(when/slotSecs)), len(f.slots)
	if n > 0 && at < f.slots[n-1].at {
		at = f.slots[n-1].at // a clock change
	}
	if n == 0 || f.slots[n-1].at != at {
		if n >= 6*36000 { // six hours
			f.slots = append([]slot{}, f.slots[36000:]...)
		}
		f.slots = append(f.slots, slot{at: at})
	}
	s := &f.slots[len(f.slots)-1]
	s.n++
	if cpu <= 0 || cpu >= stallMs || gpu >= stallMs {
		return
	}
	s.game++
	s.cpu, s.gpu = math.Max(s.cpu, cpu), math.Max(s.gpu, gpu)
	s.cpuAll, s.gpuAll = s.cpuAll+cpu, s.gpuAll+gpu
}

// gap notes how long after the last frame the game drew this one. SteamVR's clock gives that exactly.
// When the stream pauses, SteamVR marks a frame as dropped and leaves a gap just after it. That one is
// only added up, so it can't lower the game's slowest 1%, unless the game was slow there too.
func (f *Frames) gap(at, cpu, gpu float64, dropped bool) {
	f.marks = max(0, f.marks-1)
	if dropped {
		f.marks = 4
	}
	copy(f.works[1:], f.works[:3])
	f.works[0] = math.Max(cpu, gpu)
	if cpu <= 0 || len(f.slots) == 0 {
		return
	}
	ms := (at - f.drew) * 1000
	f.drew = at
	if ms < 0 || ms >= loadSecs*1000 {
		return // the first frame, or a load
	}
	s := &f.slots[len(f.slots)-1]
	s.gaps++
	s.span += ms
	if ms > longMs && (f.marks == 0 || slices.Max(f.works[:]) > ms/slowTimes) {
		s.long = append(s.long, float32(ms))
	}
}

// fps gives the frame rate over some tenths of a second, or nil if there's too little to go by.
func fps(all []slot) *FPS {
	n, span, long := 0, 0.0, []float32{}
	for _, x := range all {
		n, span, long = n+x.gaps, span+x.span, append(long, x.long...)
	}
	if n < fpsFrames || span <= 0 {
		return nil
	}
	slices.Sort(long)
	rest := span // the ordinary frames
	for _, ms := range long {
		rest -= float64(ms)
	}
	k := n / 100
	took := 0.0
	for i := 0; i < k; i++ {
		if j := len(long) - 1 - i; j >= 0 {
			took += float64(long[j])
		} else {
			took += rest / float64(n-len(long))
		}
	}
	return &FPS{Avg: round1(1000 * float64(n) / span), Low: round1(1000 * float64(k) / took), Frames: n}
}

func (s slot) worst() (float64, string) {
	if s.cpu > s.gpu {
		return s.cpu, "cpu"
	}
	return s.gpu, "gpu"
}

// during gives the tenths of a second of one session, with their times in it.
func (f *Frames) during(s *Session) (out []slot, start float64) {
	start = float64(s.When.UnixMilli()) / 1000
	for _, x := range f.slots {
		if t := float64(x.at)*slotSecs - start; t > -slotSecs && t < s.Secs {
			out = append(out, x)
		}
	}
	return
}

// pace works out how the game did in a session, and marks the levels it loaded. It only explains the
// pauses. It never adds one, or makes a result worse.
func (f *Frames) pace(s *Session, old *Pace) {
	all, start := f.during(s)
	if s.Hz <= 0 || (len(all) == 0 && old == nil) {
		return
	}
	at := func(x slot) float64 { return float64(x.at)*slotSecs - start }
	p := &Pace{Need: round1(1000 / s.Hz), Step: math.Max(1, math.Ceil(s.Secs/pacePts))}
	limit := 1000 / s.Hz * slowTimes

	last := -1
	seen := 0 // tenths of a second that were read since the game last drew
	for i, x := range all {
		if x.game == 0 {
			seen++
			continue
		}
		if last >= 0 {
			from, to := at(all[last])+slotSecs, at(x)
			// If the reading stopped instead, nothing is known about the game.
			if to-from >= loadSecs && float64(seen)*slotSecs >= (to-from)/2 {
				p.Loads = append(p.Loads, [2]float64{round1(math.Max(0, from)), round1(to)})
			}
		}
		last, seen = i, 0
	}
	if old != nil {
		loads := append([][2]float64{}, old.Loads...)
		for _, l := range p.Loads {
			known := false
			for _, o := range old.Loads {
				known = known || (l[0] < o[1] && l[1] > o[0])
			}
			if !known {
				loads = append(loads, l)
			}
		}
		p.Loads = loads
	}
	markLoads(s, p.Loads)

	// calm says that nothing else explains a slow frame: no loading, no menu, and the headset is on.
	calm := func(t float64) bool {
		for _, m := range s.Marks {
			if m.resting(t, t) || ((m.Kind == "load" || m.Kind == "menu" || m.Kind == "restart") && t > m.T-1 && t < m.To+1) ||
				(m.Kind == "quit" && math.Abs(t-m.T) < 5) {
				return false
			}
		}
		return true
	}
	work := func(from, to float64) *Work {
		w, slow, any := Work{}, math.Inf(-1), false
		first := sort.Search(len(all), func(i int) bool { return at(all[i])+slotSecs > from })
		for _, x := range all[first:] {
			t := at(x)
			if t >= to {
				break
			}
			if x.game == 0 {
				continue
			}
			any = true
			ms, by := x.worst()
			if ms > w.Ms {
				w.Ms, w.By = ms, by
			}
			if ms > limit {
				if t-slow > 0.5 {
					w.Slow++
				}
				slow = t
			}
		}
		if !any {
			return nil
		}
		w.Ms = round1(w.Ms)
		return &w
	}
	for i := range s.Windows {
		if w := &s.Windows[i]; w.Bad > 0 {
			if g := work(w.T-w.Len, w.T); g != nil {
				w.Game = g
			}
		}
	}
	prev := math.Inf(-1)
	for i := range s.Hiccups {
		h := &s.Hiccups[i]
		if g := work(h.T-0.35, h.T+0.05); g != nil {
			h.Game = g
		}
		// SteamVR can note one pause two or three times.
		if h.Game != nil && h.Kind == "hiccup" && calm(h.T) && h.T-prev > 0.05 {
			prev = h.T
			if h.Game.Slow > 0 {
				p.Late++
			} else {
				p.Kept++
			}
		}
	}

	starting := func(t float64) bool {
		for _, m := range s.Marks {
			if m.Kind == "start" && t > m.T-slotSecs && t < m.T+warmUp {
				return true
			}
		}
		return false
	}
	playing := []slot{}
	slow := math.Inf(-1)
	for _, x := range all {
		t := at(x)
		if x.gaps > 0 && calm(t) && !starting(t) {
			playing = append(playing, x)
		}
		ms, by := x.worst()
		if ms <= limit || !calm(t) {
			continue
		}
		stuttered := starting(t)
		for _, h := range s.Hiccups {
			stuttered = stuttered || (h.Kind != "encoder" && math.Abs(h.T-t) < 0.5)
		}
		if stuttered {
			continue
		}
		if n := len(p.Own); t-slow <= 0.5 && n > 0 {
			if ms > p.Own[n-1].Ms {
				p.Own[n-1] = OwnSlow{round1(math.Max(0, t)), Work{Ms: round1(ms), By: by}}
			}
		} else {
			p.Own = append(p.Own, OwnSlow{round1(math.Max(0, t)), Work{Ms: round1(ms), By: by}})
		}
		slow = t
	}
	p.FPS = fps(playing)

	sums := make([]slot, int(s.Secs/p.Step)+1)
	for _, x := range all {
		b := &sums[max(0, min(len(sums)-1, int(at(x)/p.Step)))]
		b.game += x.game
		b.cpuAll, b.gpuAll = b.cpuAll+x.cpuAll, b.gpuAll+x.gpuAll
		b.cpu, b.gpu = math.Max(b.cpu, x.cpu), math.Max(b.gpu, x.gpu)
	}
	for i, b := range sums {
		pt := [2]float64{-1, -1}
		if b.game > 0 {
			ms, _ := b.worst()
			pt = [2]float64{round1(math.Max(b.cpuAll, b.gpuAll) / float64(b.game)), round1(ms)}
		} else if old != nil && old.Step > 0 { // the app was closed and opened again partway
			if j := int(float64(i) * p.Step / old.Step); j < len(old.Pts) {
				pt = old.Pts[j]
			}
		}
		p.Pts = append(p.Pts, pt)
	}
	if old != nil { // moments from before the app was opened again
		began := math.Inf(1)
		if len(all) > 0 {
			began = at(all[0])
		}
		early := []OwnSlow{}
		for _, o := range old.Own {
			if o.T < began {
				early = append(early, o)
			}
		}
		p.Own = append(early, p.Own...)
		// Two parts can't be added up exactly, so give the longer one.
		before := false
		for i, pt := range old.Pts {
			before = before || (pt[0] >= 0 && float64(i+1)*old.Step < began)
		}
		if before && old.FPS != nil && (p.FPS == nil || p.FPS.Frames < old.FPS.Frames) {
			p.FPS = old.FPS
		}
	}
	if last >= 0 || old != nil {
		s.Pace = p
	}
}

// markLoads adds the loads that SteamVR's log didn't show. One that comes with the headset going into
// standby, or a game starting or closing, isn't a load.
func markLoads(s *Session, loads [][2]float64) {
	for _, l := range loads {
		skip := false
		for _, m := range s.Marks {
			switch m.Kind {
			case "load", "restart", "start", "quit":
				skip = skip || (m.T < l[1] && m.To > l[0])
			case "standby":
				skip = skip || m.resting(l[0], l[1])
			}
		}
		if !skip {
			s.Marks = append(s.Marks, Mark{T: l[0], To: l[1], Kind: "load"})
		}
	}
	sortMarks(s.Marks)
}

// read takes what the second copy writes, until it ends.
func (a *App) readFrames(r io.Reader) (n int) {
	in := bufio.NewScanner(r)
	for in.Scan() {
		var t, cpu, gpu, at float64
		var dropped int
		if k, _ := fmt.Sscan(in.Text(), &t, &cpu, &gpu, &at, &dropped); k != 5 {
			continue
		}
		n++
		a.mu.Lock()
		a.frames.add(t, cpu, gpu)
		a.frames.gap(at, cpu, gpu, dropped > 0)
		a.mu.Unlock()
	}
	return n
}

// watchFrames keeps the second copy running during a stream.
func (a *App) watchFrames(ctx context.Context) {
	wait := time.Duration(0)
	sleep := func(d time.Duration) bool {
		select {
		case <-ctx.Done():
			return false
		case <-time.After(d):
			return true
		}
	}
	on := func() bool {
		a.mu.Lock()
		defer a.mu.Unlock()
		return a.streaming()
	}
	for sleep(time.Second) {
		if !on() || !vrRunning() {
			continue
		}
		exe, err := os.Executable()
		if err != nil {
			return
		}
		run, stop := context.WithCancel(ctx)
		go func() {
			for run.Err() == nil && on() {
				time.Sleep(time.Second)
			}
			stop()
		}()
		n := a.runFrames(run, exe)
		stop()
		// It may have left because SteamVR is closing, so don't hurry back. If it can't read, ask less often.
		wait = min(5*time.Minute, max(10*time.Second, wait*2))
		if n > 0 {
			wait = 10 * time.Second
		}
		if !sleep(wait) {
			return
		}
	}
}

func (a *App) runFrames(ctx context.Context, exe string) int {
	c := exec.CommandContext(ctx, exe, framesHelper)
	hide(c)
	in, err := c.StdinPipe()
	if err != nil {
		return 0
	}
	c.Cancel = in.Close // it says goodbye to SteamVR and leaves
	c.WaitDelay = 2 * time.Second
	out, err := c.StdoutPipe()
	if err != nil || c.Start() != nil {
		return 0
	}
	n := a.readFrames(out)
	in.Close()
	c.Wait()
	return n
}

// closed tells the second copy when the app has gone or wants it to stop.
func closed(r io.Reader) <-chan struct{} {
	c := make(chan struct{})
	go func() { io.Copy(io.Discard, r); close(c) }()
	return c
}
