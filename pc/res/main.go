// Draws the app's icon and packs it with the version details, so Windows can show both for the exe.
// build-pc.sh runs it: go run ./res 1.6.0
//
// The result is an object file with one resource section, which "go build" picks up by its name.
package main

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/color"
	"image/png"
	"log"
	"math"
	"os"
	"regexp"
	"strconv"
	"strings"
	"unicode/utf16"
)

const (
	title = "Wi-Fi Congestion for PC"
	out   = "rsrc_windows_amd64.syso"
)

type pt struct{ x, y float64 }

// curve adds a bezier curve as short straight lines.
func curve(p []pt, b, c, d pt) []pt {
	a := p[len(p)-1]
	for i := 1; i <= 24; i++ {
		t := float64(i) / 24
		u := 1 - t
		f := func(a, b, c, d float64) float64 { return u*u*u*a + 3*u*u*t*b + 3*u*t*t*c + t*t*t*d }
		p = append(p, pt{f(a.x, b.x, c.x, d.x), f(a.y, b.y, c.y, d.y)})
	}
	return p
}

// look says whether a point is inside a shape, and how far it is from its edge.
func look(shape []pt, x, y float64) (inside bool, far float64) {
	far = math.Inf(1)
	for i, a := range shape {
		b := shape[(i+1)%len(shape)]
		if (a.y > y) != (b.y > y) && x < (b.x-a.x)*(y-a.y)/(b.y-a.y)+a.x {
			inside = !inside
		}
		dx, dy := b.x-a.x, b.y-a.y
		t := 0.0
		if l := dx*dx + dy*dy; l > 0 {
			t = math.Max(0, math.Min(1, ((x-a.x)*dx+(y-a.y)*dy)/l))
		}
		far = math.Min(far, math.Hypot(x-a.x-t*dx, y-a.y-t*dy))
	}
	return
}

// The same picture as the headset app's icon, on a 256 by 256 grid.
var (
	humps = [][]pt{
		curve(append(curve([]pt{{28, 176}}, pt{52, 176}, pt{48, 116}, pt{76, 116}), pt{104, 116}), pt{132, 116}, pt{128, 176}, pt{152, 176}),
		curve(append(curve([]pt{{84, 176}}, pt{112, 176}, pt{108, 60}, pt{140, 60}), pt{168, 60}), pt{200, 60}, pt{196, 176}, pt{224, 176}),
	}
	tints = [][3]float64{{0x8f, 0xb4, 0xd9}, {0x5e, 0xf0, 0xc0}}
)

func colourAt(x, y float64) (c [3]float64, solid bool) {
	const r = 48
	cx, cy := math.Max(r, math.Min(256-r, x)), math.Max(r, math.Min(256-r, y))
	if math.Hypot(x-cx, y-cy) > r {
		return
	}
	c = [3]float64{0x0b, 0x11, 0x1a}
	for i, h := range humps {
		inside, far := look(h, x, y)
		k := 0.0
		if inside {
			k = 0.5
		}
		if far < 4 {
			k = 1
		}
		for j := range c {
			c[j] += (tints[i][j] - c[j]) * k
		}
	}
	if y > 191 && y < 209 {
		switch {
		case x >= 28 && x < 92:
			c = [3]float64{0x4d, 0x8f, 0xc4}
		case x >= 92 && x < 156:
			c = [3]float64{0xec, 0x4b, 0x4f}
		case x >= 156 && x < 228:
			c = [3]float64{0xf2, 0xb2, 0x33}
		}
	}
	return c, true
}

func draw(size int) *image.NRGBA {
	m := image.NewNRGBA(image.Rect(0, 0, size, size))
	fine := 4
	if size < 64 {
		fine = 8
	}
	for py := 0; py < size; py++ {
		for px := 0; px < size; px++ {
			var sum [3]float64
			n := 0.0
			for i := 0; i < fine*fine; i++ {
				x := (float64(px) + (float64(i%fine)+.5)/float64(fine)) * 256 / float64(size)
				y := (float64(py) + (float64(i/fine)+.5)/float64(fine)) * 256 / float64(size)
				if c, ok := colourAt(x, y); ok {
					n++
					for j := range sum {
						sum[j] += c[j]
					}
				}
			}
			if n > 0 {
				m.SetNRGBA(px, py, color.NRGBA{uint8(sum[0]/n + .5), uint8(sum[1]/n + .5), uint8(sum[2]/n + .5), uint8(255*n/float64(fine*fine) + .5)})
			}
		}
	}
	return m
}

func put(b *bytes.Buffer, v ...any) {
	for _, x := range v {
		binary.Write(b, binary.LittleEndian, x)
	}
}

// packed gives one size of the icon the way Windows wants it: PNG for the big one, a bitmap for the rest.
func packed(size int) []byte {
	m, b := draw(size), &bytes.Buffer{}
	if size >= 256 {
		png.Encode(b, m)
		return b.Bytes()
	}
	put(b, uint32(40), int32(size), int32(2*size), uint16(1), uint16(32), uint32(0), uint32(0), int32(0), int32(0), uint32(0), uint32(0))
	for y := size - 1; y >= 0; y-- {
		for x := 0; x < size; x++ {
			c := m.NRGBAAt(x, y)
			b.Write([]byte{c.B, c.G, c.R, c.A})
		}
	}
	b.Write(make([]byte, (size+31)/32*4*size)) // the old one-bit mask, which the transparency replaces
	return b.Bytes()
}

func pad(b *bytes.Buffer) {
	for b.Len()%4 != 0 {
		b.WriteByte(0)
	}
}

func words(s string) []uint16 { return append(utf16.Encode([]rune(s)), 0) }

// block is one node of the version details: a name, a value and more nodes inside.
func block(name string, text bool, value []byte, inside ...[]byte) []byte {
	b, n, kind := &bytes.Buffer{}, len(value), uint16(0)
	if text {
		n, kind = n/2, 1
	}
	put(b, uint16(0), uint16(n), kind, words(name))
	pad(b)
	b.Write(value)
	for _, x := range inside {
		pad(b)
		b.Write(x)
	}
	binary.LittleEndian.PutUint16(b.Bytes(), uint16(b.Len()))
	return b.Bytes()
}

func details(version string) []byte {
	var n [4]uint32
	for i, s := range strings.Split(version, ".") {
		v, _ := strconv.Atoi(s)
		n[i] = uint32(v)
	}
	hi, lo := n[0]<<16|n[1], n[2]<<16|n[3]
	fixed := &bytes.Buffer{}
	put(fixed, uint32(0xFEEF04BD), uint32(0x10000), hi, lo, hi, lo, uint32(0x3F), uint32(0), uint32(0x40004), uint32(1), uint32(0), uint32(0), uint32(0))
	var list [][]byte
	for _, x := range [][2]string{{"FileDescription", title}, {"FileVersion", version}, {"InternalName", "wifi-congestion-pc"}, {"LegalCopyright", "MIT licence"},
		{"OriginalFilename", "wifi-congestion-pc.exe"}, {"ProductName", title}, {"ProductVersion", version}} {
		v := &bytes.Buffer{}
		put(v, words(x[1]))
		list = append(list, block(x[0], true, v.Bytes()))
	}
	lang := &bytes.Buffer{}
	put(lang, uint16(0x0809), uint16(1200)) // British English, Unicode
	return block("VS_VERSION_INFO", false, fixed.Bytes(), block("StringFileInfo", true, nil, block("080904b0", true, nil, list...)),
		block("VarFileInfo", true, nil, block("Translation", false, lang.Bytes())))
}

type item struct {
	kind, id uint32
	data     []byte
}

// object lays the resources out as three levels of folders (kind, number, language), then the data.
func object(items []item) []byte { // sorted by kind, then id
	var kinds []uint32
	count := map[uint32]int{}
	for _, x := range items {
		if count[x.kind]++; count[x.kind] == 1 {
			kinds = append(kinds, x.kind)
		}
	}
	const folder, entry = 16, 8
	names := folder + entry*len(kinds)
	langs := names + folder*len(kinds) + entry*len(items)
	leaves := langs + (folder+entry)*len(items)
	data := leaves + 16*len(items)

	s := &bytes.Buffer{}
	dir := func(n int) { put(s, uint32(0), uint32(0), uint16(0), uint16(0), uint16(0), uint16(n)) }
	const sub = 1 << 31
	dir(len(kinds))
	at := names
	for _, k := range kinds {
		put(s, k, uint32(at)|sub)
		at += folder + entry*count[k]
	}
	i := 0
	for _, k := range kinds {
		dir(count[k])
		for n := 0; n < count[k]; n++ {
			put(s, items[i].id, uint32(langs+(folder+entry)*i)|sub)
			i++
		}
	}
	for i := range items {
		dir(1)
		put(s, uint32(0x0809), uint32(leaves+16*i))
	}
	var fix []uint32 // where an address has to be filled in by the linker
	body := &bytes.Buffer{}
	for _, x := range items {
		for body.Len()%8 != 0 {
			body.WriteByte(0)
		}
		fix = append(fix, uint32(s.Len()))
		put(s, uint32(data+body.Len()), uint32(len(x.data)), uint32(0), uint32(0))
		body.Write(x.data)
	}
	s.Write(body.Bytes())
	for s.Len()%4 != 0 {
		s.WriteByte(0)
	}

	const head = 20 + 40
	relocs := head + s.Len()
	b := &bytes.Buffer{}
	put(b, uint16(0x8664), uint16(1), uint32(0), uint32(relocs+10*len(fix)), uint32(1), uint16(0), uint16(0))
	put(b, [8]byte{'.', 'r', 's', 'r', 'c'}, uint32(0), uint32(0), uint32(s.Len()), uint32(head), uint32(relocs), uint32(0), uint16(len(fix)), uint16(0), uint32(0x40000040))
	b.Write(s.Bytes())
	for _, f := range fix {
		put(b, f, uint32(0), uint16(3)) // an address counted from the start of the program
	}
	put(b, [8]byte{'.', 'r', 's', 'r', 'c'}, uint32(0), int16(1), uint16(0), uint8(3), uint8(0))
	put(b, uint32(4)) // an empty table of long names
	return b.Bytes()
}

func build(version string) []byte {
	sizes := []int{16, 20, 24, 32, 48, 64, 256}
	var items []item
	group := &bytes.Buffer{}
	put(group, uint16(0), uint16(1), uint16(len(sizes)))
	for i, n := range sizes {
		d := packed(n)
		items = append(items, item{3, uint32(i + 1), d})
		put(group, uint8(n), uint8(n), uint8(0), uint8(0), uint16(1), uint16(32), uint32(len(d)), uint16(i+1)) // 256 is written as 0
	}
	return object(append(items, item{14, 1, group.Bytes()}, item{16, 1, details(version)}))
}

func main() {
	if len(os.Args) != 2 || !regexp.MustCompile(`^\d{1,4}(\.\d{1,4}){1,3}$`).MatchString(os.Args[1]) {
		log.Fatal("give it a version, such as 1.6.0")
	}
	if err := os.WriteFile(out, build(os.Args[1]), 0o644); err != nil {
		log.Fatal(err)
	}
}
