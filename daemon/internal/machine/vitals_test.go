package machine

import (
	"net/url"
	"runtime"
	"strconv"
	"testing"
)

func TestAddLoadavg(t *testing.T) {
	v := url.Values{}
	addLoadavg(v, "0.52 1.5 12.333 1/467 12345\n")
	if v.Get("load1") != "0.52" || v.Get("load5") != "1.50" || v.Get("load15") != "12.33" {
		t.Fatalf("got %v", v)
	}
}

func TestAddLoadavgSkipsWhatIsntANumber(t *testing.T) {
	v := url.Values{}
	addLoadavg(v, "x -1 0.25")
	if v.Has("load1") || v.Has("load5") || v.Get("load15") != "0.25" {
		t.Fatalf("got %v", v)
	}
	v = url.Values{}
	addLoadavg(v, "")
	if len(v) != 0 {
		t.Fatalf("an empty file gave %v", v)
	}
}

func TestAddMeminfo(t *testing.T) {
	v := url.Values{}
	addMeminfo(v, "MemTotal:       16384000 kB\nMemFree:  100 kB\nMemAvailable:    4096000 kB\n")
	if v.Get("mem_total_mb") != "16000" || v.Get("mem_available_mb") != "4000" {
		t.Fatalf("got %v", v)
	}
}

func TestAddMeminfoNeedsBothAndSense(t *testing.T) {
	for _, s := range []string{
		"MemTotal: 1000 kB\n",
		"MemTotal: 1000 kB\nMemAvailable: 2000 kB\n",
		"MemTotal: 0 kB\nMemAvailable: 0 kB\n",
		"garbage",
	} {
		v := url.Values{}
		addMeminfo(v, s)
		if len(v) != 0 {
			t.Fatalf("%q gave %v", s, v)
		}
	}
}

func TestVitalsAlwaysHasTheCPUCount(t *testing.T) {
	v := Vitals()
	if v.Get("cpus") != strconv.Itoa(runtime.NumCPU()) {
		t.Fatalf("got %v", v)
	}
	if runtime.GOOS == "linux" && !v.Has("load1") {
		t.Fatalf("no load average on linux: %v", v)
	}
}
