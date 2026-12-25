package main

import "testing"

func TestNewer(t *testing.T) {
	for _, c := range []struct {
		a, b string
		want bool
	}{{"1.10", "1.9", true}, {"1.9", "1.10", false}, {"1.5", "1.5", false}, {"1.5.1", "1.5", true}, {"1.5", "1.5.0", false}, {"2.0", "1.99", true}, {"0.0", "1.5", false}} {
		if newer(c.a, c.b) != c.want {
			t.Error(c)
		}
	}
}
