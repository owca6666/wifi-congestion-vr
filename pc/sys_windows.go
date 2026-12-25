package main

import (
	"os"
	"os/exec"
	"path/filepath"
	"strings"
	"syscall"
	"unsafe"
)

var (
	kernel32    = syscall.NewLazyDLL("kernel32.dll")
	shell32     = syscall.NewLazyDLL("shell32.dll")
	user32      = syscall.NewLazyDLL("user32.dll")
	systemTimes = kernel32.NewProc("GetSystemTimes")
	memStatus   = kernel32.NewProc("GlobalMemoryStatusEx")
	shellExec   = shell32.NewProc("ShellExecuteW")
	messageBox  = user32.NewProc("MessageBoxW")
	enumWindows = user32.NewProc("EnumWindows")
	windowText  = user32.NewProc("GetWindowTextW")
	visible     = user32.NewProc("IsWindowVisible")
)

func wide(s string) uintptr {
	p, err := syscall.UTF16PtrFromString(s)
	if err != nil {
		return 0
	}
	return uintptr(unsafe.Pointer(p))
}

// steamDirs lists where Steam might be, best guess first.
func steamDirs() []string {
	var out []string
	var key syscall.Handle
	path, _ := syscall.UTF16PtrFromString(`Software\Valve\Steam`)
	if syscall.RegOpenKeyEx(syscall.HKEY_CURRENT_USER, path, 0, syscall.KEY_READ, &key) == nil {
		defer syscall.RegCloseKey(key)
		name, _ := syscall.UTF16PtrFromString("SteamPath")
		buf := make([]uint16, 1024)
		size, kind := uint32(len(buf)*2), uint32(0)
		if syscall.RegQueryValueEx(key, name, nil, &kind, (*byte)(unsafe.Pointer(&buf[0])), &size) == nil && kind == syscall.REG_SZ {
			out = append(out, filepath.FromSlash(syscall.UTF16ToString(buf)))
		}
	}
	for _, v := range []string{"ProgramFiles(x86)", "ProgramFiles"} {
		if d := os.Getenv(v); d != "" {
			out = append(out, filepath.Join(d, "Steam"))
		}
	}
	return out
}

// openShared opens a file without getting in the way: SteamVR can still write, rename or delete it.
func openShared(path string) (*os.File, error) {
	p, err := syscall.UTF16PtrFromString(path)
	if err != nil {
		return nil, err
	}
	h, err := syscall.CreateFile(p, syscall.GENERIC_READ,
		syscall.FILE_SHARE_READ|syscall.FILE_SHARE_WRITE|syscall.FILE_SHARE_DELETE,
		nil, syscall.OPEN_EXISTING, syscall.FILE_ATTRIBUTE_NORMAL, 0)
	if err != nil {
		return nil, &os.PathError{Op: "open", Path: path, Err: err}
	}
	return os.NewFile(uintptr(h), path), nil
}

func ticks(f syscall.Filetime) uint64 { return uint64(f.HighDateTime)<<32 | uint64(f.LowDateTime) }

// cpuTimes returns idle and total processor time so far.
func cpuTimes() (idle, total uint64, ok bool) {
	var i, k, u syscall.Filetime
	r, _, _ := systemTimes.Call(uintptr(unsafe.Pointer(&i)), uintptr(unsafe.Pointer(&k)), uintptr(unsafe.Pointer(&u)))
	return ticks(i), ticks(k) + ticks(u), r != 0 // kernel time includes idle time
}

func memoryUsed() float64 {
	var m struct {
		length, load                                                      uint32
		total, avail, totalPage, availPage, totalVirt, availVirt, availEx uint64
	}
	m.length = uint32(unsafe.Sizeof(m))
	if r, _, _ := memStatus.Call(uintptr(unsafe.Pointer(&m))); r == 0 {
		return -1
	}
	return float64(m.load)
}

func smiPath() string {
	for _, p := range []string{filepath.Join(os.Getenv("SystemRoot"), "System32", "nvidia-smi.exe"),
		filepath.Join(os.Getenv("ProgramFiles"), "NVIDIA Corporation", "NVSMI", "nvidia-smi.exe")} {
		if _, err := os.Stat(p); err == nil {
			return p
		}
	}
	return ""
}

func hide(c *exec.Cmd) {
	c.SysProcAttr = &syscall.SysProcAttr{HideWindow: true, CreationFlags: 0x08000000} // no console window
}

// openWindow shows the page in its own Edge window, or in the normal browser if Edge is missing.
func openWindow(url string) bool {
	r, _, _ := shellExec.Call(0, wide("open"), wide("msedge.exe"), wide("--app="+url), 0, 1)
	if r <= 32 {
		r, _, _ = shellExec.Call(0, wide("open"), wide(url), 0, 0, 1)
	}
	return r > 32
}

var (
	windowFound bool
	// Windows calls this for each window in turn, and stops when it returns 0.
	eachWindow = syscall.NewCallback(func(h, _ uintptr) uintptr {
		if v, _, _ := visible.Call(h); v == 0 {
			return 1
		}
		var buf [256]uint16
		windowText.Call(h, uintptr(unsafe.Pointer(&buf[0])), uintptr(len(buf)))
		// A normal browser adds its own name after the title. Other windows may mention the app further in.
		if strings.HasPrefix(syscall.UTF16ToString(buf[:]), appName) {
			windowFound = true
			return 0
		}
		return 1
	})
)

// windowOpen says whether the app's window still exists, minimised or not. Only the main loop calls it.
func windowOpen() bool {
	windowFound = false
	enumWindows.Call(eachWindow, 0)
	return windowFound
}

func showError(text string) {
	messageBox.Call(0, wide(text), wide(appName), 0x10)
}

func dataDir() string {
	if d := os.Getenv("LOCALAPPDATA"); d != "" {
		return filepath.Join(d, "WifiCongestionPC")
	}
	return filepath.Join(os.TempDir(), "WifiCongestionPC")
}

func testHeadset() string { return "" }

func testSite() string { return "" }
