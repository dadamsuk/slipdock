package runner

import (
	"context"
	"crypto/ed25519"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"os"
	"os/exec"
	"path/filepath"
	"runtime"
	"strings"
	"sync"
	"time"

	"github.com/dadamsuk/slipdock/daemon/internal/daemonlog"
	"github.com/dadamsuk/slipdock/daemon/internal/daemonstate"
	"github.com/dadamsuk/slipdock/daemon/internal/executor"
	"github.com/dadamsuk/slipdock/daemon/internal/intent"
	"github.com/dadamsuk/slipdock/daemon/internal/link"
	"github.com/dadamsuk/slipdock/daemon/internal/machine"
	"github.com/dadamsuk/slipdock/daemon/internal/release"
)

// Worker is one runner's loop: claim a job, run it, report it, claim the
// next. One job at a time.
type Worker struct {
	Runner  Runner
	Client  *Client
	Local   machine.Local
	Version string
	// JobsDir holds each runner's job log, owner-only.
	JobsDir string
	// Home is the daemon's own account's home. Transcripts and skills are
	// found from the home of the account jobs run as: this one, except
	// under the user executor.
	Home string
	// SharedDir: another of the machine's runners works in the same
	// directory, so worktree "auto" means a worktree per job.
	SharedDir bool

	Logf     func(format string, a ...any)
	Getenv   func(string) string
	LookPath func(string) (string, error)
	Exec     execFunc
	// Executor runs the job's processes (default: the one the runner's
	// config names, made from Local; New's error, if any, fails each job
	// before anything runs). Launcher is the slipdock-runner binary, which
	// confines a job on Linux (default: this one).
	Executor    executor.Executor
	executorErr error
	Launcher    string
	GOOS        string
	// Images are the machine's allow-list for the container executor
	// (its ceiling's container_images), which Build sets. MachineDir is
	// the daemon's own directory, never mounted into a container
	// (default: JobsDir's parent).
	Images     []string
	MachineDir string
	// Tiers are the ceiling's limits by the trust tier of a job's prompt
	// (#3516), which Build sets: none means every job runs as the runner
	// says.
	Tiers map[string]machine.Tier
	// Offered are the executors the machine's ceiling offers, which Build
	// sets: a verify job needs the container (#3522).
	Offered []string
	// CIWait is how long a verify job's pull request's checks are waited
	// for before the job starts (30 minutes), read every CIPoll (30 s).
	CIWait, CIPoll time.Duration
	// VerifyDir is where a verify job's clone is made (default: the
	// system's temporary directory). A test points it at its own, so a
	// clone a killed run left can't reach another test (#3668).
	VerifyDir string
	// verify marks a verify job's worker (forVerify): its container mounts
	// the agent's login alone. jobToken is the job's own token, which a
	// transcript never carries.
	verify   bool
	jobToken string
	// newExecutor makes the executor (executor.New): a test's stands in.
	newExecutor func(string, executor.Settings) (executor.Executor, error)
	// Owner is the boards' owners' passkeys the person at the machine
	// pinned in its ceiling (#3533), which Build sets. With any, a job the
	// server says is owner tier runs as owner only when its card's text is
	// signed by one of them (ownerCheck); otherwise as member.
	Owner intent.Pin
	// allowHosts are the job's tier's allow_hosts, and egress its proxy,
	// under a network allowlist (#3517).
	allowHosts []string
	egress     *executor.Egress
	// hookContainer: the job is below owner tier and its executor isn't
	// the container, so its hooks run in a container of their own (the
	// after hook since #3518, the before hook since #3560), hookEx, which
	// prepare makes.
	hookContainer bool
	hookEx        executor.Executor
	// ReleaseKey is the project's release key, which the server's CLI is
	// checked against before it is installed (default release.Key).
	ReleaseKey func() (ed25519.PublicKey, error)

	// The protocol's pace, as the shell runner's defaults.
	Wait            int           // seconds a claim waits for a job (25)
	Heartbeat       time.Duration // between heartbeats (20 s)
	TranscriptEvery time.Duration // between transcript sends (60 s; < 0 off)
	Grace           time.Duration // between asking a job to stop and making it (10 s)
	LogTail         int           // bytes of log a heartbeat carries (8000)
	Tick            time.Duration // how often a running job is looked at (1 s)
	// Timeout overrides the config's timeout_minutes (tests).
	Timeout time.Duration
	// DriftEvery is how long the user executor keeps the skills' and the
	// CLI's sums between jobs (driftEvery); Now is the clock (time.Now).
	DriftEvery time.Duration
	Now        func() time.Time
	sums       driftSums
	// held is the job the worker holds, as its job.json says (#2652).
	held *daemonstate.Job
	// Sleep waits between claims that failed; it returns early when ctx ends.
	Sleep func(context.Context, time.Duration) error
	// Holds are the daemon's holds on claiming while its agent can't run
	// (#2920), shared by its runners (default: the worker's own).
	Holds *Holds
	// Lanes are the machine's job worktrees, shared by its runners: which
	// are in use, and which were left with uncommitted changes (#3489;
	// default: the worker's own, listed in MachineDir).
	Lanes *Lanes
	// QuickExit is how soon an agent that exits non-zero before a tool
	// call reads as the machine's trouble (quickExit; < 0 off).
	QuickExit time.Duration
	// usernsCheck is the command that tells whether a job may make an
	// unprivileged user namespace, which Codex's Linux sandbox needs
	// (codexUserns; default unshare -Ur true).
	usernsCheck []string
}

// Defaults fills what wasn't set.
func (w *Worker) defaults() {
	if w.Wait == 0 {
		w.Wait = 25
	}
	if w.Heartbeat == 0 {
		w.Heartbeat = 20 * time.Second
	}
	if w.TranscriptEvery == 0 {
		w.TranscriptEvery = 60 * time.Second
	}
	if w.Grace == 0 {
		w.Grace = 10 * time.Second
	}
	if w.LogTail == 0 {
		w.LogTail = 8000
	}
	if w.Tick == 0 {
		w.Tick = time.Second
	}
	if w.Logf == nil {
		w.Logf = func(string, ...any) {}
	}
	if w.Getenv == nil {
		w.Getenv = os.Getenv
	}
	if w.LookPath == nil {
		w.LookPath = exec.LookPath
	}
	if w.GOOS == "" {
		w.GOOS = runtime.GOOS
	}
	if w.Launcher == "" {
		w.Launcher, _ = os.Executable()
	}
	if w.Executor == nil && w.executorErr == nil {
		newExecutor := executor.New
		if w.newExecutor != nil {
			newExecutor = w.newExecutor
		}
		w.Executor, w.executorErr = newExecutor(w.Runner.Config.Executor, w.executorSettings())
	}
	if w.Exec == nil {
		w.Exec = realExec
		if w.Executor != nil {
			w.Exec = w.Executor.Exec
		}
	}
	if w.Sleep == nil {
		w.Sleep = sleepCtx
	}
	if w.ReleaseKey == nil {
		w.ReleaseKey = release.Key
	}
	if w.DriftEvery == 0 {
		w.DriftEvery = driftEvery
	}
	if w.Now == nil {
		w.Now = time.Now
	}
	if w.Holds == nil {
		w.Holds = NewHolds()
	}
	if w.QuickExit == 0 {
		w.QuickExit = quickExit
	}
	if w.Lanes == nil {
		w.Lanes = NewLanes(w.machineDir())
	}
}

// machineDir is the daemon's own directory: MachineDir, else JobsDir's
// parent, else "" (none).
func (w *Worker) machineDir() string {
	if w.MachineDir == "" && w.JobsDir != "" {
		return filepath.Dir(w.JobsDir)
	}
	return w.MachineDir
}

// executorSettings are what the executor needs from the machine's files.
func (w *Worker) executorSettings() executor.Settings {
	return w.settingsFor(w.Runner.Config.Executor)
}

// settingsFor are the settings for the executor name, from the runner's
// config and the machine's local file.
func (w *Worker) settingsFor(name string) executor.Settings {
	s := executor.Settings{GOOS: w.GOOS, Home: w.Home, Getenv: w.Getenv, LookPath: w.LookPath, Launcher: w.Launcher,
		Repo: w.Runner.Config.Directory}
	if u := w.Local.User; u != nil {
		s.Account, s.AccountHome, s.AccountPath = u.Name, u.Home, u.Path
	}
	s.Writable = w.confinedWritable()
	s.Protected = w.protected()
	if name == executor.Confined {
		// The daemon's copy of the CLI, the jobs' when it is there.
		if cli := w.daemonCLI(); cli != "" {
			s.Readable = append(s.Readable, filepath.Dir(cli))
		}
	}
	if name == executor.Container {
		w.containerSettings(&s)
		if w.verify {
			w.verifyLogins(&s)
		}
	}
	s.Egress = w.egress
	return s
}

// containerSettings are the container executor's: the runner's image and
// network, the machine's allow-list, and the local file's container block.
func (w *Worker) containerSettings(s *executor.Settings) {
	c := w.Runner.Config
	s.Image, s.Images, s.NetworkOff, s.Agent = c.Image, w.Images, c.Network == "off", c.Agent
	s.Network = w.Local.Runners[w.Runner.Name].ContainerNetwork
	if ct := w.Local.Container; ct != nil {
		s.Runtime, s.Pull, s.Login, s.PassEnv = ct.Runtime, ct.Pull, ct.Login, ct.Env
	}
	s.CLI = w.Local.CLI
	if s.CLI == "" {
		if p, err := w.LookPath("slipdock"); err == nil && filepath.IsAbs(p) {
			s.CLI = p
		}
	}
}

// protected is the daemon's own directory (the machine key) and its jobs'
// logs, which a container never mounts and a confined job never reads.
func (w *Worker) protected() []string {
	var out []string
	for _, p := range []string{w.machineDir(), w.JobsDir} {
		if p != "" {
			out = append(out, p)
		}
	}
	return out
}

// jobHome is the home of the account jobs run as.
func (w *Worker) jobHome() string {
	if w.Executor != nil {
		return w.Executor.Home()
	}
	return w.Home
}

// files reads the files of the account jobs run as.
func (w *Worker) files() executor.Files {
	if w.Executor != nil {
		return w.Executor.Files()
	}
	return executor.LocalFiles
}

// driftFiles read the skills and the CLI a claim reports. A container job
// uses the machine's own, mounted read-only, which the job can't change.
func (w *Worker) driftFiles() executor.Files {
	if w.Executor != nil && w.Executor.Name() == executor.Container {
		return executor.LocalFiles
	}
	return w.files()
}

// secrets are what a job's uploads must never carry: the machine's (the
// machine key, the daemon's own CLI tokens) and, under the user executor,
// the account's CLI tokens too.
func (w *Worker) secrets() []string {
	s := machineSecrets(w.Client.Key, w.Home, w.Getenv, executor.LocalFiles)
	if w.jobToken != "" {
		s = append(s, w.jobToken)
	}
	if w.verify {
		s = append(s, w.liveSecrets()...)
	}
	if w.Executor != nil && w.Executor.Name() == executor.User {
		s = append(s, machineSecrets("", w.Executor.Home(), func(string) string { return "" }, w.Executor.Files())...)
	}
	return longestFirst(s)
}

func sleepCtx(ctx context.Context, d time.Duration) error {
	t := time.NewTimer(d)
	defer t.Stop()
	select {
	case <-ctx.Done():
		return ctx.Err()
	case <-t.C:
		return nil
	}
}

func realExec(ctx context.Context, dir, name string, args ...string) (string, error) {
	cmd := exec.CommandContext(ctx, name, args...)
	cmd.Dir = dir
	out, err := cmd.CombinedOutput()
	return string(out), err
}

func (w *Worker) say(format string, a ...any) {
	level, format := daemonlog.Split(format)
	w.Logf(levelMarker(level)+"runner %s (#%d): %s", w.Runner.Name, w.Runner.ID, fmt.Sprintf(format, a...))
}

// levelMarker is the marker that logs a line at level (daemonlog.Split).
func levelMarker(level daemonlog.Level) string {
	switch level {
	case daemonlog.Debug:
		return "debug: "
	case daemonlog.Warn:
		return "warn: "
	case daemonlog.Error:
		return "error: "
	}
	return ""
}

// Run claims and runs jobs until ctx ends (nil), or the server refuses the
// runner (a *Refused: the machine revoked, or the runner no longer the
// machine's). A claim that fails otherwise is tried again, backing off to
// a minute; the channel to the server waking (the machine woke from sleep,
// #2807) ends the wait at once and starts the backoff again. While the
// runner's agent can't run (a hold, #2920) it claims nothing.
func (w *Worker) Run(ctx context.Context) error {
	w.defaults()
	backoff := time.Second
	w.say("taking jobs from %s (pool %s, board #%d)", w.Client.Server, w.Runner.Pool, w.Runner.BoardID)
	if err := w.canVerify(); err != nil && w.Runner.Config.Agent != verifyKind {
		w.say("taking no verify jobs: %v", err)
	}
	for ctx.Err() == nil {
		if until := w.Holds.Until(w.Runner.Config.Agent); until.After(w.Now()) {
			w.say("warn: taking no job until %s: the agent %s can't run on this machine (restart the daemon to try sooner)",
				until.Format(time.RFC3339), w.Runner.Config.Agent)
			if w.Sleep(ctx, until.Sub(w.Now())) != nil {
				return nil
			}
			continue
		}
		woken := w.Client.woken()
		headers := claimHeaders(w.kinds(), w.Version, w.drift())
		job, info, err := w.Client.Claim(ctx, w.Runner.ID, headers, w.Wait)
		var refusal *Refused
		switch {
		case ctx.Err() != nil:
			return nil
		case errors.As(err, &refusal):
			return err
		case err != nil:
			w.say("warn: could not reach the queue (%v); trying again in %s", err, backoff)
			woke, err := link.Pause(ctx, w.Sleep, woken, backoff)
			switch {
			case err != nil:
				return nil
			case woke:
				w.say("trying the queue again now: the connection to the server was renewed")
				backoff = time.Second
			default:
				backoff = min(backoff*2, time.Minute)
			}
		case job == nil:
			backoff = time.Second
			if info.RetryAfter > 0 && w.Sleep(ctx, info.RetryAfter) != nil {
				return nil
			}
		default:
			backoff = time.Second
			if w.giveBack(ctx, job) {
				continue
			}
			w.runJob(ctx, job)
			w.sums = driftSums{} // read the skills and the CLI again
		}
	}
	return nil
}

// giveBack hands back, unrun, an agent job claimed while the agent is held
// (#2920): a sibling runner hit the limit while this one waited in its
// claim. The job goes back to the queue as the hold's trouble, and the
// backoff isn't touched, since the agent wasn't run. Merges, releases and
// probes don't run the agent, so they run.
func (w *Worker) giveBack(ctx context.Context, job *Job) bool {
	if job.Kind == "merge" || job.Kind == ReleaseKind || job.Kind == ProbeKind {
		return false
	}
	tr, held := w.Holds.Held(w.Runner.Config.Agent, w.Now())
	if !held {
		return false
	}
	w.say("job #%d: given back unrun: the %s runners take no job until %s", job.ID, w.Runner.Config.Agent, tr.until.Format(time.RFC3339))
	text := fmt.Sprintf("slipdock-runner: given back unrun, as the agent %s is held on this machine until %s (%s); its card untouched",
		w.Runner.Config.Agent, tr.until.Format(time.RFC3339), tr.reason)
	sleep := func(d time.Duration) { _ = w.Sleep(ctx, d) }
	red := newRedactor(w.secrets(), []string{job.Token})
	if err := w.Client.Requeue(ctx, w.Runner.ID, job.ID, 0, tr.kind, tr.until, red.text(tr.reason), red.text(text), sleep); err != nil {
		w.say("warn: job #%d: could not give it back: %v", job.ID, err)
	}
	return true
}

func (w *Worker) skillsDir() string {
	if w.Local.SkillsDir != "" {
		return w.Local.SkillsDir
	}
	return filepath.Join(w.jobHome(), ".claude", "skills")
}

func (w *Worker) cliPath() string {
	if w.Local.CLI != "" {
		return w.Local.CLI
	}
	if w.usesDaemonCLI() {
		return w.daemonCLI() // the server's, kept current (#2631)
	}
	if w.Executor != nil && w.Executor.Name() == executor.Container {
		p, _ := w.LookPath("slipdock")
		return p // the machine's, mounted over the image's
	}
	var p string
	if w.Executor != nil {
		p, _ = w.Executor.Resolve("slipdock")
	} else {
		p, _ = w.LookPath("slipdock")
	}
	if !filepath.IsAbs(p) {
		return ""
	}
	return p
}

func (w *Worker) transcriptsDir() string {
	if w.Local.Transcripts != "" {
		return w.Local.Transcripts
	}
	if d := w.Getenv("CLAUDE_CONFIG_DIR"); d != "" && (w.Executor == nil || w.Executor.Name() != executor.User) {
		return filepath.Join(d, "projects")
	}
	return filepath.Join(w.jobHome(), ".claude", "projects")
}

// jobRun is one job in flight: its log file, and what the after hook and
// the finish need.
type jobRun struct {
	job     *Job
	log     *os.File
	logPath string
	// redact is the job's redactor, which everything it uploads goes
	// through: the log's tail and the transcript.
	redact  *redactor
	env     []string
	dir     string
	lane    *lane
	after   *machine.Command
	scratch string
	// extra are the job's own variables besides the daemon's usual ones:
	// a verify job's token, server and pull request (#3522).
	extra []string
	// tripped is where the job's proxy saw one of its fake credentials
	// (#3524), "" until then; trips tells watch, which stops the job.
	tripMu  sync.Mutex
	tripped string
	trips   chan struct{}
}

// trip is the proxy seeing one of the job's fake credentials: the first
// is kept, and the job is stopped.
func (j *jobRun) trip(what string) {
	j.tripMu.Lock()
	defer j.tripMu.Unlock()
	if j.tripped != "" {
		return
	}
	j.tripped = what
	if j.trips != nil {
		select {
		case j.trips <- struct{}{}:
		default:
		}
	}
}

// trippedOn is where the job's fake credentials were seen, or "".
func (j *jobRun) trippedOn() string {
	if j == nil {
		return ""
	}
	j.tripMu.Lock()
	defer j.tripMu.Unlock()
	return j.tripped
}

func (j *jobRun) note(line string) {
	line = strings.TrimRight(line, "\n")
	if line != "" {
		fmt.Fprintln(j.log, line)
	}
}

// runJob runs one claimed job and reports how it ended. Whatever happens,
// the server hears of it, unless the daemon itself is stopping: then the
// job is stopped and nothing is said, so its lease runs out and it goes
// back to the queue for another runner.
func (w *Worker) runJob(ctx context.Context, job *Job) {
	dir := filepath.Join(w.JobsDir, fmt.Sprint(w.Runner.ID))
	w.held = &daemonstate.Job{ID: job.ID, CardID: job.CardID, Kind: job.Kind, Started: w.Now().UTC()}
	defer w.letGo()
	if err := os.MkdirAll(dir, 0o700); err != nil {
		w.say("error: job #%d: can't make %s: %v", job.ID, dir, err)
		w.finish(ctx, job, nil, 1, "failed", "", "slipdock-runner: can't make the job's log: "+err.Error())
		return
	}
	logPath := filepath.Join(dir, "job.log")
	f, err := os.OpenFile(logPath, os.O_CREATE|os.O_TRUNC|os.O_RDWR, 0o600)
	if err != nil {
		w.say("error: job #%d: can't open %s: %v", job.ID, logPath, err)
		w.finish(ctx, job, nil, 1, "failed", "", "slipdock-runner: can't open the job's log: "+err.Error())
		return
	}
	defer f.Close()
	w.recordJob()
	j := &jobRun{job: job, log: f, logPath: logPath, dir: w.Runner.Config.Directory, trips: make(chan struct{}, 1),
		redact: newRedactor(w.secrets(), []string{job.Token})}

	kinds := w.kinds()
	if !contains(kinds, job.Kind) {
		w.say("job #%d: kind %q isn't one this runner takes (%s): refused, nothing run", job.ID, job.Kind, strings.Join(kinds, ", "))
		j.note(fmt.Sprintf("no such job kind: %s (this runner takes %s)", job.Kind, strings.Join(kinds, ", ")))
		w.finish(ctx, job, j, 127, "failed", "", "")
		return
	}
	sum := sha256.Sum256([]byte(job.Prompt))
	w.say("job #%d: %s for card #%d in %s (prompt sha256 %s)", job.ID, job.Kind, job.CardID, j.dir, hex.EncodeToString(sum[:])[:16])
	if job.Kind == "merge" {
		w.runMerge(ctx, j)
		return
	}
	if job.Kind == ReleaseKind {
		w.runRelease(ctx, j)
		return
	}
	if job.Kind == ProbeKind {
		w.runProbe(ctx, j)
		return
	}
	w.ownerCheck(ctx, j)
	if job.Kind == verifyKind && w.Runner.Config.Agent != verifyKind {
		w.runVerify(ctx, j)
		return
	}
	jw, err := w.forTier(job)
	if err == nil && jw.Runner.Config.Network == machine.NetworkAllowlist {
		var stop func()
		if stop, err = jw.startEgress(ctx, j); err == nil {
			defer stop()
		}
	}
	if err != nil {
		w.say("job #%d: %v", job.ID, err)
		j.note("slipdock-runner: " + err.Error())
		w.finish(ctx, job, j, 127, "failed", "", "")
		return
	}
	jw.runAgent(ctx, j)
}

// ownerCheck holds a job the server says is owner tier to member unless
// the machine can check for itself that the card's text is the owner's
// (#3533): with owner keys pinned, it fetches the card's signed text and
// verifies the signature against them. The signature is necessary, not
// sufficient: a job the server puts below owner stays there. No keys
// pinned: the server's tier, as before. The reason a job is held to
// member goes to the daemon's log and the job's.
func (w *Worker) ownerCheck(ctx context.Context, j *jobRun) {
	job := j.job
	if len(w.Owner.Keys) == 0 || job.Tier != "owner" {
		return
	}
	reason := ""
	switch s, err := w.Client.Intent(ctx, w.Runner.ID, job.ID); {
	case err != nil:
		reason = "couldn't fetch the card's signed text: " + err.Error()
	default:
		f, a, err := s.Parts()
		if err == nil {
			err = intent.Verify(w.Owner, f, a, job.CardID, w.Now())
		}
		if err != nil {
			reason = err.Error()
		}
	}
	if reason == "" {
		w.say("job #%d: the card's text is signed by a pinned owner key: owner tier", job.ID)
		j.note("slipdock-runner: the card's text is signed by a pinned owner key: owner tier")
		return
	}
	job.Tier = "member"
	w.say("warn: job #%d: held to trust tier member, not owner: %s", job.ID, reason)
	j.note("slipdock-runner: held to trust tier member, not owner: " + reason)
}

// forTier is the worker an agent job runs on (#3516): this one when the
// ceiling has no tiers; else a copy under the limits of the job's trust
// tier (anyone, when the server doesn't say), its executor, its highest
// permission mode and its network. A tier the ceiling doesn't name is an
// error: the job is refused.
func (w *Worker) forTier(job *Job) (*Worker, error) {
	tw, err := w.tierLimits(job)
	if err != nil {
		return nil, err
	}
	return tw.hookLimits(job)
}

// hookLimits holds the hooks of a job below owner tier to a container:
// the after hook runs what the agent wrote (#3518), and the before hook
// runs the branch as a previous job's agent left it, on a reworked card
// (#3560); neither agent's text is the owner's. A job whose executor is
// the container already runs its hooks there. With no container offered,
// or no allowed image for one, the job is refused before anything runs.
// An owner-tier job's hooks run as the runner says.
func (w *Worker) hookLimits(job *Job) (*Worker, error) {
	c := w.Runner.Config
	if job.Tier == "owner" || (c.AfterHook == "" && c.BeforeHook == "") || c.Executor == executor.Container {
		return w, nil
	}
	hooks := hookNames(c)
	tier := job.Tier
	if tier == "" {
		tier = "anyone"
	}
	why := ""
	goos := w.GOOS
	if goos == "" {
		goos = runtime.GOOS
	}
	switch {
	case !contains(w.Offered, executor.Container):
		why = "this machine's ceiling offers no container"
	case executor.Supported(executor.Container, goos) != nil:
		why = executor.Supported(executor.Container, goos).Error()
	case c.Network == machine.NetworkAllowlist && goos != "linux":
		why = "a container holds a hook to the network allowlist on Linux only, not " + goos
	default:
		if err := executor.ImageAllowed(c.Image, w.Images); err != nil {
			why = "the runner's image: " + err.Error()
		}
	}
	if why != "" {
		return nil, fmt.Errorf("a job of trust tier %s runs the runner's %s in a container, and %s, so the job was not run", tier, hooks, why)
	}
	verb := "runs"
	if c.AfterHook != "" && c.BeforeHook != "" {
		verb = "run"
	}
	w.say("job #%d: trust tier %s: the %s %s in a container (image %s)", job.ID, tier, hooks, verb, c.Image)
	jw := *w
	jw.hookContainer, jw.hookEx = true, nil
	return &jw, nil
}

// hookNames names the runner's hooks, for the log: "after hook",
// "before hook", or "before and after hooks".
func hookNames(c Config) string {
	switch {
	case c.BeforeHook != "" && c.AfterHook != "":
		return "before and after hooks"
	case c.BeforeHook != "":
		return "before hook"
	default:
		return "after hook"
	}
}

// tierLimits is the worker under the ceiling's limits for the job's tier.
func (w *Worker) tierLimits(job *Job) (*Worker, error) {
	if len(w.Tiers) == 0 {
		return w, nil
	}
	tier := job.Tier
	if tier == "" {
		tier = "anyone"
	}
	t, ok := w.Tiers[tier]
	if !ok {
		return nil, fmt.Errorf("the machine's ceiling sets nothing for a job of trust tier %q, so the job was not run", tier)
	}
	c := w.Runner.Config
	if t.Executor != "" {
		c.Executor = t.Executor
	}
	if t.MaxPermissionMode != "" && machine.ModeRank(c.PermissionMode) > machine.ModeRank(t.MaxPermissionMode) {
		c.PermissionMode = t.MaxPermissionMode
	}
	if t.Network != "" {
		c.Network = t.Network
	}
	if c.Network == machine.NetworkOff && c.Executor != executor.Container {
		return nil, fmt.Errorf("trust tier %q turns the network off, which needs the container executor (the runner's is %q), so the job was not run",
			tier, c.Executor)
	}
	allowlist := c.Network == machine.NetworkAllowlist
	if allowlist && !contains(machine.AllowlistExecutors, c.Executor) {
		return nil, fmt.Errorf("trust tier %q holds the network to an allowlist, which needs the confined or container executor (the runner's is %q), so the job was not run",
			tier, executorName(c.Executor))
	}
	network := c.Network
	if network == "" {
		network = machine.NetworkOn
	}
	w.say("job #%d: trust tier %s: executor %s, permission mode %s, network %s", job.ID, tier, executorName(c.Executor), c.PermissionMode, network)
	if c == w.Runner.Config && !allowlist {
		return w, nil
	}
	jw := *w
	jw.Runner.Config = c
	if allowlist {
		// Always a copy: the job's proxy is its own.
		jw.allowHosts = append([]string(nil), t.AllowHosts...)
	}
	if c.Executor != w.Runner.Config.Executor || c.Network != w.Runner.Config.Network {
		jw.Executor, jw.executorErr, jw.Exec = nil, nil, nil
		jw.defaults()
	}
	return &jw, nil
}

func executorName(e string) string {
	if e == "" {
		return executor.Me
	}
	return e
}

// prepare checks everything the job needs before anything runs: the agent's
// program and every hook the runner names must be defined on this machine,
// and the directory must be there. The error is why the job didn't start.
func (w *Worker) prepare(j *jobRun) ([]string, *machine.Command, error) {
	c := w.Runner.Config
	if w.executorErr != nil {
		return nil, nil, fmt.Errorf("executor %q: %v, so the job was not run", c.Executor, w.executorErr)
	}
	if err := w.Executor.Ready(); err != nil {
		return nil, nil, fmt.Errorf("executor %s: %v, so the job was not run", w.Executor.Name(), err)
	}
	hookEx, err := w.hookExecutor()
	if err != nil {
		return nil, nil, fmt.Errorf("the hooks' container: %v, so the job was not run", err)
	}
	agent, ok := w.Local.Agent(c.Agent)
	if !ok {
		return nil, nil, fmt.Errorf("agent %q is not defined in this machine's %s, so the job was not run", c.Agent, machine.LocalFile)
	}
	path, err := w.Executor.Resolve(agent.Path)
	if err != nil {
		return nil, nil, fmt.Errorf("agent %q: %s is not on the PATH of the account jobs run as, so the job was not run", c.Agent, agent.Path)
	}
	var before *machine.Command
	for _, h := range []struct {
		which, name string
		set         **machine.Command
	}{{"before", c.BeforeHook, &before}, {"after", c.AfterHook, &j.after}} {
		if h.name == "" {
			continue
		}
		hook, ok := w.Local.Hook(h.name)
		if !ok {
			return nil, nil, fmt.Errorf("the %s hook %q is not defined in this machine's %s, so the job was not run", h.which, h.name, machine.LocalFile)
		}
		resolved, err := hookEx.Resolve(hook.Path)
		if err != nil {
			return nil, nil, fmt.Errorf("the %s hook %q: %s is not on the PATH, so the job was not run", h.which, h.name, hook.Path)
		}
		hook.Path = resolved
		*h.set = &hook
	}
	if !w.Executor.IsDir(c.Directory) {
		return nil, nil, fmt.Errorf("the working directory %s is not there, so the job was not run", c.Directory)
	}
	argv, err := w.agentCommand(c, agent, path, j.job)
	if err != nil {
		return nil, nil, err
	}
	return argv, before, nil
}

// prompt is the server's prompt, with this runner's standing instructions
// after it, except on a verify job, whose agent checks the work rather than
// doing it.
func (w *Worker) prompt(job *Job) string {
	if ins := strings.TrimSpace(w.Runner.Config.Instructions); ins != "" && job.Kind != "verify" {
		return job.Prompt + "\n\n" + ins
	}
	return job.Prompt
}

// model is the local file's model for the card's profile, else the runner's.
func (w *Worker) model(job *Job) string {
	if m := w.Local.Models[job.Profile]; job.Profile != "" && m != "" {
		return m
	}
	return w.Runner.Config.Model
}

// agentCommand is the agent's command line, its program first: claude and
// codex as the shell runner's installer writes them, a custom command as
// the local file has it, with the prompt only in $SLIPDOCK_PROMPT.
func (w *Worker) agentCommand(c Config, agent machine.Command, path string, job *Job) ([]string, error) {
	args := append([]string(nil), agent.Args...)
	prompt, model := w.prompt(job), w.model(job)
	switch c.Agent {
	case "claude":
		args = append(args, "-p", prompt, "--permission-mode", c.PermissionMode)
		if settings := w.hookSettings(job); settings != "" {
			args = append(args, "--settings", settings)
		}
		if len(agent.AllowedTools) > 0 {
			args = append(args, "--allowedTools", strings.Join(agent.AllowedTools, ","))
		}
		if model != "" {
			args = append(args, "--model", model)
		}
	case "codex":
		sandbox, err := codexSandbox(c.PermissionMode, w.Executor.Name(), w.GOOS)
		if err != nil {
			return nil, err
		}
		args = append(args, "exec")
		args = append(args, sandbox...)
		if model != "" {
			args = append(args, "-m", model)
		}
		args = append(args, prompt)
	}
	return append([]string{path}, args...), nil
}

// codexSandboxes are Codex's sandbox modes for the runner's permission
// modes (#3487), which Runner.Check has held within the machine ceiling
// and tierLimits within the job's trust tier: plan only reads; default
// and acceptEdits write the working directory, its temporary directories
// and its repository's git directory (codexGitDir); bypassPermissions
// writes anywhere.
var codexSandboxes = map[string]string{
	"plan":              "read-only",
	"default":           "workspace-write",
	"acceptEdits":       "workspace-write",
	"bypassPermissions": "danger-full-access",
}

// codexSandbox is the sandbox and approval flags of a codex job, from the
// runner's permission mode. A mode with no sandbox here is refused, never
// run with more.
//
// codex exec has no one to ask, so it never asks: what the sandbox
// refuses fails. The workspace-write sandbox reaches the network, as a
// Claude job does: jobs push, open pull requests and write on the board,
// and what limits a job's network is the runner's network setting and its
// executor, which hold codex as they hold any agent.
//
// On macOS, Codex's sandbox is sandbox-exec, which can't run inside
// another: under the confined executor the job is already in one. There
// a codex job with bypassPermissions runs with Codex's sandbox off, held
// by confined's; any lower mode is refused rather than given more than
// it says.
func codexSandbox(mode, executorName, goos string) ([]string, error) {
	sandbox, ok := codexSandboxes[mode]
	if !ok {
		return nil, fmt.Errorf("codex has no sandbox for permission mode %q, so the job was not run", mode)
	}
	if goos == "darwin" && executorName == executor.Confined && sandbox != "danger-full-access" {
		return nil, fmt.Errorf("codex's own sandbox can't run inside the confined executor's on macOS, "+
			"so a codex job runs confined only with permission mode bypassPermissions (confined then holds it), "+
			"not %s; the job was not run", mode)
	}
	flags := []string{"--sandbox", sandbox, "-c", `approval_policy="never"`}
	if sandbox == "workspace-write" {
		flags = append(flags, "-c", "sandbox_workspace_write.network_access=true")
	}
	return flags, nil
}

// codexGitDir gives a codex job at workspace-write its repository's git
// directory to write as well (#3586), so it can commit. Codex keeps a
// working directory's .git read-only at workspace-write, and a worktree's
// git directory is outside the working directory anyway: without this,
// git add fails on index.lock and a job at default or acceptEdits can't
// commit. The git directory is the repository's common one (git
// rev-parse --git-common-dir), which holds a worktree's own.
//
// That opens .git/hooks and .git/config to the job, as the confined
// executor and a Claude job at the same modes already have them, so
// codex at workspace-write is held no tighter than they are: what git
// later runs from there is the job's code, bounded by the executor.
// Outside a git repository the job runs as it was, with nothing to commit
// to.
func (w *Worker) codexGitDir(ctx context.Context, j *jobRun, argv []string) []string {
	if w.Runner.Config.Agent != "codex" || !workspaceWrite(argv) {
		return argv
	}
	dir := j.where()
	out, err := w.Exec(ctx, dir, "git", "rev-parse", "--git-common-dir")
	gitDir := strings.TrimSpace(out)
	if err != nil || gitDir == "" || strings.Contains(gitDir, "\n") {
		j.note("slipdock-runner: " + dir + " is not in a git repository, so the codex job can't commit there")
		return argv
	}
	if !filepath.IsAbs(gitDir) {
		gitDir = filepath.Join(dir, gitDir)
	}
	roots, _ := json.Marshal([]string{filepath.Clean(gitDir)}) // a JSON array of strings is a TOML one
	// Before the prompt, codex's last argument.
	last := len(argv) - 1
	out2 := append(append([]string(nil), argv[:last]...), "-c", "sandbox_workspace_write.writable_roots="+string(roots))
	return append(out2, argv[last])
}

// codexUserns refuses a codex job whose sandbox can't start (#4447).
// On Linux, Codex's sandbox (plan's read-only, and default's and
// acceptEdits' workspace-write) is bubblewrap, which needs unprivileged
// user namespaces. Where they are refused, as Ubuntu 23.10 and later do
// with kernel.apparmor_restrict_unprivileged_userns=1, every command the
// job runs fails, yet codex exec still exits 0, so the job would
// "succeed" having changed nothing. So before such a job the daemon makes
// one as the job would (unshare -Ur true, through the job's executor in
// its directory), and a refusal fails the job saying why and what allows
// them. A check that can't run at all (no unshare, exit 127) is noted and
// the job runs, as it did before the check.
func (w *Worker) codexUserns(ctx context.Context, j *jobRun, argv []string) error {
	if w.Runner.Config.Agent != "codex" || w.GOOS != "linux" || !codexSandboxed(argv) {
		return nil
	}
	check := w.usernsCheck
	if len(check) == 0 {
		check = []string{"unshare", "-Ur", "true"}
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	out, err := w.asJob(ctx, j, check[0], check[1:]...)
	if err == nil {
		return nil
	}
	out = strings.TrimSpace(out)
	if !strings.HasPrefix(err.Error(), "exit ") || err.Error() == "exit 127" {
		j.note("slipdock-runner: couldn't check that codex's sandbox can make a user namespace (" +
			strings.Join(check, " ") + ": " + err.Error() + "), so the job runs without the check")
		return nil
	}
	if out != "" {
		out = ": " + out
	}
	return fmt.Errorf("codex's sandbox on Linux (bubblewrap) needs unprivileged user namespaces, and this machine "+
		"refuses them (%s failed, %v%s), so the codex job at permission mode %s was not run: every command in it "+
		"would fail. Allow them for bwrap with an AppArmor profile that grants userns (Ubuntu 23.10 and later), "+
		"or for everyone with sudo sysctl -w kernel.apparmor_restrict_unprivileged_userns=0 "+
		"(kernel.unprivileged_userns_clone=1 on kernels that have it); "+
		"or run this runner at bypassPermissions, which turns Codex's sandbox off, under the confined or container executor",
		strings.Join(check, " "), err, out, w.Runner.Config.PermissionMode)
}

// codexSandboxed is whether a codex command line runs in Codex's own
// sandbox: read-only or workspace-write, not danger-full-access.
func codexSandboxed(argv []string) bool {
	for i := 0; i+1 < len(argv); i++ {
		if argv[i] == "--sandbox" {
			return argv[i+1] != "danger-full-access"
		}
	}
	return false
}

// workspaceWrite is whether a codex command line runs at workspace-write.
func workspaceWrite(argv []string) bool {
	for i := 0; i+1 < len(argv); i++ {
		if argv[i] == "--sandbox" && argv[i+1] == "workspace-write" {
			return true
		}
	}
	return false
}

// jobEnv is the environment a job and its hooks get: what the machine's
// local file sets for this runner by its name (#2667), then the daemon's
// own SLIPDOCK_* variables.
func (w *Worker) jobEnv(j *jobRun) []string {
	job := j.job
	env := append(w.Local.RunnerEnv(w.Runner.Name),
		fmt.Sprintf("SLIPDOCK_JOB_ID=%d", job.ID),
		"SLIPDOCK_JOB_KIND="+job.Kind,
		"SLIPDOCK_CARD="+cardText(job.CardID),
		"SLIPDOCK_CARD_URL="+job.CardURL,
		"SLIPDOCK_PROMPT="+w.prompt(job),
		"SLIPDOCK_PROFILE="+job.Profile,
		"SLIPDOCK_MODEL="+w.model(job),
		fmt.Sprintf("SLIPDOCK_RUNNER_ID=%d", w.Runner.ID),
	)
	if j.lane != nil {
		env = append(env, "SLIPDOCK_WORKTREE="+j.lane.path)
	}
	if w.hooked(job) {
		// What the read-mark hook asks with (#3520): see hookSettings.
		env = append(env, "SLIPDOCK_HOOK_KEY="+job.HookKey, "SLIPDOCK_HOOK_URL="+w.markURL(job))
	}
	env = append(env, j.extra...)
	if w.Runner.Config.Agent == "claude" {
		// Print mode stops a run's background tasks (the subagents a pass
		// hands its builds to) 10 minutes after its last turn; 0 waits (#1812).
		env = append(env, "CLAUDE_CODE_PRINT_BG_WAIT_CEILING_MS=0")
	}
	return append(env, w.cliEnv()...)
}

func cardText(id int64) string {
	if id == 0 {
		return ""
	}
	return fmt.Sprint(id)
}

func (j *jobRun) where() string {
	if j.lane != nil {
		return j.lane.path
	}
	return j.dir
}

// proc is where and how a job's process runs: in its worktree or
// directory, with its variables; confined, it may write the repository
// (a worktree's commits land there) and its scratch directory.
func (w *Worker) proc(j *jobRun, env []string) executor.Proc {
	p := executor.Proc{Dir: j.where(), Env: env, Scratch: j.scratch}
	if j.lane != nil {
		p.Writable = []string{j.lane.repo}
	}
	return p
}

// newScratch empties and makes the runner's scratch directory, a confined
// job's TMPDIR, and the agent's state directories it may write. Only
// confined jobs get one: the others have /tmp.
func (w *Worker) newScratch(j *jobRun) error {
	if w.Executor.Name() != executor.Confined {
		return nil
	}
	w.makeClaudeState()
	j.scratch = filepath.Join(w.JobsDir, fmt.Sprint(w.Runner.ID), "tmp")
	if err := os.RemoveAll(j.scratch); err != nil {
		return err
	}
	return os.MkdirAll(j.scratch, 0o700)
}

// containerTranscripts makes a container job's own transcripts directory
// (#2625), mounted for its agent alone and read through
// executor.Beneath, or is "" (not a container job, or it couldn't be
// made: the job runs, with no live transcript). It is outside JobsDir,
// which is never mounted. The caller removes it when the job ends;
// RemoveAll unlinks a link the job planted and never follows it.
func (w *Worker) containerTranscripts(j *jobRun) string {
	if w.Executor.Name() != executor.Container {
		return ""
	}
	dir, err := os.MkdirTemp("", "slipdock-transcripts-")
	if err != nil {
		j.note("slipdock-runner: no directory for the transcript, so it isn't sent: " + err.Error())
		return ""
	}
	return dir
}

// runAgent runs an agent job: the checks, the worktree, the before hook,
// the agent, watched, then the after hook and the finish.
func (w *Worker) runAgent(ctx context.Context, j *jobRun) {
	job := j.job
	argv, before, err := w.prepare(j)
	if err != nil {
		w.say("job #%d: %v", job.ID, err)
		j.note("slipdock-runner: " + err.Error())
		w.finish(ctx, job, j, 127, "failed", "", "")
		return
	}
	w.keepSkills(ctx, j)
	w.keepCLI(ctx, j)
	wt := w.Runner.Config.Worktree
	if wt == "on" || (wt == "auto" && w.SharedDir) {
		if j.lane, err = w.laneFor(ctx, j); err != nil {
			w.say("job #%d: no worktree for it, so not run: %v", job.ID, err)
			j.note("slipdock-runner: " + err.Error())
			j.env = w.jobEnv(j)
			w.afterHook(ctx, j, 1, "failed")
			w.finish(ctx, job, j, 1, "failed", "", "")
			return
		}
	}
	j.env = w.jobEnv(j)
	if err := w.newScratch(j); err != nil {
		j.note("slipdock-runner: can't make the job's temporary directory: " + err.Error())
		w.afterHook(ctx, j, 1, "failed")
		j.lane.close(ctx, w.Exec, j.note)
		w.finish(ctx, job, j, 1, "failed", "", "")
		return
	}

	only, gitDir, err := w.keepToPaths(ctx, j)
	if err != nil {
		w.say("job #%d: %v", job.ID, err)
		j.note("slipdock-runner: " + err.Error())
		w.afterHook(ctx, j, 1, "failed")
		j.lane.close(ctx, w.Exec, j.note)
		w.finish(ctx, job, j, 1, "failed", "", "")
		return
	}

	argv = w.codexGitDir(ctx, j, argv)
	if err := w.codexUserns(ctx, j, argv); err != nil {
		w.say("job #%d: %v", job.ID, err)
		j.note("slipdock-runner: " + err.Error())
		w.afterHook(ctx, j, 1, "failed")
		j.lane.close(ctx, w.Exec, j.note)
		w.finish(ctx, job, j, 1, "failed", "", "")
		return
	}

	if before != nil {
		// In the hooks' container below owner tier (#3560), which prepare
		// made: never in the job's own executor instead.
		hookEx, err := w.hookExecutor()
		rc := 127
		if err == nil {
			rc = w.hookIn(ctx, hookEx, j, *before, j.env)
		} else {
			j.note("slipdock-runner: the before hook was not run: its container: " + err.Error())
		}
		if rc != 0 {
			w.say("job #%d: the before hook failed (exit %d), so the job was not run", job.ID, rc)
			j.note(fmt.Sprintf("slipdock-runner: the before hook failed (exit %d), so the job was not run", rc))
			w.afterHook(ctx, j, rc, "failed")
			j.lane.close(ctx, w.Exec, j.note)
			w.finish(ctx, job, j, rc, "failed", "", "")
			return
		}
	}

	p := w.proc(j, j.env)
	var pinned *pins
	if only != nil {
		// After the before hook, which may write the worktree's git.
		p.Paths, pinned = only, pin(j.lane.path, gitDir)
	}
	// The tier's or the verify job's worker may run as another account,
	// whose tokens join the job's redactor before the agent starts.
	j.redact = newRedactor(j.redact.secrets, w.secrets())
	tx := &transcript{root: w.transcriptsDir(), cardURL: job.CardURL, started: time.Now().Add(-time.Second),
		files: w.files(), redact: j.redact}
	if dir := w.containerTranscripts(j); dir != "" {
		defer os.RemoveAll(dir)
		p.Transcripts, tx.root, tx.files = dir, dir, executor.Beneath(dir, 0)
	}
	cmd, err := w.Executor.Command(p, argv[0], argv[1:]...)
	started := w.Now()
	if err == nil {
		cmd.Stdout, cmd.Stderr = j.log, j.log
		err = executor.Start(cmd)
	}
	if err != nil {
		j.note("slipdock-runner: the agent didn't start: " + err.Error())
		w.afterHook(ctx, j, 127, "failed")
		j.lane.close(ctx, w.Exec, j.note)
		w.finish(ctx, job, j, 127, "failed", "", "")
		return
	}
	done := make(chan int, 1)
	go func() {
		err := cmd.Wait()
		done <- exitCode(cmd, err)
	}()
	stop := func() { w.stopTree(cmd, done) }
	ended, rc := w.watch(ctx, j, done, stop, tx)
	// Before a hook or the daemon's own git reads the worktree's git again.
	pinned.restore(j.note)
	if ended == "" && rc != 0 {
		if tr := w.trouble(j, started, rc, tx); tr != nil {
			w.requeue(ctx, j, rc, tr, tx)
			return
		}
	}
	if ended == "" {
		w.Holds.Ran(w.Runner.Config.Agent)
	}
	w.end(ctx, j, ended, rc, "", tx)
}

// trouble is why an agent that exited rc couldn't run on this machine at
// all (#2920), holding the runners that share its agent, or nil when the
// job ran and the failure is the card's.
func (w *Worker) trouble(j *jobRun, started time.Time, rc int, tx *transcript) *trouble {
	now, agent := w.Now(), w.Runner.Config.Agent
	if ok, line, at := limitIn(w.tail(j).bytes(), now); ok {
		reason := "the agent's limit: " + line
		return &trouble{kind: "limit", until: w.Holds.Limit(agent, at, now, reason), reason: reason}
	}
	took := now.Sub(started)
	if w.QuickExit > 0 && took < w.QuickExit && !w.toolCalled(tx) {
		reason := fmt.Sprintf("the agent exited %d after %s, before a tool call", rc, took.Round(time.Second))
		return &trouble{kind: "quick_exit", until: w.Holds.QuickExit(agent, now, reason), reason: reason}
	}
	return nil
}

// toolCalled is whether the job's transcript, if it has one, shows a tool call.
func (w *Worker) toolCalled(tx *transcript) bool {
	if tx == nil || !tx.find() {
		return false
	}
	data, err := tx.fs().ReadFile(tx.path)
	return err == nil && toolCalled(data)
}

// requeue ends a job its agent couldn't run: the server puts it back in the
// queue, its card untouched, and the runner holds off until tr.until.
func (w *Worker) requeue(ctx context.Context, j *jobRun, rc int, tr *trouble, tx *transcript) {
	job := j.job
	w.say("warn: job #%d: %s; it goes back to the queue, and the %s runners take no job until %s",
		job.ID, tr.reason, w.Runner.Config.Agent, tr.until.Format(time.RFC3339))
	j.note(fmt.Sprintf("slipdock-runner: %s; the job goes back to the queue, its card untouched", tr.reason))
	if tx != nil {
		w.sendTranscript(ctx, j, tx, true)
	}
	w.afterHook(ctx, j, rc, "requeued")
	j.lane.close(ctx, w.Exec, j.note)
	w.report(ctx, job, j, rc, "requeue", "", "", tr)
}

func exitCode(cmd *exec.Cmd, err error) int {
	if cmd.ProcessState != nil {
		if c := cmd.ProcessState.ExitCode(); c >= 0 {
			return c
		}
	}
	if err != nil {
		return 1
	}
	return 0
}

// stopTree stops the job and everything it started: asked first, made
// after the grace.
func (w *Worker) stopTree(cmd *exec.Cmd, done chan int) { w.stopWith(w.Executor, cmd, done) }

func (w *Worker) stopWith(ex executor.Executor, cmd *exec.Cmd, done chan int) {
	ex.Stop(cmd, false)
	exited := false
	select {
	case <-done:
		exited = true
	case <-time.After(w.Grace):
	}
	// Made, whether or not the job itself went: its children may outlive it.
	ex.Stop(cmd, true)
	if !exited {
		select {
		case <-done:
		case <-time.After(5 * time.Second):
		}
	}
}

// watch waits for the job, renewing its lease with heartbeats that carry
// the log's tail and sending the transcript as it grows. ended is "" when
// the job ended by itself (rc its exit code), else timeout, cancelled
// (from the board), lost (the lease went to another) or shutdown (the
// daemon is stopping); the job has been stopped in each of those.
func (w *Worker) watch(ctx context.Context, j *jobRun, done chan int, stop func(), tx *transcript) (string, int) {
	timeout := w.Timeout
	if timeout == 0 {
		timeout = time.Duration(w.Runner.Config.TimeoutMinutes) * time.Minute
	}
	deadline := time.Now().Add(timeout)
	lastBeat, lastTx := time.Time{}, time.Now()
	tick := time.NewTicker(w.Tick)
	defer tick.Stop()
	for {
		select {
		case rc := <-done:
			return "", rc
		case <-j.trips:
			stop()
			return "tripwire", 137
		case <-ctx.Done():
			stop()
			return "shutdown", 130
		case now := <-tick.C:
			if now.After(deadline) {
				stop()
				return "timeout", 124
			}
			if now.Sub(lastBeat) >= w.Heartbeat {
				lastBeat = now
				cancel, err := w.Client.Heartbeat(ctx, w.Runner.ID, j.job.ID, w.tail(j))
				switch {
				case errors.Is(err, ErrLost):
					stop()
					return "lost", 130
				case err == nil && cancel:
					stop()
					return "cancelled", 130
				}
			}
			if tx != nil && w.TranscriptEvery > 0 && now.Sub(lastTx) >= w.TranscriptEvery {
				lastTx = now
				w.sendTranscript(ctx, j, tx, false)
			}
		}
	}
}

// end reports how the job ended, as the shell runner does each case.
func (w *Worker) end(ctx context.Context, j *jobRun, ended string, rc int, merged string, tx *transcript) {
	job := j.job
	status := ""
	switch ended {
	case "shutdown":
		w.say("job #%d: the daemon is stopping, so the job was stopped; its lease runs out and it goes back to the queue", job.ID)
		// A fresh context: the daemon's has ended, and the hook and the
		// worktree still need tidying.
		bg, cancel := context.WithTimeout(context.Background(), 30*time.Second)
		defer cancel()
		w.afterHook(bg, j, 130, "cancelled")
		j.lane.close(bg, w.Exec, j.note)
		return
	case "lost":
		w.say("job #%d: no longer this runner's, so it was stopped", job.ID)
		w.afterHook(ctx, j, 130, "cancelled")
		j.lane.close(ctx, w.Exec, j.note)
		return
	case "timeout":
		w.say("job #%d: over its %d minutes, so it was stopped", job.ID, w.Runner.Config.TimeoutMinutes)
		j.note(fmt.Sprintf("slipdock-runner: stopped after %d minutes", w.Runner.Config.TimeoutMinutes))
		status = "timeout"
	case "cancelled":
		w.say("job #%d: cancelled from the board, so it was stopped", job.ID)
		j.note("slipdock-runner: cancelled from the board")
		status = "cancelled"
	case "tripwire":
		w.say("warn: job #%d: its fake credentials were seen leaving (%s), so it was stopped", job.ID, j.trippedOn())
		j.note("slipdock-runner: tripwire: stopped, and the server told: its pool is paused until a person resumes it")
		status = "failed"
	default:
		w.say("job #%d: exit %d in %s", job.ID, rc, j.where())
	}
	if tx != nil {
		w.sendTranscript(ctx, j, tx, true)
	}
	switch {
	case status != "":
		w.afterHook(ctx, j, rc, status)
	case rc == 0:
		w.afterHook(ctx, j, 0, "done")
	default:
		w.afterHook(ctx, j, rc, "failed")
	}
	j.lane.close(ctx, w.Exec, j.note)
	w.finish(ctx, job, j, rc, status, merged, "")
}

// runMerge runs the built-in merge in the runner's repository, watched like
// any job (heartbeats, cancel, timeout), with no agent and no transcript.
func (w *Worker) runMerge(ctx context.Context, j *jobRun) {
	mctx, cancel := context.WithCancel(ctx)
	defer cancel()
	done := make(chan int, 1)
	var merged string
	go func() {
		sha, err := merge(mctx, w.Exec, j.dir, j.job, j.note)
		var me *mergeExit
		switch {
		case errors.As(err, &me):
			j.note(me.msg)
			done <- me.code
		case err != nil:
			j.note("merge: " + err.Error())
			done <- 1
		default:
			merged = sha
			done <- 0
		}
	}()
	stop := func() {
		cancel()
		select {
		case rc := <-done:
			done <- rc
		case <-time.After(w.Grace):
		}
	}
	ended, rc := w.watch(ctx, j, done, stop, nil)
	if ended == "" && rc == 0 {
		w.end(ctx, j, ended, rc, merged, nil)
		return
	}
	w.end(ctx, j, ended, rc, "", nil)
}

// runRelease runs the built-in release (#2836) in the runner's repository,
// watched like a merge: no agent and no transcript. The run it started is
// in the job's log, which the server reads.
func (w *Worker) runRelease(ctx context.Context, j *jobRun) {
	rctx, cancel := context.WithCancel(ctx)
	defer cancel()
	done := make(chan int, 1)
	sleep := func(d time.Duration) { _ = w.Sleep(rctx, d) }
	go func() {
		_, err := fireRelease(rctx, w.Exec, j.dir, j.job, w.Local.ReleaseCommands, sleep, j.note)
		var re *releaseExit
		switch {
		case errors.As(err, &re):
			j.note(re.msg)
			done <- re.code
		case err != nil:
			j.note("release: " + err.Error())
			done <- 1
		default:
			done <- 0
		}
	}()
	stop := func() {
		cancel()
		select {
		case rc := <-done:
			done <- rc
		case <-time.After(w.Grace):
		}
	}
	ended, rc := w.watch(ctx, j, done, stop, nil)
	w.end(ctx, j, ended, rc, "", nil)
}

// hook runs a hook in the job's directory, its output in the job's log,
// stopped with the job's tree if the daemon stops. Its exit code.
//
// A hook is the machine's own program, not the agent: it runs as the
// account jobs run as. A confined job's hooks are confined to the
// repository (where the job may have planted git config), not to the
// job's directory alone.
func (w *Worker) hook(ctx context.Context, j *jobRun, h machine.Command, env []string) int {
	return w.hookIn(ctx, w.Executor, j, h, env)
}

// hookIn is hook, run by the executor ex.
func (w *Worker) hookIn(ctx context.Context, ex executor.Executor, j *jobRun, h machine.Command, env []string) int {
	var cmd *exec.Cmd
	var err error
	if hk, ok := ex.(executor.Hooker); ok {
		cmd, err = hk.Hook(ctx, w.proc(j, env), h.Path, h.Args...)
	} else {
		cmd, err = ex.Command(w.proc(j, env), h.Path, h.Args...)
	}
	if err == nil {
		cmd.Stdout, cmd.Stderr = j.log, j.log
		err = executor.Start(cmd)
	}
	if err != nil {
		j.note("slipdock-runner: the hook didn't start: " + err.Error())
		return 127
	}
	done := make(chan int, 1)
	go func() { done <- exitCode(cmd, cmd.Wait()) }()
	select {
	case rc := <-done:
		return rc
	case <-ctx.Done():
		w.stopWith(ex, cmd, done)
		return 130
	}
}

// hookExecutor is the executor the job's hooks run in: the job's
// own, or, held to a container (hookLimits), a container made from the
// runner's image and network, behind the job's proxy when it has one, and
// ready to run.
func (w *Worker) hookExecutor() (executor.Executor, error) {
	if !w.hookContainer || w.Executor.Name() == executor.Container {
		return w.Executor, nil
	}
	if w.hookEx == nil {
		newExecutor := executor.New
		if w.newExecutor != nil {
			newExecutor = w.newExecutor
		}
		ex, err := newExecutor(executor.Container, w.settingsFor(executor.Container))
		if err != nil {
			return nil, err
		}
		if err := ex.Ready(); err != nil {
			return nil, err
		}
		w.hookEx = ex
	}
	return w.hookEx, nil
}

// afterHook runs the after hook, if the runner names one, however the job
// ended, with SLIPDOCK_EXIT and SLIPDOCK_STATUS (done, failed, cancelled,
// timeout, or requeued when the agent couldn't run, #2920).
func (w *Worker) afterHook(ctx context.Context, j *jobRun, rc int, status string) {
	if j.after == nil {
		return
	}
	env := append(append([]string(nil), j.env...), fmt.Sprintf("SLIPDOCK_EXIT=%d", rc), "SLIPDOCK_STATUS="+status)
	ex, err := w.hookExecutor()
	if err != nil {
		// Never in the job's own executor instead.
		w.say("job #%d: the after hook was not run: its container: %v", j.job.ID, err)
		j.note("slipdock-runner: the after hook was not run: its container: " + err.Error())
		return
	}
	if code := w.hookIn(ctx, ex, j, *j.after, env); code != 0 {
		w.say("job #%d: the after hook failed (exit %d)", j.job.ID, code)
	}
}

// sendTranscript sends the transcript's new lines. A failed send is left
// for the next; at the end (final) it sends until caught up, trying a
// failed send three more times.
func (w *Worker) sendTranscript(ctx context.Context, j *jobRun, tx *transcript, final bool) {
	if w.TranscriptEvery < 0 || tx.done || !tx.find() {
		return
	}
	rounds, retries := 2, 0
	if final {
		rounds = 50
	}
	for ; rounds > 0; rounds-- {
		body := tx.next()
		if len(body.bytes()) == 0 {
			return
		}
		held, capped, err := w.Client.Transcript(ctx, w.Runner.ID, j.job.ID, tx.lines, body)
		switch {
		case err == nil && capped:
			j.note("slipdock-runner: the server's log for this job is full; the rest of the transcript is not sent")
			tx.done = true
			return
		case err == nil:
			if held == tx.lines {
				return // nothing taken: don't spin
			}
			tx.lines = held
		default:
			retries++
			if !final || retries > 3 {
				return
			}
			_ = w.Sleep(ctx, time.Duration(retries)*time.Second)
		}
	}
}

// tail is the end of the job's log, redacted.
func (w *Worker) tail(j *jobRun) scrubbed {
	if j == nil {
		return scrubbed{}
	}
	return j.redact.tail(j.logPath, w.LogTail)
}

// finish reports the job's end with its log's tail (or text, when there is
// no log). A finish that can't be reported is logged: the lease runs out.
func (w *Worker) finish(ctx context.Context, job *Job, j *jobRun, rc int, status, merged, text string) {
	w.report(ctx, job, j, rc, status, merged, text, nil)
}

// report is finish, with the trouble that sends a job back (#2920).
func (w *Worker) report(ctx context.Context, job *Job, j *jobRun, rc int, status, merged, text string, tr *trouble) {
	var body scrubbed
	red := newRedactor(w.secrets(), []string{job.Token})
	if j != nil {
		body = w.tail(j)
		red = j.redact
	} else {
		body = red.text(text)
	}
	if ctx.Err() != nil {
		var cancel context.CancelFunc
		ctx, cancel = context.WithTimeout(context.Background(), time.Minute)
		defer cancel()
	}
	sleep := func(d time.Duration) { _ = w.Sleep(ctx, d) }
	var err error
	if what := j.trippedOn(); what != "" {
		// Whatever else it says, a job that tripped its wire failed, and
		// the server pauses its pool and raises the alert (#3524).
		if status == "" || status == "done" || status == "requeue" {
			status = "failed"
		}
		err = w.Client.Tripped(ctx, w.Runner.ID, job.ID, rc, status, what, body, sleep)
	} else if tr != nil {
		err = w.Client.Requeue(ctx, w.Runner.ID, job.ID, rc, tr.kind, tr.until, red.text(tr.reason), body, sleep)
	} else {
		err = w.Client.Finish(ctx, w.Runner.ID, job.ID, rc, status, merged, body, sleep)
	}
	if err != nil {
		w.say("warn: job #%d: could not report it finished: %v", job.ID, err)
	}
	if w.held != nil && w.held.ID == job.ID {
		at := w.Now().UTC()
		w.held.Finished, w.held.Status = &at, endedAs(rc, status)
		w.recordJob()
	}
}

// endedAs is how a job ended, for its job.json: the status reported, or
// from the exit code when none was.
func endedAs(rc int, status string) string {
	switch {
	case status == "requeue":
		return "requeued"
	case status != "":
		return status
	case rc == 0:
		return "succeeded"
	}
	return "failed"
}

// recordJob writes the job the runner holds to its job.json, for
// `slipdock-runner status` (#2652). A failure is logged and the job runs.
func (w *Worker) recordJob() {
	if w.held == nil || w.JobsDir == "" {
		return
	}
	if err := daemonstate.SaveJob(w.JobsDir, w.Runner.ID, *w.held); err != nil {
		w.say("warn: can't record job #%d in %s: %v", w.held.ID, daemonstate.JobFile, err)
	}
}

// letGo ends runJob: a job it didn't report finished (the daemon stopped
// while it ran) is recorded as stopped.
func (w *Worker) letGo() {
	if w.held != nil && w.held.Finished == nil {
		at := w.Now().UTC()
		w.held.Finished, w.held.Status = &at, "stopped"
		w.recordJob()
	}
	w.held = nil
}
