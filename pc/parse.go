package main

import (
	"math"
	"regexp"
	"sort"
	"strconv"
	"strings"
	"time"
)

// SteamVR's streaming log says, every 15 seconds, how many frames went wrong and what was slow
// at the time. It also notes each hiccup in the connection to the millisecond.

type Window struct {
	T      float64        `json:"t"`   // seconds from the start of the session, at the end of the window
	Len    float64        `json:"len"` // seconds covered
	Frames int            `json:"frames"`
	Bad    int            `json:"bad"`
	Out    map[string]int `json:"out"`
	By     map[string]int `json:"by"` // bad frames per group of causes; one frame can count in several
	Cause  string         `json:"cause"`
	Also   string         `json:"also,omitempty"`
	Start  bool           `json:"start,omitempty"`
	PC     *Load          `json:"pc,omitempty"`
	Game   *Work          `json:"game,omitempty"`
	// What the headset saw, if a recording from it was opened. Worked out each time, never saved.
	Headset *At `json:"headset,omitempty"`
}

type Hiccup struct {
	T       float64 `json:"t"`
	Ms      float64 `json:"ms"`
	Ping    float64 `json:"ping"`
	From    float64 `json:"from"`
	To      float64 `json:"to"`
	Kind    string  `json:"kind"` // "hiccup", "reset", "encoder" or "lost"
	PC      *Load   `json:"pc,omitempty"`
	Game    *Work   `json:"game,omitempty"`
	Headset *At     `json:"headset,omitempty"`
	Adapter bool    `json:"adapter,omitempty"` // lost because the adapter's own link went down
}

type Session struct {
	When    time.Time `json:"when"`
	Secs    float64   `json:"secs"`
	Live    bool      `json:"live"`
	Version string    `json:"version"`
	GPU     string    `json:"gpu"`
	Hz      float64   `json:"hz"`
	Bitrate float64   `json:"bitrate"`
	Auto    int       `json:"auto"` // 1 automatic, 0 fixed, -1 not known
	Ping    float64   `json:"ping"`
	Frames  int       `json:"frames"`
	Bad     int       `json:"bad"`
	Windows []Window  `json:"windows"`
	Hiccups []Hiccup  `json:"hiccups"`
	Loads   []Load    `json:"loads,omitempty"`
	Verdict string    `json:"verdict"`
	Advice  []Advice  `json:"advice"`
	Causes  []Share   `json:"causes"`
	Felt    int       `json:"felt"`
	Headset *Headset  `json:"headset,omitempty"`
	Game    string    `json:"game,omitempty"`
	Marks   []Mark    `json:"marks,omitempty"`
	Pace    *Pace     `json:"pace,omitempty"`
	Skipped bool      `json:"skipped,omitempty"` // something rough was left out of the result, as the SteamVR menu was open, the game was loading or the headset was off
	Res     string    `json:"res,omitempty"`     // the resolution SteamVR asked the game for, per eye
	Note    string    `json:"note,omitempty"`    // written by the user
	Feel    string    `json:"feel,omitempty"`    // what the user said: "good", "bad" or nothing. It never changes the result
}

type Share struct {
	Cause string `json:"cause"`
	N     int    `json:"n"`
}

type Advice struct {
	Title string `json:"title"`
	How   string `json:"how"`
}

type Brief struct {
	When    time.Time `json:"when"`
	Secs    float64   `json:"secs"`
	BadPct  float64   `json:"badPct"`
	Per10   float64   `json:"per10"`
	FPS     *FPS      `json:"fps,omitempty"`
	Bitrate float64   `json:"bitrate"`
	Cause   string    `json:"cause"`
	Game    string    `json:"game,omitempty"`
	Res     string    `json:"res,omitempty"`
	Note    string    `json:"note,omitempty"`
	Feel    string    `json:"feel,omitempty"`
}

// Load is what the PC was doing at one moment. Missing readings are -1.
type Load struct {
	T       float64 `json:"t"`
	CPU     float64 `json:"cpu"`
	RAM     float64 `json:"ram"`
	GPU     float64 `json:"gpu"`
	VRAM    float64 `json:"vram"`
	GPUTemp float64 `json:"gpuTemp"`
	at      time.Time
}

var (
	lineRe    = regexp.MustCompile(`^\w{3} (\w{3} +\d{1,2} \d{4} \d\d:\d\d:\d\d\.\d+) \[\w+\] - (?:vrlink: )?(.*)$`)
	countRe   = regexp.MustCompile(`([A-Z][A-Za-z]+) (\d+)`)
	windowRe  = regexp.MustCompile(`^\[ProblemAttribution\] (\d+) frames(?:, outcomes:(.*))?`)
	withRe    = regexp.MustCompile(`^\[ProblemAttribution\]\s+([A-Z][A-Za-z]+) \(\d+\) with:(.*)`)
	badLinkRe = regexp.MustCompile(`^Bad link event: d=([\d.]+) ms ([\d.]+) mbit/s -> ([\d.]+) mbit/s, ping ([\d.]+) ms, holdoff \d+(?:, auto (\d))?`)
	bwRe      = regexp.MustCompile(`^Link BW: Est ([\d.]+) Mbit/s(?: \(auto: (\d)\))?`)
	perfRe    = regexp.MustCompile(`^\[Perf warning\] ([\d.]+)ms - (.*)`)
	startRe   = regexp.MustCompile(`^vrserver (\S+) startup`)
	gpuRe     = regexp.MustCompile(`^Using adapter (.+?) \(vendor`)
	hzRe      = regexp.MustCompile(`Display Frequency: ([\d.]+)`)
)

// Outcomes that mean a frame was late or never seen. Mispredicted repeats the late ones, and
// DegateSkipped frames were left out on purpose.
var badOutcomes = map[string]bool{"NotEncoded": true, "NotReceived": true, "NotDecoded": true, "NotDisplayed": true, "DisplayedLate": true}

// Which part of the chain each of SteamVR's labels belongs to. The names are SteamVR's; the grouping
// is our reading of them. Labels that often show up without harm (WgpGap, ClientRxLoss and
// so on) are left out, so a frame with nothing else is counted as unclear.
var groups = map[string]string{
	"AppSlow": "game", "RenderGpuSlow": "gpu",
	"PreEncodeSlow": "encode", "EncodeSlow": "encode", "SendSlow": "encode",
	"NetworkSlow": "wifi", "RetransmitRequested": "wifi", "Holdoff": "wifi", "PingSpike": "wifi",
	"PreDecodeSlow": "headset", "DecodeSlow": "headset",
}
var order = []string{"wifi", "game", "gpu", "encode", "headset", "unclear"}

func counts(s string) map[string]int {
	m := map[string]int{}
	for _, x := range countRe.FindAllStringSubmatch(s, -1) {
		n, _ := strconv.Atoi(x[2])
		m[x[1]] = n
	}
	return m
}

func num(s string) float64 { f, _ := strconv.ParseFloat(s, 64); return f }

func round1(f float64) float64 { return math.Round(f*10) / 10 }

// Parser takes the log line by line, so a growing file can be followed.
type Parser struct {
	Sessions []*Session
	cur      *Session
	version  string
	gpu      string
	hz       float64
	throttle float64
	throtAt  time.Time
	pings    []float64
	ended    time.Time
	last     time.Time
	open     map[string]bool // the SteamVR menu, or a game that has stopped drawing
}

// stamp splits a line of any SteamVR log into its time and its message.
func stamp(line string) (at time.Time, msg string, ok bool) {
	m := lineRe.FindStringSubmatch(strings.TrimRight(line, "\r\n"))
	if m == nil {
		return
	}
	at, err := time.ParseInLocation("Jan _2 2006 15:04:05.999999", m[1], time.Local)
	return at, m[2], err == nil
}

func (p *Parser) Line(line string) {
	at, msg, ok := stamp(line)
	if !ok {
		return
	}
	if strings.HasPrefix(strings.TrimPrefix(msg, "//"), "====") {
		return // drawn above each start of SteamVR, so not part of the stream before it
	}
	p.last = at

	switch {
	case strings.HasPrefix(msg, "vrserver "):
		if x := startRe.FindStringSubmatch(msg); x != nil {
			// What comes next is a new session, however soon it starts. If SteamVR crashed, the
			// old one ended at its last line.
			if s := p.cur; s != nil {
				p.end(s.When.Add(time.Duration(s.Secs * float64(time.Second))))
			}
			p.ended, p.version, p.open = time.Time{}, x[1], nil
		}
		return
	case strings.HasPrefix(msg, "Using adapter"):
		if x := gpuRe.FindStringSubmatch(msg); x != nil {
			p.gpu = x[1]
		}
		return
	case strings.Contains(msg, "Display Frequency:"):
		if x := hzRe.FindStringSubmatch(msg); x != nil {
			p.hz = num(x[1])
		}
		return
	case strings.HasPrefix(msg, "received VTE_DRIVER_SYSTEM_FLAGS "):
		// Three switches from the headset. In our tests the second was the SteamVR menu. The first
		// without it came as a game stopped drawing, which most do while they load.
		if f := strings.Fields(msg)[2:]; len(f) == 3 {
			p.span(at, "menu", f[1] == "1")
			if f[1] == "1" {
				p.span(at, "load", false)
			} else if f[0] == "1" {
				p.span(at, "load", true)
			}
		}
		return
	case strings.HasSuffix(msg, "client room view disabled"): // the game is drawing again
		p.span(at, "load", false)
		return
	case strings.HasPrefix(msg, "SVLServer::Shutdown()"):
		p.end(at) // SteamVR doesn't always say that the connection ended
		return
	case strings.HasPrefix(msg, "Connection active"):
		// A quick reconnect is a dropout in the same session, not a new one.
		if n := len(p.Sessions); p.cur == nil && n > 0 && !p.ended.IsZero() && at.Sub(p.ended) < 60*time.Second {
			p.cur = p.Sessions[n-1]
			p.cur.Live = true
			gap := at.Sub(p.ended).Seconds()
			p.add(p.ended, Hiccup{Ms: gap * 1000, Kind: "lost"})
		} else {
			p.end(at)
			p.cur = &Session{When: at, Live: true, Version: p.version, GPU: p.gpu, Hz: math.Round(p.hz), Auto: -1}
			p.pings = nil
			p.Sessions = append(p.Sessions, p.cur)
		}
		for _, k := range []string{"menu", "load"} {
			if p.open[k] {
				p.open[k] = false
				p.span(at, k, true)
			}
		}
		return
	}

	s := p.cur
	if s == nil {
		return
	}
	s.Secs = at.Sub(s.When).Seconds()
	if s.Hz == 0 {
		s.Hz = math.Round(p.hz)
	}
	if s.GPU == "" {
		s.GPU = p.gpu
	}

	switch {
	case strings.HasPrefix(msg, "Connection inactive at"):
		p.end(at)
	case strings.HasPrefix(msg, "THROTTLE EVENT:"):
		p.throttle, p.throtAt = num(strings.TrimSpace(msg[15:]))/1000, at
		// Older notes come with a "Bad link event" just after. Keep long ones even without it.
		if p.throttle >= 100 {
			p.add(at, Hiccup{Ms: p.throttle, Kind: "hiccup"})
		}
	case strings.HasPrefix(msg, "Bad link event:"):
		if x := badLinkRe.FindStringSubmatch(msg); x != nil {
			ms := num(x[1])
			if at.Sub(p.throtAt) < 300*time.Millisecond {
				ms = math.Max(ms, p.throttle)
			}
			if x[5] != "" {
				s.Auto = int(num(x[5]))
			}
			s.Bitrate = num(x[3])
			p.pings = append(p.pings, num(x[4]))
			p.add(at, Hiccup{Ms: ms, From: num(x[2]), To: num(x[3]), Ping: num(x[4]), Kind: "hiccup"})
		}
	case strings.HasPrefix(msg, "Link BW: Est"):
		if x := bwRe.FindStringSubmatch(msg); x != nil {
			s.Bitrate = num(x[1])
			if x[2] != "" {
				s.Auto = int(num(x[2]))
			}
		}
	case strings.HasPrefix(msg, "New Session detected"):
		p.restart(at)
	case strings.HasPrefix(msg, "Reset video stream because"):
		p.add(at, Hiccup{Kind: "reset"})
	case strings.HasPrefix(msg, "[Perf warning]"):
		if x := perfRe.FindStringSubmatch(msg); x != nil && num(x[1]) >= 15 {
			p.add(at, Hiccup{Ms: num(x[1]), Kind: "encoder"})
		}
	case strings.HasPrefix(msg, "[ProblemAttribution]"):
		p.attribution(at, msg)
	}
	if len(p.pings) > 0 {
		q := append([]float64(nil), p.pings...)
		sort.Float64s(q)
		s.Ping = q[len(q)/2]
	}
}

func (p *Parser) attribution(at time.Time, msg string) {
	s := p.cur
	t := at.Sub(s.When).Seconds()
	if x := windowRe.FindStringSubmatch(msg); x != nil {
		n := int(num(x[1]))
		if n == 0 {
			return
		}
		out, bad := counts(x[2]), 0
		for k, v := range out {
			if badOutcomes[k] {
				bad += v
			}
		}
		length := 15.0
		if len(s.Windows) > 0 {
			length = math.Min(30, t-s.Windows[len(s.Windows)-1].T)
		} else if t < length {
			length = t
		}
		s.Windows = append(s.Windows, Window{T: round1(t), Len: round1(length), Frames: n, Bad: bad, Out: out,
			By: map[string]int{}, Start: len(s.Windows) == 0 || p.restarted(t-length, t)})
		return
	}
	x := withRe.FindStringSubmatch(msg)
	if x == nil || !badOutcomes[x[1]] || len(s.Windows) == 0 {
		return
	}
	w := &s.Windows[len(s.Windows)-1]
	if math.Abs(w.T-t) > 1 {
		return
	}
	// One frame can carry several labels of the same group, so take the largest rather than the sum.
	best := map[string]int{}
	for k, v := range counts(x[2]) {
		if g, ok := groups[k]; ok {
			best[g] = max(best[g], v)
		}
	}
	explained := 0
	for g, v := range best {
		w.By[g] += v
		explained += v
	}
	if left := w.Out[x[1]] - explained; left > 0 {
		w.By["unclear"] += left
	}
	w.Cause, w.Also = top(w.By)
}

// top names the main cause, and a second one when it is nearly as common.
func top(by map[string]int) (string, string) {
	var first, second string
	for _, g := range order {
		if by[g] > 0 && (first == "" || by[g] > by[first]) {
			first = g
		}
	}
	for _, g := range order {
		if g != first && g != "unclear" && by[g] > 0 && (second == "" || by[g] > by[second]) {
			second = g
		}
	}
	if second != "" && float64(by[second]) < 0.7*float64(by[first]) {
		second = ""
	}
	return first, second
}

// restart notes that the headset began a new session partway through the stream, as it can when a
// game starts. The picture freezes for a moment, but it isn't the link's fault. SteamVR notes that
// freeze as many pauses, so they become one mark, and the 15 seconds around it count as starting up.
func (p *Parser) restart(at time.Time) {
	s := p.cur
	t := at.Sub(s.When).Seconds()
	from, keep := t, []Hiccup{}
	for _, h := range s.Hiccups {
		if h.Kind == "lost" && h.T+h.Ms/1000 > t-10 {
			return // it comes from a lost connection, which counts
		}
		if h.Kind != "lost" && h.T > t-5 {
			from = math.Min(from, h.T-h.Ms/1000)
		} else {
			keep = append(keep, h)
		}
	}
	if t < 5 {
		return
	}
	s.Hiccups = keep
	s.Marks = append(s.Marks, Mark{T: round1(math.Max(0, from)), To: round1(t), Kind: "restart"})
	if n := len(s.Windows); n > 0 && s.Windows[n-1].T > from {
		s.Windows[n-1].Start = true
	}
}

// restarted says whether the headset restarted the stream between two moments.
func (p *Parser) restarted(from, to float64) bool {
	for _, m := range p.cur.Marks {
		if m.Kind == "restart" && m.To > from && m.T < to {
			return true
		}
	}
	return false
}

func (p *Parser) add(at time.Time, h Hiccup) {
	h.T = math.Round(at.Sub(p.cur.When).Seconds()*1000) / 1000
	if h.Kind != "lost" && p.restarted(h.T-5, h.T+1) {
		return // the end of the same freeze
	}
	h.Ms = round1(h.Ms)
	p.cur.Hiccups = append(p.cur.Hiccups, h)
}

// span notes when something starts or stops lasting.
func (p *Parser) span(at time.Time, kind string, on bool) {
	if p.open == nil {
		p.open = map[string]bool{}
	}
	if p.open[kind] == on {
		return
	}
	p.open[kind] = on
	if p.cur == nil {
		return
	}
	t := round1(at.Sub(p.cur.When).Seconds())
	if on {
		p.cur.Marks = append(p.cur.Marks, Mark{T: t, To: -1, Kind: kind})
		return
	}
	for i := range p.cur.Marks {
		if m := &p.cur.Marks[i]; m.Kind == kind && m.To < 0 {
			m.To = t
		}
	}
}

func (p *Parser) end(at time.Time) {
	if s := p.cur; s != nil {
		s.Live = false
		s.Secs = at.Sub(s.When).Seconds()
		for i := range s.Marks {
			if s.Marks[i].To < 0 {
				s.Marks[i].To = round1(s.Secs)
			}
		}
		p.ended = at
		p.cur = nil
	}
}

// finish works out totals and advice. It returns a copy, so the parser can go on reading.
func finish(in *Session, loads []Load) *Session {
	s := *in
	s.Windows = append([]Window{}, in.Windows...)
	s.Hiccups = nil
	for _, h := range in.Hiccups {
		// Setting up and taking down the stream always looks rough. Nobody is playing then.
		if h.Kind != "lost" && (h.T < 5 || (!s.Live && h.T > s.Secs-5)) {
			continue
		}
		s.Hiccups = append(s.Hiccups, h)
	}
	s.Marks = append([]Mark{}, in.Marks...)
	for i := range s.Marks {
		if s.Marks[i].To < 0 { // still going on
			s.Marks[i].To = round1(s.Secs)
		}
	}
	s.Loads = nil
	for _, l := range loads {
		if t := l.at.Sub(s.When).Seconds(); t >= 0 && t <= s.Secs {
			l.T = round1(t)
			s.Loads = append(s.Loads, l)
		}
	}
	near := func(from, to float64) *Load {
		w := Load{CPU: -1, RAM: -1, GPU: -1, VRAM: -1, GPUTemp: -1, T: from}
		found := false
		for _, l := range s.Loads {
			if l.T >= from && l.T <= to {
				found = true
				w.CPU, w.RAM, w.GPU = math.Max(w.CPU, l.CPU), math.Max(w.RAM, l.RAM), math.Max(w.GPU, l.GPU)
				w.VRAM, w.GPUTemp = math.Max(w.VRAM, l.VRAM), math.Max(w.GPUTemp, l.GPUTemp)
			}
		}
		if !found {
			return nil
		}
		return &w
	}
	s.Frames, s.Bad = 0, 0
	for i := range s.Windows {
		w := &s.Windows[i]
		w.PC = near(w.T-w.Len, w.T)
		if w.Start {
			continue
		}
		s.Frames += w.Frames
		s.Bad += w.Bad
	}
	for i := range s.Hiccups {
		h := &s.Hiccups[i]
		h.PC = near(h.T-2, h.T+2)
	}
	if s.Hiccups == nil {
		s.Hiccups = []Hiccup{}
	}
	score(&s)
	return &s
}

// Shorter pauses than this are mostly hidden by the headset, which redraws the last picture.
const feltMs = 50

func (h Hiccup) felt() bool { return h.Ms >= feltMs || h.Kind == "lost" || h.Kind == "reset" }

// In a stream shorter than this many seconds, one burst weighs too much to change the bitrate for.
const shortSecs = 120

// A 15-second stretch with this share of bad frames is rough enough to point out.
const roughPct = 3

// score judges a session from its readings. It also runs on saved sessions, so they follow the same rules.
func score(s *Session) {
	total := map[string]int{}
	for _, w := range s.Windows {
		if !w.Start {
			for g, n := range w.By {
				total[g] += n
			}
		}
	}
	s.Hiccups = foldResets(foldDrops(s.Hiccups))
	s.Felt, s.Skipped = 0, false
	inMenu, _ := menuTime(s)
	for _, h := range s.Hiccups {
		if h.felt() {
			if inMenu(h) {
				s.Skipped = true
			} else {
				s.Felt++
			}
		}
	}
	s.Causes = []Share{}
	for _, g := range order {
		if total[g] > 0 {
			s.Causes = append(s.Causes, Share{g, total[g]})
		}
	}
	sort.SliceStable(s.Causes, func(i, j int) bool { return s.Causes[i].N > s.Causes[j].N })
	judge(s)
}

// foldDrops leaves out the pauses that belong to a lost connection. As a link fails, SteamVR notes
// a pause three times a second, and a long one when it is back. That is one drop, not ten pauses.
func foldDrops(all []Hiccup) []Hiccup {
	out := []Hiccup{}
	for _, h := range all {
		part := false
		for _, d := range all {
			part = part || (h.Kind != "lost" && d.Kind == "lost" && h.T > d.T-5 && h.T < d.T+d.Ms/1000+5)
		}
		if !part {
			out = append(out, h)
		}
	}
	return out
}

// foldResets counts video resets within a second of each other as one. They come in bursts.
func foldResets(all []Hiccup) []Hiccup {
	out, last := []Hiccup{}, math.Inf(-1)
	for _, h := range all {
		if h.Kind == "reset" {
			if h.T-last < 1 {
				continue
			}
			last = h.T
		}
		out = append(out, h)
	}
	return out
}

// restSecs is how long before and after standby the picture can already be frozen.
const restSecs = 2

func (m Mark) resting(from, to float64) bool {
	return m.Kind == "standby" && m.T-restSecs < to && m.To+restSecs > from
}

// rest leaves out the 15-second stretches in which the headset went into standby or woke up. SteamVR
// freezes the picture when you take the headset off, and nobody is looking then.
func rest(s *Session) {
	for _, m := range s.Marks {
		for i := range s.Windows {
			if w := &s.Windows[i]; !w.Start && m.resting(w.T-w.Len, w.T) {
				w.Start = true
				s.Frames -= w.Frames
				s.Bad -= w.Bad
			}
		}
	}
}

// menuTime tells which pauses and which 15-second stretches came while the SteamVR menu was open or the
// game was loading.
// Nobody is playing then, so they don't affect the result. A lost connection always does. If the menu
// was open for half the stream or more, it was the stream, as when only the desktop is shown, so
// everything counts. Loading a level is left out in the same way, if it took a minute or less. Pauses as
// the headset goes into standby or wakes up are left out too.
func menuTime(s *Session) (func(Hiccup) bool, func(Window) bool) {
	menu := 0.0
	for _, m := range s.Marks {
		if m.Kind == "menu" {
			menu += m.To - m.T
		}
	}
	brief := menu < s.Secs/2
	away := func(m Mark) bool { return (brief && m.Kind == "menu") || (m.Kind == "load" && m.To-m.T <= 60) }
	open := func(from, to float64) float64 {
		sum, upTo := 0.0, from
		for _, m := range s.Marks { // in order of time, and two can overlap
			if away(m) && m.To > upTo && m.T < to {
				sum += math.Min(m.To, to) - math.Max(m.T, upTo)
				upTo = math.Min(m.To, to)
			}
		}
		return sum
	}
	pause := func(h Hiccup) bool {
		for _, m := range s.Marks {
			if h.Kind != "lost" && m.resting(h.T, h.T) {
				return true
			}
			if h.Kind != "lost" && away(m) && m.T <= h.T && m.To >= h.T-1 {
				return true
			}
		}
		return false
	}
	return pause, func(w Window) bool { return w.Len > 0 && open(w.T-w.Len, w.T) >= w.Len/2 }
}

func badPct(s *Session) float64 {
	if s.Frames == 0 {
		return 0
	}
	return 100 * float64(s.Bad) / float64(s.Frames)
}

func per10(s *Session) float64 {
	if s.Secs < 1 {
		return 0
	}
	return float64(s.Felt) / (s.Secs / 600)
}

func judge(s *Session) {
	felt, rough, lost, adapter := float64(s.Felt), 0.0, false, false
	inMenu, menuWindow := menuTime(s)
	played := Session{} // the readings that count
	n := map[string]int{}
	for _, w := range s.Windows {
		if w.Start || w.Frames == 0 {
			continue
		}
		bad := 100*float64(w.Bad)/float64(w.Frames) >= roughPct
		if menuWindow(w) {
			s.Skipped = s.Skipped || bad
			continue
		}
		if bad {
			rough++
		}
		played.Windows = append(played.Windows, w)
		played.Frames += w.Frames
		played.Bad += w.Bad
		for g, k := range w.By {
			n[g] += k
		}
	}
	pct := badPct(&played)
	for _, h := range s.Hiccups {
		if h.Kind == "lost" { // the picture is gone for seconds, so it weighs as much as five pauses
			lost, adapter, felt = true, adapter || h.Adapter, felt+4
		}
	}
	// Every wireless stream drops a few frames, and loading a game always costs some. Allow for that.
	fewLate := pct < 1 && rough <= math.Max(1, s.Secs/600)
	switch {
	case s.Frames == 0:
		s.Verdict = "waiting"
	case fewLate && felt <= math.Max(1, s.Secs/300) && !lost:
		s.Verdict = "smooth"
	case pct < 2.5 && felt <= math.Max(3, s.Secs/60):
		s.Verdict = "minor"
	case pct < 6 && felt <= math.Max(8, s.Secs/20):
		s.Verdict = "noticeable"
	default:
		s.Verdict = "rough"
	}
	s.Advice = []Advice{}
	if s.Frames == 0 || s.Verdict == "smooth" {
		return // nothing worth changing
	}
	limit := 3
	if s.Verdict == "minor" {
		limit = 1
	}
	add := func(t, h string) {
		if len(s.Advice) < limit {
			s.Advice = append(s.Advice, Advice{t, h})
		}
	}
	most := func(g string) bool { return n[g] >= 5 && float64(n[g]) >= 0.25*float64(played.Bad) }
	network := 0
	for _, h := range s.Hiccups {
		if (h.Kind == "hiccup" && h.Ms >= feltMs && !inMenu(h)) || h.Kind == "lost" {
			network++
		}
	}
	pauses := float64(network) >= math.Max(2, s.Secs/300)
	wifi := most("wifi") || pauses
	busy := func(get func(Load) float64, full float64) bool { // was the PC short of this while the game ran late?
		hits, seen := 0, 0
		for _, w := range played.Windows {
			if w.PC == nil || (w.By["game"] == 0 && w.By["gpu"] == 0) {
				continue
			}
			seen++
			if get(*w.PC) >= full {
				hits++
			}
		}
		return seen > 0 && hits*2 >= seen
	}
	// Most common cause first.
	advise := map[string]func(){
		"game": func() {
			if most("gpu") || most("game") {
				switch {
				case busy(func(l Load) float64 { return l.VRAM }, 95):
					add("Your graphics card's memory is full", "Lower texture quality in the game, or close other programs that use the graphics card.")
				case most("gpu") || busy(func(l Load) float64 { return l.GPU }, 97):
					add("Your graphics card can't keep up", "Lower the game's graphics settings, the SteamVR resolution, or the refresh rate.")
				case busy(func(l Load) float64 { return l.CPU }, 90):
					add("Your processor is very busy", "Close other programs while you play, and lower settings such as crowd size or physics.")
				case busy(func(l Load) float64 { return l.RAM }, 92):
					add("Your PC is short of memory", "Close other programs, especially browsers, before you play.")
				default:
					add("The game sometimes ran late", "Often just loading. If it happens while you play, lower the refresh rate or the game's settings.")
				}
			}
		},
		"wifi": func() {
			if adapter {
				add("The adapter lost the headset", "The adapter's own link went down, not only the video. Put it in the open where it can see the headset, and try another USB port.")
			} else if lost {
				add("The connection dropped", "If you didn't take the headset off, put the adapter in the open where it can see the headset.")
			}
			if wifi {
				if lost && (s.Auto != 0 || s.Bitrate < 150) {
					add("Try another PC channel", "The Wi-Fi link had hiccups too. PC link in the headset app shows how busy each channel is.")
				} else if s.Auto == 0 && s.Bitrate >= 150 {
					if s.Secs < shortSecs {
						return
					}
					add("Try a lower bitrate", "It's fixed at "+strconv.Itoa(int(s.Bitrate))+" Mbit/s and doesn't drop when the connection struggles. Try "+strconv.Itoa(int(math.Round(s.Bitrate*0.6/10)*10))+", or automatic if you have that option.")
				} else {
					add("The Wi-Fi link had hiccups", "Put the adapter in the open where it can see the headset, and try another PC channel.")
				}
			}
		},
		"headset": func() {
			if most("headset") {
				add("The headset was slow to unpack the video", "A lower bitrate usually helps. Closing other apps on the headset can too.")
			}
		},
		"encode": func() {
			if most("encode") {
				add("Your PC was slow to compress the video", "Close anything else that records or streams the screen, such as OBS or instant replay.")
			}
		},
	}
	done := map[string]bool{}
	causes := append([]Share{}, s.Causes...)
	sort.SliceStable(causes, func(i, j int) bool { return n[causes[i].Cause] > n[causes[j].Cause] })
	causes = append(causes, Share{Cause: "wifi"})
	if fewLate && (pauses || lost) { // the pauses are the problem, not what made a few frames late
		causes = causes[len(causes)-1:]
	}
	for _, c := range causes {
		g := c.Cause
		if g == "gpu" {
			g = "game"
		}
		if f := advise[g]; f != nil && !done[g] {
			done[g] = true
			f()
		}
	}
}
