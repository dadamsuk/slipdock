package executor

import "testing"

func TestValidContainerNetwork(t *testing.T) {
	for _, ok := range []string{"bridge", "none", "builds", "my_net.1", "container:dind-run-1"} {
		if err := ValidContainerNetwork(ok); err != nil {
			t.Errorf("%q: %v", ok, err)
		}
	}
	for _, bad := range []string{"", "host", "container:", "container:-x", "ns:/proc/1/ns/net", "a b", "--privileged"} {
		if ValidContainerNetwork(bad) == nil {
			t.Errorf("%q: accepted", bad)
		}
	}
}
