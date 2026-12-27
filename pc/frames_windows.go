package main

import (
	"bufio"
	"fmt"
	"io"
	"math"
	"path/filepath"
	"runtime"
	"syscall"
	"time"
	"unsafe"
)

// frameTiming is Compositor_FrameTiming from Valve's openvr_capi.h.
type frameTiming struct {
	size, index, presents, mispresented, dropped, flags uint32
	at                                                  float64 // seconds, on SteamVR's own clock
	preGPU, postGPU, totalGPU, compositorGPU            float32
	compositorCPU, idleCPU                              float32
	work                                                float32 // from the game getting the headset's position to it handing over its picture
	_                                                   [9]float32
	_                                                   [80]byte
	_                                                   [3]uint32
}

const (
	background = 3   // an app that SteamVR doesn't wait for, and that never starts it
	history    = 128 // as many frames as SteamVR keeps
	settle     = 8   // the graphics card's times come a few frames late
	quitEvent  = 700
)

// steamVRFrames writes a line for each frame until SteamVR closes or stop does: the time, the
// milliseconds the processor and the graphics card worked on it, the time on SteamVR's own clock, and
// how many frames it marked as dropped. The function tables are Valve's.
func steamVRFrames(stop <-chan struct{}, out io.Writer) int {
	runtime.LockOSThread()
	if !vrRunning() {
		return noSteamVR
	}
	dir, _ := steamVRDirs()
	dll, _ := syscall.UTF16PtrFromString(filepath.Join(dir, "bin", "vrclient_x64.dll"))
	mod, _, _ := loadLibrary.Call(uintptr(unsafe.Pointer(dll)), 0, 8)
	if dir == "" || mod == 0 {
		return noSteamVR
	}
	factory, err := syscall.GetProcAddress(syscall.Handle(mod), "VRClientCoreFactory")
	if err != nil {
		return failed
	}
	var code int32
	core, _, _ := syscall.SyscallN(factory, cstr("IVRClientCore_003"), uintptr(unsafe.Pointer(&code)))
	if core == 0 {
		return failed
	}
	methods := *(**[4]uintptr)(pointer(core))
	if r, _, _ := syscall.SyscallN(methods[0], core, background, 0); int32(r) != 0 {
		return failed
	}
	defer syscall.SyscallN(methods[1], core)
	// Each version of a list has its functions in fixed places, so only ask for ones that were checked.
	find := func(names []string) (*[60]uintptr, int) {
		for i, n := range names {
			if t, _, _ := syscall.SyscallN(methods[3], core, cstr("FnTable:"+n), uintptr(unsafe.Pointer(&code))); t != 0 {
				return (*[60]uintptr)(pointer(t)), i
			}
		}
		return nil, 0
	}
	compositor, c := find([]string{"IVRCompositor_028", "IVRCompositor_029", "IVRCompositor_027"})
	system, s := find([]string{"IVRSystem_023", "IVRSystem_026", "IVRSystem_022"})
	if compositor == nil || system == nil {
		return failed
	}
	timings := compositor[[]int{10, 11, 9}[c]]
	poll, leaving := system[[]int{29, 30, 29}[s]], system[[]int{44, 47, 43}[s]]

	w := bufio.NewWriterSize(out, 1<<16)
	buf := make([]frameTiming, history)
	last, offset := uint32(0), math.Inf(1)
	tick := time.NewTicker(250 * time.Millisecond)
	defer tick.Stop()
	for i := 0; ; i++ {
		var event [32]uint64
		for k := 0; k < 1000; k++ {
			if ok, _, _ := syscall.SyscallN(poll, uintptr(unsafe.Pointer(&event[0])), 64); ok&0xff == 0 {
				break
			}
			if uint32(event[0]) == quitEvent {
				syscall.SyscallN(leaving)
				return isOff
			}
		}
		if i%8 == 7 && !vrRunning() {
			return isOff
		}
		buf[0].size = uint32(unsafe.Sizeof(buf[0]))
		now := float64(time.Now().UnixMicro()) / 1e6
		r, _, _ := syscall.SyscallN(timings, uintptr(unsafe.Pointer(&buf[0])), history)
		if n := min(int(uint32(r)), history); n > 0 {
			newest := buf[n-1]
			if newest.index+1000 < last {
				last, offset = 0, math.Inf(1) // SteamVR started counting again
			}
			// The two clocks are closest when the newest frame has only just been shown. Let the
			// difference creep, in case one of them runs a little fast.
			offset = math.Min(offset+0.00002, now-newest.at)
			for _, t := range buf[:n] {
				if t.index > last && t.index+settle <= newest.index {
					last = t.index
					fmt.Fprintf(w, "%.3f %.2f %.2f %.4f %d\n", t.at+offset, t.work, t.preGPU+t.postGPU, t.at, t.dropped)
				}
			}
			if w.Flush() != nil {
				return isOff // the app has gone
			}
		}
		select {
		case <-stop:
			return isOff
		case <-tick.C:
		}
	}
}
