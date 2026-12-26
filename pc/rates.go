package main

import (
	"math"
	"regexp"
	"sort"
	"strings"
	"time"
	"unicode"
)

// Rate adds up the sessions of one game at one bitrate.
type Rate struct {
	Bitrate int     `json:"bitrate"` // to the nearest 10 Mbit/s, or 0 for automatic
	N       int     `json:"n"`
	Secs    float64 `json:"secs"`
	BadPct  float64 `json:"badPct"`
	Per10   float64 `json:"per10"`
	Good    int     `json:"good"` // how many of them felt good, and bad
	Bad     int     `json:"bad"`
	Enough  bool    `json:"enough"`
	Best    bool    `json:"best"`

	frames, late, felt int
}

// A few minutes say little about a bitrate, so it needs this many seconds of play before it's judged.
const enoughSecs = 20 * 60

// rates compares the bitrates one game was played at. One is best only if it beats every other.
func rates(list []*Session, game string) []*Rate {
	out := []*Rate{}
	if game == "" {
		return out // these could be any game, or only the desktop
	}
	by := map[int]*Rate{}
	for _, s := range list {
		if s.Live || s.Game != game || s.Secs < shortSecs || s.Frames == 0 || (s.Bitrate <= 0 && s.Auto != 1) {
			continue
		}
		b := int(math.Round(s.Bitrate/10) * 10)
		if s.Auto == 1 {
			b = 0
		}
		r := by[b]
		if r == nil {
			r = &Rate{Bitrate: b}
			by[b] = r
			out = append(out, r)
		}
		r.N++
		r.Secs += s.Secs
		r.frames, r.late, r.felt = r.frames+s.Frames, r.late+s.Bad, r.felt+s.Felt
		switch s.Feel {
		case "good":
			r.Good++
		case "bad":
			r.Bad++
		}
	}
	for _, r := range out {
		r.BadPct, r.Per10, r.Enough = 100*float64(r.late)/float64(r.frames), float64(r.felt)/(r.Secs/600), r.Secs >= enoughSecs
	}
	for _, r := range out {
		beaten, others := 0, 0
		for _, o := range out {
			if o != r && o.Enough {
				others++
				if r.beats(o) {
					beaten++
				}
			}
		}
		r.Best = r.Enough && others > 0 && beaten == others
	}
	sort.Slice(out, func(i, j int) bool { return out[i].Bitrate > out[j].Bitrate })
	return out
}

// beats is true when one bitrate was clearly better in late frames or pauses, and not worse in the other.
func (r *Rate) beats(o *Rate) bool {
	late, pauses := o.BadPct-r.BadPct, o.Per10-r.Per10
	return (late >= 0.5 && pauses > -1) || (pauses >= 1 && late > -0.5)
}

// Sizes follows the resolution SteamVR asks games for, from the log of its compositor.
type Sizes struct {
	log  tail
	list []size
}

type size struct {
	at time.Time
	px string // empty from when SteamVR starts until it says
}

var (
	sizeRe  = regexp.MustCompile(`^New result of GetRecommendedRenderTargetSize for current app: (\d+x\d+)`)
	sizesRe = regexp.MustCompile(`^vrcompositor \S+ startup`)
)

func (z *Sizes) line(l string) {
	at, msg, ok := stamp(l)
	if !ok {
		return
	}
	px := ""
	if x := sizeRe.FindStringSubmatch(msg); x != nil {
		px = x[1]
	} else if !sizesRe.MatchString(msg) {
		return
	}
	if n := len(z.list); n == 0 || z.list[n-1].px != px {
		z.list = append(z.list[max(0, n-499):], size{at, px})
	}
}

func (z *Sizes) read(path string) { z.log.read(path, z.line) }

// of gives the resolution a session had for longest. It can differ between games, and SteamVR's menu.
func (z *Sizes) of(s *Session) string {
	end, best, held := s.When.Add(time.Duration(s.Secs*float64(time.Second))), "", map[string]float64{}
	for i, x := range z.list {
		from, to := x.at, end
		if i+1 < len(z.list) && z.list[i+1].at.Before(end) {
			to = z.list[i+1].at
		}
		if from.Before(s.When) {
			from = s.When
		}
		if d := to.Sub(from).Seconds(); d > 0 && x.px != "" {
			if held[x.px] += d; best == "" || held[x.px] > held[best] {
				best = x.px
			}
		}
	}
	return best
}

// tidy keeps a note to one short line.
func tidy(note string) string {
	note = strings.Map(func(r rune) rune {
		if unicode.IsControl(r) {
			return ' '
		}
		return r
	}, strings.ToValidUTF8(note, ""))
	r := []rune(strings.Join(strings.Fields(note), " "))
	return strings.TrimSpace(string(r[:min(len(r), 80)]))
}
