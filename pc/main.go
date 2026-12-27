// Wi-Fi Congestion for PC: explains stutters when streaming to a Steam Frame, from the PC's side.
//
// It reads SteamVR's own streaming log and notes how busy the PC is. It listens on this PC only,
// changes nothing, and sends nothing anywhere.
package main

import (
	"bytes"
	"context"
	_ "embed"
	"encoding/json"
	"fmt"
	"io"
	"math"
	"net"
	"net/http"
	"os"
	"os/exec"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

const (
	appName = "Wi-Fi Congestion for PC"
	version = "1.10.0"
	port    = 47814
	keep    = 100 // finished sessions to remember
)

//go:embed page.html
var page []byte

type App struct {
	mu      sync.Mutex
	parser  *Parser
	path    string
	pos     int64
	head    []byte // first line of the log, to notice when SteamVR starts a new one
	part    []byte
	loads   []Load
	drops   []time.Time // when the adapter's own link went down
	saved   []*Session
	smi     [3]float64 // GPU %, graphics memory %, temperature
	smiAt   time.Time
	viewers int
	leave   time.Time // when to quit if no window comes back
	quit    chan struct{}
	games   Games
	frames  Frames // the game's frame times
	sizes   Sizes
	recs    []*Recording // opened headset recordings, newest first
	quiet   bool         // started by SteamVR, with no window opened since
	vrSeen  time.Time    // when SteamVR was last found running
	stored  time.Time    // when a running stream was last written to disk

	autoMu      sync.Mutex
	auto        string // whether the app starts with SteamVR: on, off, missing or unknown
	autoProblem string
	asked       bool

	updates   Updates
	linked    bool             // the headset app answered over the adapter
	fetched   map[int64]string // what was last taken of each recording; only fetchLoop uses it
	fetchDone chan struct{}
	once      sync.Once
}

func (a *App) findLog() string {
	var best string
	var newest time.Time
	for _, d := range steamDirs() {
		p := filepath.Join(d, "logs", "driver_vrlink.txt")
		if st, err := os.Stat(p); err == nil && st.ModTime().After(newest) {
			best, newest = p, st.ModTime()
		}
	}
	return best
}

// eachLine hands over the whole lines, and returns the start of one that isn't finished yet.
func eachLine(data []byte, use func(string)) []byte {
	for {
		i := bytes.IndexByte(data, '\n')
		if i < 0 {
			return append([]byte(nil), data...)
		}
		use(string(data[:i]))
		data = data[i+1:]
	}
}

func feed(p *Parser, data []byte) []byte { return eachLine(data, p.Line) }

// poll reads whatever SteamVR has added since last time.
func (a *App) poll() {
	path := a.findLog()
	if path == "" {
		return
	}
	f, err := openShared(path)
	if err != nil {
		return
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return
	}
	head := make([]byte, min(st.Size(), 160))
	if _, err := io.ReadFull(f, head); err != nil {
		return
	}
	a.mu.Lock()
	defer a.mu.Unlock()
	a.games.read(filepath.Join(filepath.Dir(path), "vrserver.txt"))
	a.sizes.read(filepath.Join(filepath.Dir(path), "vrcompositor.txt"))
	if path != a.path || st.Size() < a.pos || !bytes.HasPrefix(head, a.head) {
		a.keepFinished(true)
		a.parser, a.pos, a.part, a.path = &Parser{}, 0, nil, path
	}
	a.head = head
	if st.Size() == a.pos {
		return
	}
	if _, err := f.Seek(a.pos, io.SeekStart); err != nil {
		return
	}
	data, err := io.ReadAll(io.LimitReader(f, 64<<20))
	if err != nil && len(data) == 0 {
		return
	}
	a.pos += int64(len(data))
	a.part = feed(a.parser, append(a.part, data...))
	a.keepFinished(false)
}

func (a *App) file() string { return filepath.Join(dataDir(), "sessions.json") }

func (a *App) load() {
	b, err := os.ReadFile(a.file())
	if err == nil {
		json.Unmarshal(b, &a.saved)
		for _, s := range a.saved {
			score(s)
		}
	}
}

// keepFinished stores sessions that have ended, because SteamVR throws its old logs away.
func (a *App) keepFinished(all bool) {
	changed := false
	for _, o := range a.saved { // saved by an older version
		if o.Res == "" {
			o.Res = a.sizes.of(o)
			changed = changed || o.Res != ""
		}
	}
	var ended []*Session
	for _, s := range a.parser.Sessions {
		if s.Live && !all {
			continue
		}
		s.Live = false
		if done := a.complete(s); done.Frames > 0 {
			ended = append(ended, done)
		}
	}
	for _, done := range ended {
		done.Loads = nil // each window already holds the readings that matter
		have := false
		for i, o := range a.saved {
			if o.When.Equal(done.When) {
				have = true
				// It went on after a dropout, or an older version saved it and knew less.
				if math.Abs(done.Secs-o.Secs) > 0.5 || (o.Game == "" && done.Game != "") || len(done.Marks) > len(o.Marks) {
					a.saved[i], changed = done, true
				}
			}
		}
		if !have {
			a.saved, changed = append(a.saved, done), true
		}
	}
	if !changed {
		return
	}
	sort.Slice(a.saved, func(i, j int) bool { return a.saved[i].When.After(a.saved[j].When) })
	if len(a.saved) > keep {
		a.saved = a.saved[:keep]
	}
	a.write(a.saved)
}

func (a *App) write(list []*Session) {
	b, err := json.Marshal(list)
	if err != nil || os.MkdirAll(dataDir(), 0o755) != nil {
		return
	}
	if os.WriteFile(a.file()+".tmp", b, 0o600) == nil {
		os.Rename(a.file()+".tmp", a.file())
	}
}

// saveLive writes a stream that is still running, in case Windows or SteamVR stops the app without
// warning. When the app opens again, complete() puts the PC readings back.
func (a *App) saveLive() {
	list := a.saved
	for _, s := range a.parser.Sessions {
		if !s.Live {
			continue
		}
		d := a.complete(s)
		d.Live, d.Loads = false, nil
		if d.Frames == 0 {
			continue
		}
		next := []*Session{d}
		for _, o := range list {
			if !o.When.Equal(d.When) {
				next = append(next, o)
			}
		}
		list = next
	}
	a.write(list)
}

// complete adds up a session. If the app was closed and opened again partway through the stream,
// it keeps the PC readings saved the first time. They are matched by the clock, because the session
// they were saved in may have started earlier.
func (a *App) complete(s *Session) *Session {
	d := finish(s, a.loads)
	var pace *Pace
	for _, o := range a.saved {
		shift := o.When.Sub(d.When).Seconds()
		if shift > d.Secs || shift+o.Secs < 0 {
			continue
		}
		if o.When.Equal(d.When) {
			pace = o.Pace
		}
		for i := range d.Windows {
			for _, w := range o.Windows {
				if math.Abs(w.T+shift-d.Windows[i].T) < 1 {
					d.Windows[i].Game = w.Game
				}
				if d.Windows[i].PC == nil && w.PC != nil && math.Abs(w.T+shift-d.Windows[i].T) < 1 {
					d.Windows[i].PC = w.PC
				}
			}
		}
		for i := range d.Hiccups {
			for _, h := range o.Hiccups {
				if math.Abs(h.T+shift-d.Hiccups[i].T) < 0.1 {
					if d.Hiccups[i].PC == nil {
						d.Hiccups[i].PC = h.PC
					}
					d.Hiccups[i].Game = h.Game
					d.Hiccups[i].Adapter = d.Hiccups[i].Adapter || h.Adapter
				}
			}
		}
	}
	a.games.mark(d)
	d.Res = a.sizes.of(d)
	for _, o := range a.saved {
		if !o.When.Equal(d.When) {
			continue
		}
		d.Note, d.Feel = o.Note, o.Feel
		if d.Game == "" && o.Game != "" { // SteamVR's other logs may be gone by now
			d.Game, d.Marks = o.Game, o.Marks
		}
		if d.Res == "" {
			d.Res = o.Res
		}
	}
	markDrops(d, a.drops)
	a.frames.pace(d, pace)
	rest(d)
	score(d)
	return d
}

// markDrops notes which lost connections came with the adapter's own link going down. SteamVR can
// take a few seconds to notice.
func markDrops(s *Session, drops []time.Time) {
	for i := range s.Hiccups {
		h := &s.Hiccups[i]
		if h.Kind != "lost" {
			continue
		}
		for _, t := range drops {
			if at := t.Sub(s.When).Seconds(); at > h.T-10 && at < h.T+h.Ms/1000 {
				h.Adapter = true
			}
		}
	}
}

// all lists every known session, newest first.
func (a *App) all() []*Session {
	out := []*Session{}
	live := map[int64]bool{}
	for _, s := range a.parser.Sessions {
		if s.Live {
			out = append(out, a.complete(s))
			live[s.When.UnixMilli()] = true
		}
	}
	for _, s := range a.saved {
		if !live[s.When.UnixMilli()] { // the part saved before the app was closed and opened again
			out = append(out, s)
		}
	}
	sort.SliceStable(out, func(i, j int) bool { return out[i].When.After(out[j].When) })
	return out
}

func (a *App) streaming() bool {
	n := len(a.parser.Sessions)
	return n > 0 && a.parser.Sessions[n-1].Live && time.Since(a.parser.last) < 2*time.Minute
}

func brief(s *Session) *Brief {
	b := &Brief{When: s.When, Secs: s.Secs, BadPct: badPct(s), Per10: per10(s), Bitrate: s.Bitrate, Game: s.Game, Res: s.Res, Note: s.Note, Feel: s.Feel}
	if len(s.Causes) > 0 {
		b.Cause = s.Causes[0].Cause
	}
	if s.Pace != nil {
		b.FPS = s.Pace.FPS
	}
	return b
}

// watchGPU keeps one nvidia-smi running, which is lighter than starting it again and again.
func (a *App) watchGPU(ctx context.Context) {
	path := smiPath()
	for path != "" && ctx.Err() == nil {
		c := exec.CommandContext(ctx, path, "--query-gpu=utilization.gpu,memory.used,memory.total,temperature.gpu", "--format=csv,noheader,nounits", "-l", "2")
		hide(c)
		out, err := c.StdoutPipe()
		if err != nil || c.Start() != nil {
			return
		}
		buf, line := make([]byte, 256), ""
		for {
			n, err := out.Read(buf)
			line += string(buf[:n])
			for {
				l, rest, ok := strings.Cut(line, "\n")
				if !ok {
					break
				}
				line = rest
				if v, ok := parseSMI(l); ok {
					a.mu.Lock()
					a.smi, a.smiAt = v, time.Now()
					a.mu.Unlock()
				}
			}
			if err != nil {
				break
			}
		}
		c.Wait()
		select {
		case <-ctx.Done():
		case <-time.After(30 * time.Second):
		}
	}
}

func parseSMI(l string) (v [3]float64, ok bool) {
	f := strings.Split(l, ",")
	if len(f) != 4 {
		return
	}
	var n [4]float64
	for i := range f {
		x, err := strconv.ParseFloat(strings.TrimSpace(f[i]), 64)
		if err != nil {
			return
		}
		n[i] = x
	}
	if n[2] <= 0 {
		return
	}
	return [3]float64{n[0], math.Round(100 * n[1] / n[2]), n[3]}, true
}

func (a *App) run() {
	idle, total, _ := cpuTimes()
	joined := false
	for {
		a.poll()
		time.Sleep(time.Second)
		a.mu.Lock()
		recent := time.Since(a.parser.last) < 2*time.Minute // a stream, or a gap in one
		a.mu.Unlock()
		if recent {
			now := onAdapter()
			if joined && !now {
				a.mu.Lock()
				a.drops = append(a.drops[max(0, len(a.drops)-99):], time.Now())
				a.mu.Unlock()
			}
			joined = now
		} else {
			joined = false
		}
		l := Load{CPU: -1, RAM: math.Round(memoryUsed()), GPU: -1, VRAM: -1, GPUTemp: -1, at: time.Now()}
		if i, t, ok := cpuTimes(); ok && t > total {
			l.CPU = math.Round(100 * (1 - float64(i-idle)/float64(t-total)))
			idle, total = i, t
		}
		a.mu.Lock()
		if time.Since(a.smiAt) < 5*time.Second {
			l.GPU, l.VRAM, l.GPUTemp = a.smi[0], a.smi[1], a.smi[2]
		}
		if a.streaming() {
			a.loads = append(a.loads, l)
			if len(a.loads) > 6*3600 {
				a.loads = a.loads[3600:]
			}
			if time.Since(a.stored) > time.Minute {
				a.stored = time.Now()
				a.saveLive()
			}
		} else if len(a.loads) > 0 && time.Since(a.loads[len(a.loads)-1].at) > 5*time.Minute {
			a.loads, a.frames = nil, Frames{}
		}
		// Started by SteamVR: stay, without a window, for as long as SteamVR runs. Its last lines in
		// the log come just as it closes, so wait a few seconds more.
		if a.quiet && a.viewers == 0 && time.Since(a.vrSeen) > 2*time.Second && vrRunning() {
			a.vrSeen = time.Now()
			a.leave = a.vrSeen.Add(8 * time.Second)
		}
		// Closing the window quits, even during a stream. If the window lost touch but is still there,
		// the browser has put it to sleep, so carry on.
		if a.viewers == 0 && !a.quiet && time.Now().After(a.leave) && windowOpen() {
			a.leave = time.Now().Add(4 * time.Second)
		}
		if a.viewers == 0 && time.Now().After(a.leave) {
			a.mu.Unlock()
			a.stop()
			return
		}
		a.mu.Unlock()
	}
}

// later moves a time to at least d from now.
func later(t time.Time, d time.Duration) time.Time {
	if n := time.Now().Add(d); n.After(t) {
		return n
	}
	return t
}

func (a *App) stop() { a.once.Do(func() { close(a.quit) }) }

func (a *App) state(pick string) any {
	a.mu.Lock()
	defer a.mu.Unlock()
	list := a.all()
	type item struct {
		*Brief
		ID      string `json:"id"`
		Live    bool   `json:"live"`
		Verdict string `json:"verdict"`
	}
	items := []item{}
	var cur *Session
	for i, s := range list {
		id := strconv.FormatInt(s.When.UnixMilli(), 10)
		items = append(items, item{brief(s), id, s.Live, s.Verdict})
		if id == pick || (pick == "" && i == 0) {
			c := *s
			c.Loads = nil
			if r := a.match(s); r != nil {
				c.Windows, c.Hiccups = append([]Window{}, s.Windows...), append([]Hiccup{}, s.Hiccups...)
				c.Advice = append([]Advice{}, s.Advice...)
				c.Headset = r.lay(&c)
				headsetAdvice(&c, c.Headset)
			}
			cur = &c
		}
	}
	game := ""
	if cur != nil {
		game = cur.Game
	}
	return map[string]any{"rates": rates(list, game), "app": appName, "version": version, "log": a.path != "", "streaming": a.streaming(),
		"sessions": items, "session": cur, "feltMs": feltMs, "roughPct": roughPct, "auto": a.auto, "autoProblem": a.autoProblem, "linked": a.linked, "updates": a.updates}
}

// edit changes what the user said about a finished session, and saves it.
func (a *App) edit(id string, change func(*Session)) bool {
	a.mu.Lock()
	defer a.mu.Unlock()
	for _, s := range a.saved {
		if strconv.FormatInt(s.When.UnixMilli(), 10) == id {
			change(s)
			a.saveLive()
			return true
		}
	}
	return false
}

func (a *App) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	// Refuse other websites that try to reach this program through the browser.
	host := fmt.Sprintf("127.0.0.1:%d", port)
	if o := r.Header.Get("Origin"); r.Host != host || (o != "" && o != "http://"+host) {
		http.Error(w, "forbidden", http.StatusForbidden)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	send := func(v any) {
		w.Header().Set("Content-Type", "application/json")
		json.NewEncoder(w).Encode(v)
	}
	switch r.Method + " " + r.URL.Path {
	case "GET /":
		w.Header().Set("Content-Type", "text/html; charset=utf-8")
		w.Header().Set("Content-Security-Policy", "default-src 'self' 'unsafe-inline'; img-src data:")
		w.Write(page)
	case "GET /ping": // the app was started again, so a window is on its way
		a.mu.Lock()
		a.leave = later(a.leave, 2*time.Minute)
		a.mu.Unlock()
		send(map[string]string{"app": appName})
	case "GET /state":
		send(a.state(r.URL.Query().Get("id")))
	case "GET /live": // stays open while the window does, even when Windows slows the window down
		f, ok := w.(http.Flusher)
		if !ok {
			return
		}
		w.Header().Set("Content-Type", "text/event-stream")
		io.WriteString(w, ": hello\n\n")
		f.Flush()
		a.view(1)
		defer a.view(-1)
		t := time.NewTicker(20 * time.Second)
		defer t.Stop()
		for {
			select {
			case <-r.Context().Done():
				return
			case <-a.quit:
				return
			case <-t.C:
				io.WriteString(w, ": still here\n\n")
				f.Flush()
			}
		}
	case "POST /open": // a log file chosen by hand
		data, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 64<<20))
		if err != nil {
			http.Error(w, "too big", http.StatusRequestEntityTooLarge)
			return
		}
		if bytes.HasPrefix(bytes.TrimSpace(data), []byte("{")) { // from the headset app
			rec, err := readRecording(data)
			if err != nil {
				send(map[string]string{"problem": map[bool]string{true: "That isn't a recording from the headset app.",
					false: "That recording is from a newer headset app. Update this app first."}[err == errNotRecording]})
				return
			}
			a.mu.Lock()
			s := a.addRecording(data, rec)
			a.mu.Unlock()
			if s == nil {
				send(map[string]any{"noMatch": true, "from": rec.start(), "to": rec.start().Add(time.Duration(rec.secs()) * time.Second)})
				return
			}
			send(map[string]string{"id": strconv.FormatInt(s.When.UnixMilli(), 10)})
			return
		}
		p := &Parser{}
		feed(p, append(data, '\n'))
		out := []*Session{}
		for i := len(p.Sessions) - 1; i >= 0; i-- {
			p.Sessions[i].Live = false
			if s := finish(p.Sessions[i], nil); s.Frames > 0 {
				out = append(out, s)
			}
		}
		send(map[string]any{"sessions": out})
	case "POST /note", "POST /feel/good", "POST /feel/bad", "POST /feel/none":
		b, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 2000))
		if err != nil {
			http.Error(w, "too long", http.StatusRequestEntityTooLarge)
			return
		}
		id, feel := r.URL.Query().Get("id"), strings.TrimPrefix(r.URL.Path, "/feel/")
		if !a.edit(id, func(s *Session) {
			if r.URL.Path == "/note" {
				s.Note = tidy(string(b))
			} else {
				s.Feel = strings.TrimSuffix(feel, "none")
			}
		}) {
			http.NotFound(w, r)
			return
		}
		send(true)
	case "POST /autostart/on", "POST /autostart/off":
		a.autostart(strings.TrimPrefix(r.URL.Path, "/autostart/"))
		send(a.state(r.URL.Query().Get("id")))
	case "POST /updates/on", "POST /updates/off":
		a.setUpdates(strings.HasSuffix(r.URL.Path, "/on"))
		send(a.state(r.URL.Query().Get("id")))
	case "POST /quit":
		send(true)
		a.stop()
	default:
		http.NotFound(w, r)
	}
}

func (a *App) view(n int) {
	a.mu.Lock()
	a.viewers += n
	a.quiet = false // from here on, closing the window quits
	if n > 0 && a.auto == "" && !a.asked {
		a.asked = true
		go a.autostart("status")
	}
	if n > 0 {
		go a.checkUpdates()
	}
	if a.viewers == 0 { // closed, or only reloading: wait a moment to see
		a.leave = time.Now().Add(4 * time.Second)
	}
	a.mu.Unlock()
}

func alreadyRunning(url string) bool {
	c := http.Client{Timeout: 2 * time.Second}
	r, err := c.Get(url + "ping")
	if err != nil {
		return false
	}
	defer r.Body.Close()
	var v struct{ App string }
	return json.NewDecoder(io.LimitReader(r.Body, 1000)).Decode(&v) == nil && v.App == appName
}

func main() {
	arg := ""
	if len(os.Args) > 1 {
		arg = os.Args[1]
	}
	if arg == helper && len(os.Args) == 3 {
		os.Exit(steamVRList(os.Args[2]))
	}
	if arg == framesHelper {
		os.Exit(steamVRFrames(closed(os.Stdin), os.Stdout))
	}
	show := arg != "--no-window" && arg != quietly
	url := fmt.Sprintf("http://127.0.0.1:%d/", port)
	l, err := net.Listen("tcp", fmt.Sprintf("127.0.0.1:%d", port))
	if err != nil {
		if alreadyRunning(url) {
			if show {
				openWindow(url)
			}
			return
		}
		if arg == quietly {
			return
		}
		showError("Another program is using the connection this app needs (port " + strconv.Itoa(port) + "). Restart your PC and try again.")
		return
	}
	a := &App{parser: &Parser{}, leave: time.Now().Add(2 * time.Minute), quit: make(chan struct{}), quiet: arg == quietly,
		fetched: map[int64]string{}, fetchDone: make(chan struct{})}
	a.load()
	a.loadSettings()
	a.loadRecordings()
	// The session before last is still in SteamVR's previous log.
	for _, d := range steamDirs() {
		if f, err := openShared(filepath.Join(d, "logs", "driver_vrlink.previous.txt")); err == nil {
			data, _ := io.ReadAll(io.LimitReader(f, 64<<20))
			f.Close()
			a.games.read(filepath.Join(d, "logs", "vrserver.previous.txt"))
			a.sizes.read(filepath.Join(d, "logs", "vrcompositor.previous.txt"))
			feed(a.parser, append(data, '\n'))
			a.keepFinished(true)
			a.parser = &Parser{}
			break
		}
	}
	ctx, cancel := context.WithCancel(context.Background())
	defer cancel()
	a.poll()
	go a.run()
	go a.fetchLoop()
	gpuDone := make(chan struct{})
	go func() { a.watchGPU(ctx); close(gpuDone) }()
	framesDone := make(chan struct{})
	go func() { a.watchFrames(ctx); close(framesDone) }()
	srv := &http.Server{Handler: a, ReadHeaderTimeout: 10 * time.Second}
	go srv.Serve(l)
	if show && !openWindow(url) {
		showError("Your browser couldn't be opened. Open this address yourself:\n" + url)
	}
	<-a.quit
	a.poll()
	a.mu.Lock()
	a.keepFinished(true) // a stream that is still going would otherwise lose its PC readings
	a.mu.Unlock()
	select { // take the headset's recording along, if there is one
	case <-a.fetchDone:
	case <-time.After(8 * time.Second):
	}
	cancel() // stop NVIDIA's tool and the second copy too, rather than leave them running
	for _, done := range []chan struct{}{gpuDone, framesDone} {
		select {
		case <-done:
		case <-time.After(3 * time.Second):
		}
	}
	time.Sleep(200 * time.Millisecond)
}
