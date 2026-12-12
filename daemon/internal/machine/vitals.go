package machine

import (
	"bufio"
	"net/url"
	"os"
	"runtime"
	"strconv"
	"strings"
)

// Vitals is how loaded this machine is, as the query parameters the daemon
// adds to its config ask (GET /api/machine/config, #4733): the load
// average and memory where the system tells it (Linux, from /proc), and
// the CPU count everywhere. The server only shows it.
func Vitals() url.Values {
	v := url.Values{}
	v.Set("cpus", strconv.Itoa(runtime.NumCPU()))
	if runtime.GOOS != "linux" {
		return v
	}
	if b, err := os.ReadFile("/proc/loadavg"); err == nil {
		addLoadavg(v, string(b))
	}
	if b, err := os.ReadFile("/proc/meminfo"); err == nil {
		addMeminfo(v, string(b))
	}
	return v
}

// addLoadavg reads /proc/loadavg's first three fields ("0.52 0.58 0.59
// 1/467 12345") into load1, load5 and load15. Anything else is skipped.
func addLoadavg(v url.Values, s string) {
	f := strings.Fields(s)
	for i, key := range []string{"load1", "load5", "load15"} {
		if i >= len(f) {
			return
		}
		if x, err := strconv.ParseFloat(f[i], 64); err == nil && x >= 0 {
			v.Set(key, strconv.FormatFloat(x, 'f', 2, 64))
		}
	}
}

// addMeminfo reads MemTotal and MemAvailable (in kB) from /proc/meminfo
// into mem_total_mb and mem_available_mb, both or neither.
func addMeminfo(v url.Values, s string) {
	kb := map[string]int64{}
	sc := bufio.NewScanner(strings.NewReader(s))
	for sc.Scan() {
		name, rest, ok := strings.Cut(sc.Text(), ":")
		if !ok || (name != "MemTotal" && name != "MemAvailable") {
			continue
		}
		f := strings.Fields(rest)
		if len(f) == 0 {
			continue
		}
		if n, err := strconv.ParseInt(f[0], 10, 64); err == nil && n >= 0 {
			kb[name] = n
		}
	}
	total, okT := kb["MemTotal"]
	free, okF := kb["MemAvailable"]
	if !okT || !okF || total == 0 || free > total {
		return
	}
	v.Set("mem_total_mb", strconv.FormatInt(total/1024, 10))
	v.Set("mem_available_mb", strconv.FormatInt(free/1024, 10))
}
