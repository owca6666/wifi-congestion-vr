package main

import (
	"bytes"
	"io"
	"math"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"
)

// SteamVR's main log says which game is running. Only the game's name is kept, never its folder,
// which can contain the name of the Windows user.

// Mark is something that happened during a session, and may explain a stutter.
type Mark struct {
	T    float64 `json:"t"`
	To   float64 `json:"to"`
	Kind string  `json:"kind"` // "menu", "load", "restart" and "standby" last a while; "start" and "quit" are a game's
	Name string  `json:"name,omitempty"`
}

type run struct {
	pid, name string
	from, to  time.Time // to is zero while the game runs
}

type Games struct {
	runs  []run
	rests []run // when the headset was in standby, as it is when you take it off
	names map[string]string
	log   tail
}

// tail follows a log that SteamVR is still writing.
type tail struct {
	pos        int64
	head, part []byte
}

var (
	gameRe  = regexp.MustCompile(`^StartSceneApplicationTransitionFromProcess\( ?(\d+), (.*), ([^,]*?) ?\)`)
	goneRe  = regexp.MustCompile(`^(?:Process (\d+): .*disconnect|Changing app type for (\d+): .*Transition from VRApplication_(?:OpenXR)?Scene to )`)
	restRe  = regexp.MustCompile(`^0 - (entering|leaving) standby`) // 0 is the headset
	steamRe = regexp.MustCompile(`^steam\.app\.(\d+)$`)
	pathRe  = regexp.MustCompile(`"path"\s+"([^"]+)"`)
	titleRe = regexp.MustCompile(`"name"\s+"([^"]+)"`)
)

func (g *Games) line(l string) {
	at, msg, ok := stamp(l)
	if !ok {
		return
	}
	if x, m := restRe.FindStringSubmatch(msg), len(g.rests)-1; x != nil || startRe.MatchString(msg) {
		resting := m >= 0 && g.rests[m].to.IsZero()
		if x != nil && x[1] == "entering" && !resting {
			g.rests = append(g.rests[max(0, len(g.rests)-499):], run{from: at})
		} else if (x == nil || x[1] == "leaving") && resting {
			g.rests[m].to = at
		}
	}
	n := len(g.runs) - 1
	open := n >= 0 && g.runs[n].to.IsZero()
	if x := gameRe.FindStringSubmatch(msg); x != nil {
		if open && g.runs[n].pid == x[1] {
			return
		}
		if open {
			g.runs[n].to = at
		}
		name := g.name(x[3], x[2])
		if name == "" {
			return
		}
		// Games often connect two or three times as they start. That is one start.
		if n >= 0 && g.runs[n].name == name && at.Sub(g.runs[n].to) < 5*time.Second {
			g.runs[n].pid, g.runs[n].to = x[1], time.Time{}
			return
		}
		g.runs = append(g.runs[max(0, len(g.runs)-199):], run{pid: x[1], name: name, from: at})
	} else if x := goneRe.FindStringSubmatch(msg); open && x != nil && x[1]+x[2] == g.runs[n].pid {
		g.runs[n].to = at
	} else if open && startRe.MatchString(msg) {
		g.runs[n].to = at
	}
}

// name finds what Steam calls the game, or else goes by its program.
func (g *Games) name(key, exe string) string {
	if n, ok := g.names[key+exe]; ok {
		return n
	}
	n := strings.TrimSpace(exe[strings.LastIndexAny(exe, `\/`)+1:])
	if i := len(n) - 4; i > 0 && strings.EqualFold(n[i:], ".exe") {
		n = n[:i]
	}
	if x := steamRe.FindStringSubmatch(key); x != nil {
		if t := steamTitle(x[1]); t != "" {
			n = t
		}
	}
	if r := []rune(n); len(r) > 60 {
		n = string(r[:60])
	}
	if strings.Contains(key, "steamvr_environments") || strings.EqualFold(n, "steamtours") || key == "steam.app.250820" {
		n = "" // SteamVR's own home, not a game
	}
	if g.names == nil {
		g.names = map[string]string{}
	}
	g.names[key+exe] = n
	return n
}

func steamTitle(id string) string {
	for _, d := range steamDirs() {
		libs := []string{d}
		if b, err := os.ReadFile(filepath.Join(d, "steamapps", "libraryfolders.vdf")); err == nil {
			for _, x := range pathRe.FindAllStringSubmatch(string(b), -1) {
				libs = append(libs, strings.ReplaceAll(x[1], `\\`, `\`))
			}
		}
		for _, l := range libs {
			if b, err := os.ReadFile(filepath.Join(l, "steamapps", "appmanifest_"+id+".acf")); err == nil {
				if x := titleRe.FindStringSubmatch(string(b)); x != nil {
					return x[1]
				}
			}
		}
	}
	return ""
}

func (g *Games) read(path string) { g.log.read(path, g.line) }

// read hands over whatever SteamVR has added to the log since last time.
func (g *tail) read(path string, use func(string)) {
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
	if st.Size() < g.pos || !bytes.HasPrefix(head, g.head) {
		g.pos, g.part = 0, nil // SteamVR started a new log
	}
	g.head = head
	if st.Size() == g.pos {
		return
	}
	if _, err := f.Seek(g.pos, io.SeekStart); err != nil {
		return
	}
	data, _ := io.ReadAll(io.LimitReader(f, 64<<20))
	g.pos += int64(len(data))
	g.part = eachLine(append(g.part, data...), use)
}

// mark notes which game a session was, and when games started and closed during it.
func (g *Games) mark(s *Session) {
	end, played := s.When.Add(time.Duration(s.Secs*float64(time.Second))), map[string]float64{}
	in := func(t time.Time) float64 { return round1(t.Sub(s.When).Seconds()) }
	for _, r := range g.runs {
		to := r.to
		if to.IsZero() || to.After(end) {
			to = end
		}
		if r.from.After(end) || to.Before(s.When) {
			continue
		}
		played[r.name] += to.Sub(s.When).Seconds() - math.Max(0, r.from.Sub(s.When).Seconds())
		if played[r.name] > played[s.Game] || s.Game == "" {
			s.Game = r.name
		}
		if !r.from.Before(s.When) {
			s.Marks = append(s.Marks, Mark{in(r.from), in(r.from), "start", r.name})
		}
		if !r.to.IsZero() && !r.to.After(end) {
			s.Marks = append(s.Marks, Mark{in(r.to), in(r.to), "quit", r.name})
		}
	}
	for _, r := range g.rests {
		to := r.to
		if to.IsZero() || to.After(end) {
			to = end
		}
		if from := math.Max(0, in(r.from)); r.from.Before(end) && to.After(s.When) {
			s.Marks = append(s.Marks, Mark{T: from, To: in(to), Kind: "standby"})
		}
	}
	// With the game closed there is no picture either, but that isn't loading.
	keep := []Mark{}
	for _, m := range s.Marks {
		closing := false
		for _, q := range s.Marks {
			closing = closing || (m.Kind == "load" && q.Kind == "quit" && math.Abs(m.T-q.T) < 2)
		}
		if !closing {
			keep = append(keep, m)
		}
	}
	sortMarks(keep)
	s.Marks = keep
}

func sortMarks(m []Mark) {
	sort.SliceStable(m, func(i, j int) bool { return m[i].T < m[j].T })
}
