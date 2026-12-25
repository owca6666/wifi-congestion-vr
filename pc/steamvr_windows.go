package main

import (
	"encoding/json"
	"os"
	"path/filepath"
	"runtime"
	"strings"
	"syscall"
	"unsafe"
)

var (
	loadLibrary = kernel32.NewProc("LoadLibraryExW")
	snapshot    = kernel32.NewProc("CreateToolhelp32Snapshot")
)

// vrRunning says whether SteamVR is running.
func vrRunning() bool {
	h, _, _ := snapshot.Call(2 /* processes */, 0)
	if syscall.Handle(h) == syscall.InvalidHandle {
		return false
	}
	defer syscall.CloseHandle(syscall.Handle(h))
	var e syscall.ProcessEntry32
	e.Size = uint32(unsafe.Sizeof(e))
	for err := syscall.Process32First(syscall.Handle(h), &e); err == nil; err = syscall.Process32Next(syscall.Handle(h), &e) {
		if strings.EqualFold(syscall.UTF16ToString(e.ExeFile[:]), "vrserver.exe") {
			return true
		}
	}
	return false
}

// steamVRDirs finds SteamVR and its settings the way Valve's own loader does.
func steamVRDirs() (program, config string) {
	b, err := os.ReadFile(filepath.Join(os.Getenv("LOCALAPPDATA"), "openvr", "openvrpaths.vrpath"))
	if err != nil {
		return
	}
	var v struct{ Runtime, Config []string }
	if json.Unmarshal(b, &v) != nil {
		return
	}
	first := func(dirs []string) string {
		for _, d := range dirs {
			if st, err := os.Stat(d); err == nil && st.IsDir() {
				return d
			}
		}
		return ""
	}
	return first(v.Runtime), first(v.Config)
}

func steamVRStatus() int {
	program, config := steamVRDirs()
	if program == "" {
		return noSteamVR
	}
	if config == "" {
		return failed
	}
	// Either file may be missing, which means off.
	list, _ := os.ReadFile(filepath.Join(config, "appconfig.json"))
	entry, _ := os.ReadFile(filepath.Join(config, "vrappconfig", appKey+".vrappconfig"))
	return savedAuto(list, entry)
}

func cstr(s string) uintptr {
	b := append([]byte(s), 0)
	keepAlive = append(keepAlive, b)
	return uintptr(unsafe.Pointer(&b[0]))
}

var keepAlive [][]byte // the helper is about to exit, so nothing needs freeing

// steamVRList runs in the helper copy. The function tables below come from Valve's public
// headers: ivrclientcore.h and openvr_capi.h (VR_IVRApplications_FnTable).
func steamVRList(what string) int {
	runtime.LockOSThread()
	dir, _ := steamVRDirs()
	if dir == "" {
		return noSteamVR
	}
	dll, _ := syscall.UTF16PtrFromString(filepath.Join(dir, "bin", "vrclient_x64.dll"))
	mod, _, _ := loadLibrary.Call(uintptr(unsafe.Pointer(dll)), 0, 8 /* look for its other files next to it */)
	if mod == 0 {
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
	// A C++ object: its first field points to its list of functions, and each takes the object first.
	methods := *(**[4]uintptr)(pointer(core))
	const start, cleanup, getInterface = 0, 1, 3
	const utility = 4 // use SteamVR's settings and app list without starting VR
	if r, _, _ := syscall.SyscallN(methods[start], core, utility, 0); int32(r) != 0 {
		return failed
	}
	defer syscall.SyscallN(methods[cleanup], core)
	var t uintptr
	for _, v := range []string{"FnTable:IVRApplications_008", "FnTable:IVRApplications_007"} { // the part used here is the same in both
		if t == 0 {
			t, _, _ = syscall.SyscallN(methods[getInterface], core, cstr(v), uintptr(unsafe.Pointer(&code)))
		}
	}
	if t == 0 {
		return failed
	}
	apps := (*[19]uintptr)(pointer(t))
	const add, remove, setAuto, getAuto = 0, 1, 17, 18
	key, file := cstr(appKey), cstr(manifestPath())
	switch what {
	case "on":
		syscall.SyscallN(apps[add], file, 0)
		syscall.SyscallN(apps[setAuto], key, 1)
	case "off":
		syscall.SyscallN(apps[setAuto], key, 0)
	}
	on, _, _ := syscall.SyscallN(apps[getAuto], key)
	if what == "off" {
		syscall.SyscallN(apps[remove], file)
	}
	if on&0xff != 0 { // only the lowest byte of a C++ bool means anything
		return isOn
	}
	return isOff
}

// pointer turns an address that SteamVR gave us into a Go pointer. It isn't Go memory, so it never moves.
func pointer(p uintptr) unsafe.Pointer { return *(*unsafe.Pointer)(unsafe.Pointer(&p)) }
