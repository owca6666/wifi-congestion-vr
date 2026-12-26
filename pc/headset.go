package main

import (
	"encoding/json"
	"errors"
	"math"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"time"
)

// Recording is a file saved by the stutter recorder on the headset. It holds readings once a second.
type Recording struct {
	Kind    string       `json:"kind"`
	Format  int          `json:"format"`
	When    float64      `json:"when"` // seconds since 1970, by the headset's clock
	Source  string       `json:"source"`
	Channel int          `json:"channel"`
	Rows    [][]*float64 `json:"rows"` // columns below
	Faults  []Fault      `json:"faults"`
	Moments []HMoment    `json:"moments"`
}

const (
	rT = iota
	rSpeed
	rSignal
	rScan
	rGap
	rOthers
	rLoad
	rHot
	rowLen
)

type Fault struct {
	T    float64 `json:"t"`
	Kind string  `json:"kind"`
}

type HMoment struct {
	T     float64 `json:"t"`
	Secs  float64 `json:"secs"`
	Cause string  `json:"cause"`
	Sure  bool    `json:"sure"`
}

// At is what the headset saw around one moment. Missing readings are nil.
type At struct {
	Signal *float64 `json:"signal"`
	Others *float64 `json:"others"`
	Cause  string   `json:"cause"` // empty if nothing stood out
}

// Headset is a recording laid over one PC session, in that session's seconds.
type Headset struct {
	From    float64      `json:"from"`
	To      float64      `json:"to"`
	Shift   float64      `json:"shift"`   // how far the headset's clock was moved
	Matched int          `json:"matched"` // hiccups both sides noticed, if the clocks were lined up by them
	Source  string       `json:"source"`
	Channel int          `json:"channel"`
	Step    float64      `json:"step"`
	Bins    [][]*float64 `json:"bins"` // signal, others on the channel, scanning
	Moments []HMoment    `json:"moments"`
	Reasons []Share      `json:"reasons"` // what the headset saw at the rough Wi-Fi moments
	Rough   int          `json:"rough"`   // how many rough Wi-Fi moments fell inside the recording
	usual   At
}

var errNotRecording = errors.New("not a headset recording")

var hCauses = map[string]bool{"scan": true, "weak": true, "busy": true, "download": true, "decoder": true, "hot": true, "loss": true, "pc": true, "unknown": true}

func readRecording(b []byte) (*Recording, error) {
	var r Recording
	if json.Unmarshal(b, &r) != nil || r.Kind != "wifi-congestion-recording" || len(r.Rows) == 0 || r.When < 1e9 || r.When > 1e10 {
		return nil, errNotRecording
	}
	if r.Format != 1 {
		return nil, errors.New("newer format")
	}
	last := -1.0
	for _, row := range r.Rows {
		if len(row) != rowLen || row[rT] == nil || *row[rT] < last || *row[rT] > 1e6 {
			return nil, errNotRecording
		}
		last = *row[rT]
	}
	keep := r.Moments[:0]
	for _, m := range r.Moments {
		if hCauses[m.Cause] {
			keep = append(keep, m)
		}
	}
	r.Moments = keep
	return &r, nil
}

func (r *Recording) start() time.Time { return time.UnixMilli(int64(r.When * 1000)) }
func (r *Recording) secs() float64    { return *r.Rows[len(r.Rows)-1][rT] }

// overlap says how many seconds of the session the recording covers.
func (r *Recording) overlap(s *Session) float64 {
	from := r.start().Sub(s.When).Seconds()
	return math.Min(s.Secs, from+r.secs()) - math.Max(0, from)
}

// lineUp finds how far apart the two clocks are, from hiccups that both sides wrote down.
// It answers 0 unless the match is clear.
func lineUp(pc, headset []float64) (float64, int) {
	if len(pc) < 4 || len(headset) < 4 {
		return 0, 0
	}
	score := func(shift float64) int {
		n := 0
		for _, p := range pc {
			i := sort.SearchFloat64s(headset, p-shift-0.4)
			if i < len(headset) && headset[i] <= p-shift+0.4 {
				n++
			}
		}
		return n
	}
	best, at, all := 0, 0.0, []int{}
	for i := 0; i <= 120; i++ { // up to 30 seconds either way, nearest first
		for _, shift := range []float64{float64(i) / 4, -float64(i) / 4} {
			n := score(shift)
			all = append(all, n)
			if n > best {
				best, at = n, shift
			}
		}
	}
	sort.Ints(all)
	chance := all[len(all)/2]
	if best < 4 || best*2 < min(len(pc), len(headset)) || best < 3*max(1, chance) {
		return 0, 0
	}
	// The middle of the matching pairs is more exact than the quarter-second steps.
	var d []float64
	for _, p := range pc {
		i := sort.SearchFloat64s(headset, p-at-0.4)
		if i < len(headset) && headset[i] <= p-at+0.4 {
			d = append(d, p-headset[i])
		}
	}
	sort.Float64s(d)
	return math.Round(d[len(d)/2]*100) / 100, best
}

func ptr(f float64) *float64 { return &f }

// lay puts the recording on the session's timeline and works out what the headset saw at each rough moment.
func (r *Recording) lay(s *Session) *Headset {
	from := r.start().Sub(s.When).Seconds()
	var ours, theirs []float64
	for _, h := range s.Hiccups {
		if h.Kind == "hiccup" && h.T >= from-30 && h.T <= from+r.secs()+30 {
			ours = append(ours, h.T)
		}
	}
	for _, f := range r.Faults {
		if f.Kind == "retry" || f.Kind == "abort" || f.Kind == "dropped" {
			if n := len(theirs); n == 0 || f.T+from-theirs[n-1] > 0.3 { // one hiccup makes several lines
				theirs = append(theirs, f.T+from)
			}
		}
	}
	h := &Headset{Source: r.Source, Channel: r.Channel, Moments: []HMoment{}, Reasons: []Share{}}
	h.Shift, h.Matched = lineUp(ours, theirs)
	from += h.Shift
	h.From, h.To = math.Max(0, from), math.Min(s.Secs, from+r.secs())
	for _, m := range r.Moments {
		if m.T += from; m.T+m.Secs >= 0 && m.T <= s.Secs {
			h.Moments = append(h.Moments, m)
		}
	}
	middle := func(col int) *float64 {
		var v []float64
		for _, row := range r.Rows {
			if row[col] != nil && row[rSpeed] != nil && *row[rSpeed] >= 10 {
				v = append(v, *row[col])
			}
		}
		if len(v) == 0 {
			return nil
		}
		sort.Float64s(v)
		return ptr(v[len(v)/2])
	}
	h.usual.Signal, h.usual.Others = middle(rSignal), middle(rOthers)

	// The page draws a few hundred points at most, so keep the worst reading of each stretch.
	h.Step = math.Max(1, math.Ceil(s.Secs/600))
	h.Bins = make([][]*float64, int(s.Secs/h.Step)+1)
	for i := range h.Bins {
		h.Bins[i] = make([]*float64, 3)
	}
	for _, row := range r.Rows {
		t := *row[rT] + from
		if t < 0 || t > s.Secs {
			continue
		}
		b := h.Bins[int(t/h.Step)]
		if v := row[rSignal]; v != nil && (b[0] == nil || *v < *b[0]) {
			b[0] = v
		}
		if v := row[rOthers]; v != nil && (b[1] == nil || *v > *b[1]) {
			b[1] = v
		}
		if v := row[rScan]; v != nil && (b[2] == nil || *v > *b[2]) {
			b[2] = v
		}
	}

	count := map[string]int{}
	inMenu, _ := menuTime(s)
	for i := range s.Windows {
		w := &s.Windows[i]
		if w.Start || w.Frames == 0 || w.Bad == 0 {
			continue
		}
		// The PC only says which 15 seconds were rough, so look for something the headset noticed there.
		w.Headset = r.at(h, w.T-w.Len-from, w.T-from, false)
	}
	for i := range s.Hiccups {
		k := &s.Hiccups[i]
		k.Headset = r.at(h, k.T-from-1.5, k.T-from+1.5, true)
		if k.Headset != nil && k.felt() && !inMenu(*k) { // the same pauses that s.Felt counts
			h.Rough++
			count[k.Headset.Cause]++
		}
	}
	for _, c := range []string{"scan", "weak", "busy", "download", "decoder", "hot", "loss"} {
		if count[c] > 0 {
			h.Reasons = append(h.Reasons, Share{c, count[c]})
		}
	}
	sort.SliceStable(h.Reasons, func(i, j int) bool { return h.Reasons[i].N > h.Reasons[j].N })
	return h
}

// at looks at the headset's readings between two times in the recording. brief says the stretch is
// short enough that any reading in it belongs to the moment itself.
func (r *Recording) at(h *Headset, from, to float64, brief bool) *At {
	a := &At{}
	seen, scan := false, false
	i := sort.Search(len(r.Rows), func(i int) bool { return *r.Rows[i][rT] >= from })
	for ; i < len(r.Rows) && *r.Rows[i][rT] <= to; i++ {
		row := r.Rows[i]
		seen = true
		if v := row[rSignal]; v != nil && (a.Signal == nil || *v < *a.Signal) {
			a.Signal = v
		}
		if v := row[rOthers]; v != nil && (a.Others == nil || *v > *a.Others) {
			a.Others = v
		}
		scan = scan || (row[rScan] != nil && *row[rScan] > 0)
	}
	if !seen {
		return nil
	}
	for _, m := range r.Moments { // what the headset app itself made of it
		if m.T <= to && m.T+m.Secs >= from && m.Cause != "pc" && m.Cause != "unknown" {
			a.Cause = m.Cause
			break
		}
	}
	if (a.Cause == "" || a.Cause == "loss") && brief { // the same limits as the headset app
		switch {
		case scan:
			a.Cause = "scan"
		case a.Signal != nil && (*a.Signal < -70 || (h.usual.Signal != nil && *a.Signal <= *h.usual.Signal-8)):
			a.Cause = "weak"
		case a.Others != nil && *a.Others >= 35 && h.usual.Others != nil && *a.Others >= *h.usual.Others+15:
			a.Cause = "busy"
		}
	}
	return a
}

func (a *App) recordingFile(r *Recording) string {
	return filepath.Join(dataDir(), "headset-"+strconv.FormatInt(int64(r.When), 10)+".json")
}

func (a *App) loadRecordings() {
	files, _ := filepath.Glob(filepath.Join(dataDir(), "headset-*.json"))
	for _, f := range files {
		if b, err := os.ReadFile(f); err == nil {
			if r, err := readRecording(b); err == nil {
				a.recs = append(a.recs, r)
			}
		}
	}
	sort.Slice(a.recs, func(i, j int) bool { return a.recs[i].When > a.recs[j].When })
}

// match finds the recording that covers most of a session.
func (a *App) match(s *Session) *Recording {
	var best *Recording
	most := 30.0
	for _, r := range a.recs {
		if n := r.overlap(s); n > most {
			best, most = r, n
		}
	}
	return best
}

// addRecording keeps a recording if it belongs to a known session, and returns that session.
func (a *App) addRecording(b []byte, r *Recording) *Session {
	var best *Session
	most := 30.0
	for _, s := range a.all() {
		if n := r.overlap(s); n > most {
			best, most = s, n
		}
	}
	if best == nil {
		return nil
	}
	for i, o := range a.recs {
		if o.When == r.When {
			a.recs = append(a.recs[:i], a.recs[i+1:]...)
			break
		}
	}
	a.recs = append([]*Recording{r}, a.recs...)
	sort.Slice(a.recs, func(i, j int) bool { return a.recs[i].When > a.recs[j].When })
	if os.MkdirAll(dataDir(), 0o755) == nil {
		os.WriteFile(a.recordingFile(r), b, 0o600)
	}
	for len(a.recs) > keep {
		os.Remove(a.recordingFile(a.recs[len(a.recs)-1]))
		a.recs = a.recs[:len(a.recs)-1]
	}
	return best
}

// headsetAdvice puts what the headset saw first: it says why the Wi-Fi link struggled, not only that it did.
func headsetAdvice(s *Session, h *Headset) {
	if s.Verdict == "smooth" || s.Verdict == "waiting" || len(h.Reasons) == 0 {
		return
	}
	top := h.Reasons[0]
	if top.N < 2 || top.N*2 < h.Rough {
		return
	}
	tips := map[string]Advice{
		"scan":     {"The headset was scanning for Wi-Fi", "SteamOS does this by itself, and it interrupts the stream. A stronger home Wi-Fi signal may make it scan less often. You can also try playing with home Wi-Fi off."},
		"weak":     {"The headset's signal dropped", "Put the adapter in the open where it can see the headset, and keep your body out of the way."},
		"busy":     {"Other networks were using the channel", "Open PC link in the headset app to find a quieter channel for the adapter."},
		"download": {"The headset was downloading something", "Pause downloads and updates on the headset while you play."},
		"decoder":  {"The headset's video decoder got stuck", "Try a lower bitrate. If it keeps happening, restart the headset."},
		"hot":      {"The headset was hot or overloaded", "Close other apps on the headset, and let it cool down."},
	}
	t, ok := tips[top.Cause]
	if !ok {
		return
	}
	limit := len(s.Advice)
	s.Advice = append([]Advice{t}, s.Advice...)
	if limit > 0 && len(s.Advice) > 3 {
		s.Advice = s.Advice[:3]
	}
}
