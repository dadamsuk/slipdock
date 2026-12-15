package executor

import (
	"fmt"
	"regexp"
	"strings"
)

var networkName = regexp.MustCompile(`^[A-Za-z0-9][A-Za-z0-9_.-]{0,127}$`)

// ValidContainerNetwork says why n can't be a runner's container network
// (the local file's runners.<name>.container_network), or nil: a network's
// name, or container:<name> to share another container's network. host is
// refused: it would put the job on the machine's own network, which the
// container executor is there to keep it off.
func ValidContainerNetwork(n string) error {
	name, shared := strings.CutPrefix(n, "container:")
	if !networkName.MatchString(name) {
		return fmt.Errorf("%q is not a network (a name, or container:<name>)", n)
	}
	if !shared && name == "host" {
		return fmt.Errorf("%q: a job never joins the machine's own network", n)
	}
	return nil
}
