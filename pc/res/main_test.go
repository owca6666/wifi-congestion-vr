package main

import (
	"bytes"
	"debug/pe"
	"testing"
)

func TestObject(t *testing.T) {
	b := build("1.2.3")
	f, err := pe.NewFile(bytes.NewReader(b))
	if err != nil {
		t.Fatal(err)
	}
	s := f.Section(".rsrc")
	if f.Machine != pe.IMAGE_FILE_MACHINE_AMD64 || s == nil || len(s.Relocs) != 9 || len(f.Symbols) != 1 {
		t.Fatalf("%+v", f)
	}
	wide := &bytes.Buffer{}
	put(wide, words("1.2.3"))
	if d, err := s.Data(); err != nil || bytes.Count(d, wide.Bytes()) != 2 {
		t.Error("the version isn't in it twice", err)
	}
	if m := draw(32); m.NRGBAAt(0, 0).A != 0 || m.NRGBAAt(16, 16).A != 255 {
		t.Error("the corners should be clear and the middle solid")
	}
}
