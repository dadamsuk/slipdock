package runner

import (
	"bytes"
	"context"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"time"
	"unicode/utf8"

	"github.com/dadamsuk/slipdock/daemon/internal/intent"
	"github.com/dadamsuk/slipdock/daemon/internal/machine"
)

// Client speaks the runner protocol (SlipdockWeb.API.RunnerController) as
// one of a machine's runners: the machine key, and the runner's id in
// X-Runner-Id. Plain text, as the shell runner sends it.
type Client struct {
	Server    string
	Key       string
	HTTP      *http.Client
	UserAgent string
	// Stop, closed, ends this runner's claims: the one waiting is dropped
	// and no other is made, so its worker finishes the job it holds and
	// stops (ErrStopped). A pool gives each worker its own (#2575).
	Stop <-chan struct{}
	// Conns is the channel to the server the requests go over (#2807): a
	// request that hits its deadline or a transport error drops its
	// connections, so the retry is made on a new one. Nil closes only the
	// idle ones: enough over HTTP/1.1, where the failed request's own
	// connection closes with it, but not over HTTP/2, where that
	// connection is still busy with the request for a moment after it
	// fails, stays open, and takes the retry.
	Conns Conns
}

// Conns is the daemon's channel to its server (link.Link).
type Conns interface {
	Gen() uint64
	Drop(gen uint64) bool
	Woken() <-chan struct{}
}

// woken is closed when the channel to the server wakes (the machine woke
// from sleep), nil without one.
func (c *Client) woken() <-chan struct{} {
	if c.Conns == nil {
		return nil
	}
	return c.Conns.Woken()
}

// failed is a request that got no answer: its deadline came, or the
// connection failed. Its connection is not used again (#2807). A request
// cancelled (the daemon stopping, a runner told to stop) says nothing about
// the connection, and leaves it.
func (c *Client) failed(ctx context.Context, gen uint64) {
	if err := ctx.Err(); err != nil && !errors.Is(err, context.DeadlineExceeded) {
		return
	}
	if c.Conns != nil {
		c.Conns.Drop(gen)
	} else if c.HTTP != nil {
		c.HTTP.CloseIdleConnections()
	}
}

// ErrStopped is a claim not made because the runner was told to stop: its
// config changed, it was paused, or it was removed.
var ErrStopped error = &Refused{Text: "this runner was told to stop"}

// Job is a claimed job: what the server sent, every field data.
type Job struct {
	ID           int64
	Kind         string
	CardID       int64
	CardURL      string
	BoardID      int64
	LeaseSeconds int
	Profile      string
	MergePR      string
	MergeCommit  string
	// SensitivePaths are the board's globs whose change a person approves
	// before a merge (#3519); MergeApproved says one has, for this commit.
	SensitivePaths []string
	MergeApproved  bool
	Prompt         string
	// Tier is the trust tier of the prompt's text (#3516): owner, member
	// or anyone; "" from a server that doesn't say.
	Tier string
	// HookKey is the key the job's PreToolUse hook asks the server with
	// whether a read marked the job (#3520); "" from a server that gives
	// none, and then the agent gets no hook.
	HookKey string
	// Paths are the card's paths (#3521), globs relative to the
	// repository: under confined and container, the only paths in its
	// worktree the job may write. None: the whole worktree, as before.
	// PathsBad says the server sent some the runner couldn't read: such a
	// job is refused rather than run with the whole worktree.
	Paths    []string
	PathsBad bool

	// Token is a verify job's own token (#3522), the only credential the
	// job gets: it reports the verdict and the job's steps. VerifyCommit
	// and VerifyPR are the change the job judges, which the daemon fetches
	// before the job starts.
	Token        string
	VerifyCommit string
	VerifyPR     string
}

// Claim is what the claim's answer said besides a job.
type Claim struct {
	// RetryAfter is set when a server going down for a deploy asks the
	// runner to wait before claiming again.
	RetryAfter time.Duration
	// Held is why work is held, when it is.
	Held string
}

// Refused is the server refusing the runner: the machine key (401), this
// runner (403, it isn't the machine's any more) or the request (400).
type Refused struct {
	Status int
	Text   string
}

func (e *Refused) Error() string {
	if e.Status == 0 {
		return e.Text
	}
	return fmt.Sprintf("the server refused the runner (HTTP %d): %s", e.Status, e.Text)
}

// IsRevoked says whether err is the server refusing the machine key.
func IsRevoked(err error) bool {
	var r *Refused
	return errors.As(err, &r) && r.Status == http.StatusUnauthorized
}

// ErrLost is a job no longer this runner's: its lease ran out and the
// server has given it to another.
var ErrLost = errors.New("the job is no longer this runner's")

func (c *Client) request(ctx context.Context, runnerID int64, method, path string, body []byte, headers http.Header) (*http.Response, []byte, error) {
	req, err := http.NewRequestWithContext(ctx, method, c.Server+path, bytes.NewReader(body))
	if err != nil {
		return nil, nil, err
	}
	for k, vs := range headers {
		for _, v := range vs {
			req.Header.Add(k, v)
		}
	}
	req.Header.Set("Authorization", "Bearer "+c.Key)
	if runnerID != 0 {
		req.Header.Set("X-Runner-Id", strconv.FormatInt(runnerID, 10))
	}
	if req.Header.Get("Content-Type") == "" {
		req.Header.Set("Content-Type", "text/plain")
	}
	if c.UserAgent != "" {
		req.Header.Set("User-Agent", c.UserAgent)
	}
	var gen uint64
	if c.Conns != nil {
		gen = c.Conns.Gen()
	}
	resp, err := c.HTTP.Do(req)
	if err != nil {
		c.failed(ctx, gen)
		return nil, nil, err
	}
	defer resp.Body.Close()
	data, err := io.ReadAll(io.LimitReader(resp.Body, 4<<20))
	if err != nil {
		c.failed(ctx, gen)
		return nil, nil, err
	}
	return resp, data, nil
}

func refused(resp *http.Response, data []byte) error {
	switch resp.StatusCode {
	case http.StatusUnauthorized, http.StatusForbidden, http.StatusBadRequest:
		return &Refused{Status: resp.StatusCode, Text: strings.TrimSpace(string(data))}
	}
	return fmt.Errorf("HTTP %d: %s", resp.StatusCode, firstLine(string(data)))
}

// PollSlack is how long past its wait a long-poll (a claim, the config) is
// given before it counts as failed. A var so tests can shorten it.
var PollSlack = 15 * time.Second

// Claim asks for a job, waiting up to wait for one. A nil job is nothing to do.
// Told to stop (Client.Stop), it makes no claim, drops the one waiting,
// and answers ErrStopped.
func (c *Client) Claim(ctx context.Context, runnerID int64, headers http.Header, wait int) (*Job, Claim, error) {
	if c.stopped() {
		return nil, Claim{}, ErrStopped
	}
	ctx, cancel := context.WithTimeout(ctx, time.Duration(wait)*time.Second+PollSlack)
	defer cancel()
	if c.Stop != nil {
		go func() {
			select {
			case <-c.Stop:
				cancel()
			case <-ctx.Done():
			}
		}()
	}
	resp, data, err := c.request(ctx, runnerID, http.MethodPost, "/api/runner/claim?wait="+strconv.Itoa(wait), nil, headers)
	if c.stopped() {
		// A job claimed as the stop came is left unstarted: its lease runs
		// out and it goes back to the queue.
		return nil, Claim{}, ErrStopped
	}
	if err != nil {
		return nil, Claim{}, err
	}
	var info Claim
	info.Held = resp.Header.Get("X-Held")
	if s, err := strconv.Atoi(resp.Header.Get("Retry-After")); err == nil && s > 0 {
		if s > 60 {
			s = 60
		}
		info.RetryAfter = time.Duration(s) * time.Second
	}
	switch resp.StatusCode {
	case http.StatusNoContent:
		return nil, info, nil
	case http.StatusOK:
		job, err := parseJob(resp.Header, data)
		return job, info, err
	}
	return nil, info, refused(resp, data)
}

// parseJob reads a claimed job from its headers, checking each before use:
// they came from the server.
func parseJob(h http.Header, body []byte) (*Job, error) {
	id, err := strconv.ParseInt(h.Get("X-Job-Id"), 10, 64)
	if err != nil || id <= 0 {
		return nil, fmt.Errorf("the server sent a job with no usable id (%q)", h.Get("X-Job-Id"))
	}
	job := &Job{ID: id, Prompt: string(body)}
	job.Kind = h.Get("X-Job-Kind")
	if !kindName(job.Kind) {
		job.Kind = ""
	}
	if card, err := strconv.ParseInt(h.Get("X-Card-Id"), 10, 64); err == nil && card > 0 {
		job.CardID = card
	}
	if board, err := strconv.ParseInt(h.Get("X-Board-Id"), 10, 64); err == nil && board > 0 {
		job.BoardID = board
	}
	if u := h.Get("X-Card-Url"); strings.HasPrefix(u, "http://") || strings.HasPrefix(u, "https://") {
		job.CardURL = u
	}
	job.LeaseSeconds, _ = strconv.Atoi(h.Get("X-Lease-Seconds"))
	switch p := h.Get("X-Card-Profile"); p {
	case "docs", "fix", "feature", "schema", "security", "spike":
		job.Profile = p
	}
	switch t := h.Get("X-Prompt-Tier"); t {
	case "owner", "member", "anyone":
		job.Tier = t
	case "":
	default:
		job.Tier = "anyone"
	}
	if k := h.Get("X-Job-Hook-Key"); hookKeyOK(k) {
		job.HookKey = k
	}
	job.MergePR = h.Get("X-Merge-Pr")
	job.MergeCommit = h.Get("X-Merge-Commit")
	for _, g := range strings.Split(h.Get("X-Sensitive-Paths"), ",") {
		if g = strings.TrimSpace(g); g != "" {
			job.SensitivePaths = append(job.SensitivePaths, g)
		}
	}
	job.MergeApproved = h.Get("X-Merge-Approved") == "1"
	job.Paths, job.PathsBad = parsePaths(h.Get("X-Card-Paths"))
	if t := h.Get("X-Job-Token"); jobToken.MatchString(t) {
		job.Token = t
	}
	if c := h.Get("X-Verify-Commit"); commitHex.MatchString(c) {
		job.VerifyCommit = c
	}
	// A GitHub pull request, as the merge takes it: never an option for gh.
	if pr := h.Get("X-Verify-Pr"); prURL.MatchString(pr) {
		job.VerifyPR = pr
	}
	return job, nil
}

// hookKeyOK is whether k reads as a hook key: sdh_ and base64url, short.
// It goes into the job's environment, so nothing else is taken.
func hookKeyOK(k string) bool {
	rest, ok := strings.CutPrefix(k, "sdh_")
	if !ok || rest == "" || len(rest) > 64 {
		return false
	}
	for _, r := range rest {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9' || r == '-' || r == '_') {
			return false
		}
	}
	return true
}

// The most card paths, and the longest, a job's header may carry: the
// server's own limits (Slipdock.Lanes.limits/0).
const (
	maxCardPaths  = 50
	maxPathLength = 200
)

// parsePaths reads X-Card-Paths, a JSON array of globs: nil for none, and
// bad when it is there but not a list of at most maxCardPaths strings,
// each non-empty and at most maxPathLength long.
func parsePaths(v string) (paths []string, bad bool) {
	if strings.TrimSpace(v) == "" {
		return nil, false
	}
	if err := json.Unmarshal([]byte(v), &paths); err != nil || len(paths) > maxCardPaths {
		return nil, true
	}
	for _, p := range paths {
		if strings.TrimSpace(p) == "" || utf8.RuneCountInString(p) > maxPathLength {
			return nil, true
		}
	}
	return paths, false
}

var (
	// jobToken is a token as the server mints it: URL-safe base64.
	jobToken = regexp.MustCompile(`^[A-Za-z0-9_-]{20,200}$`)
	// commitHex is a commit, never an option for git.
	commitHex = regexp.MustCompile(`^[0-9a-f]{4,64}$`)
)

func kindName(k string) bool {
	if k == "" || len(k) > 40 {
		return false
	}
	for _, r := range k {
		if !(r >= 'a' && r <= 'z' || r >= '0' && r <= '9' || r == '_' || r == '-') {
			return false
		}
	}
	return true
}

// Heartbeat renews the job's lease with the tail of its log. cancel says the
// board cancelled the job; ErrLost that it is no longer this runner's.
func (c *Client) Heartbeat(ctx context.Context, runnerID, jobID int64, tail scrubbed) (cancel bool, err error) {
	ctx, stop := context.WithTimeout(ctx, 15*time.Second)
	defer stop()
	resp, data, err := c.request(ctx, runnerID, http.MethodPost, fmt.Sprintf("/api/runner/jobs/%d/heartbeat", jobID), tail.bytes(), nil)
	if err != nil {
		return false, err
	}
	switch resp.StatusCode {
	case http.StatusOK:
		return strings.TrimSpace(string(data)) == "cancel", nil
	case http.StatusNotFound:
		return false, ErrLost
	}
	return false, refused(resp, data)
}

// Transcript sends lines of the job's transcript starting at line from. The
// answer is the lines the server holds (where the next send starts) and
// whether its log is full.
func (c *Client) Transcript(ctx context.Context, runnerID, jobID int64, from int, lines scrubbed) (held int, capped bool, err error) {
	ctx, stop := context.WithTimeout(ctx, 15*time.Second)
	defer stop()
	resp, data, err := c.request(ctx, runnerID, http.MethodPost, fmt.Sprintf("/api/runner/jobs/%d/transcript?from=%d", jobID, from), lines.bytes(), nil)
	if err != nil {
		return from, false, err
	}
	word, n := "", -1
	if f := strings.Fields(string(data)); len(f) == 2 {
		word = f[0]
		if v, err := strconv.Atoi(f[1]); err == nil && v >= 0 {
			n = v
		}
	}
	switch {
	case resp.StatusCode == http.StatusOK && word == "ok" && n >= 0,
		resp.StatusCode == http.StatusConflict && word == "from" && n >= 0:
		return n, false, nil
	case resp.StatusCode == http.StatusOK && word == "capped":
		return n, true, nil
	}
	return from, false, fmt.Errorf("HTTP %d: %s", resp.StatusCode, firstLine(string(data)))
}

// Finish reports the job ended: its exit code, its status when it was
// stopped (cancelled, timeout) or failed before it ran, the merge commit of
// a merge, and the tail of its log. It tries five times, a little apart; a
// job the server doesn't know (404) is reported.
func (c *Client) Finish(ctx context.Context, runnerID, jobID int64, exit int, status, merged string, tail scrubbed, sleep func(time.Duration)) error {
	q := url.Values{"exit": {strconv.Itoa(exit)}}
	if status != "" {
		q.Set("status", status)
	}
	if merged != "" && isHex(merged) {
		q.Set("merged", merged)
	}
	return c.finish(ctx, runnerID, jobID, q, tail, sleep)
}

// Requeue reports a job its agent couldn't run on this machine (#2920):
// status requeue, with the trouble's kind (limit, quick_exit), when the
// runners hold off until, and why. The server puts the job back in the
// queue; one older than requeue reads it as failed. The reason goes out
// in the query, so it is scrubbed like the body (#3592), and clipped after.
func (c *Client) Requeue(ctx context.Context, runnerID, jobID int64, exit int, kind string, until time.Time, reason, tail scrubbed, sleep func(time.Duration)) error {
	q := url.Values{"exit": {strconv.Itoa(exit)}, "status": {"requeue"}, "trouble": {kind},
		"until": {until.UTC().Format(time.RFC3339)}, "reason": {clip(string(reason.bytes()), 200)}}
	return c.finish(ctx, runnerID, jobID, q, tail, sleep)
}

// Tripped reports a job whose proxy saw one of its fake credentials
// (#3524): it ended status (failed, or cancelled), and what says which
// value and where. The server pauses the runner's pool and raises an alert.
func (c *Client) Tripped(ctx context.Context, runnerID, jobID int64, exit int, status, what string, tail scrubbed, sleep func(time.Duration)) error {
	q := url.Values{"exit": {strconv.Itoa(exit)}, "status": {status}, "tripwire": {clip(what, 200)}}
	return c.finish(ctx, runnerID, jobID, q, tail, sleep)
}

func (c *Client) finish(ctx context.Context, runnerID, jobID int64, q url.Values, tail scrubbed, sleep func(time.Duration)) error {
	var last error
	for try := 1; try <= 5; try++ {
		rctx, stop := context.WithTimeout(ctx, 30*time.Second)
		resp, data, err := c.request(rctx, runnerID, http.MethodPost, fmt.Sprintf("/api/runner/jobs/%d/finish?%s", jobID, q.Encode()), tail.bytes(), nil)
		stop()
		switch {
		case err != nil:
			last = err
		case resp.StatusCode == http.StatusOK, resp.StatusCode == http.StatusNotFound:
			return nil
		default:
			last = fmt.Errorf("HTTP %d: %s", resp.StatusCode, firstLine(string(data)))
		}
		if try < 5 {
			sleep(time.Duration(try*2) * time.Second)
		}
	}
	return last
}

// stopped says whether the runner has been told to stop.
func (c *Client) stopped() bool {
	if c.Stop == nil {
		return false
	}
	select {
	case <-c.Stop:
		return true
	default:
		return false
	}
}

// FetchConfig reads the machine's runners: at once with wait 0, else the
// server's long-poll for a version above since. nil is no change. The ask
// carries the machine's load (machine.Vitals).
func (c *Client) FetchConfig(ctx context.Context, since int64, wait int) (*Listing, error) {
	ctx, cancel := context.WithTimeout(ctx, time.Duration(wait)*time.Second+PollSlack)
	defer cancel()
	h := http.Header{"Accept": {"application/json"}}
	// Each ask also says how loaded the machine is (#4733), for the board to show.
	q := machine.Vitals()
	q.Set("version", strconv.FormatInt(since, 10))
	q.Set("wait", strconv.Itoa(wait))
	resp, data, err := c.request(ctx, 0, http.MethodGet, "/api/machine/config?"+q.Encode(), nil, h)
	if err != nil {
		return nil, err
	}
	switch resp.StatusCode {
	case http.StatusNoContent:
		return nil, nil
	case http.StatusOK:
		var mc Listing
		if err := json.Unmarshal(data, &mc); err != nil {
			return nil, fmt.Errorf("the machine's config isn't JSON: %w", err)
		}
		return &mc, nil
	}
	return nil, refused(resp, data)
}

// Report tells the server what the daemon did with runnerID's config at
// version: "accepted", or "rejected" with the reason. A version no longer
// the runner's current one (409) is not an error: a newer config is on its
// way, and that one is reported instead. Nor is a runner no longer the
// machine's (404): there is nothing left to report on.
func (c *Client) Report(ctx context.Context, runnerID, version int64, outcome, reason string) error {
	body, err := json.Marshal(map[string]any{"version": version, "outcome": outcome, "reason": reason})
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	h := http.Header{"Content-Type": {"application/json"}, "Accept": {"application/json"}}
	resp, data, err := c.request(ctx, 0, http.MethodPost, fmt.Sprintf("/api/machine/runners/%d/report", runnerID), body, h)
	switch {
	case err != nil:
		return err
	case resp.StatusCode == http.StatusOK, resp.StatusCode == http.StatusConflict, resp.StatusCode == http.StatusNotFound:
		return nil
	}
	return refused(resp, data)
}

// ReportWorktree tells the server, for the machine's page, that runnerID
// pruned a worktree its jobs left with uncommitted changes (#3489): what
// goes in the machine's log of changes, with outcome worktree_pruned.
func (c *Client) ReportWorktree(ctx context.Context, runnerID int64, what string) error {
	body, err := json.Marshal(map[string]any{"outcome": "worktree_pruned", "reason": clip(what, 1000)})
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	h := http.Header{"Content-Type": {"application/json"}, "Accept": {"application/json"}}
	resp, data, err := c.request(ctx, 0, http.MethodPost, fmt.Sprintf("/api/machine/runners/%d/report", runnerID), body, h)
	switch {
	case err != nil:
		return err
	case resp.StatusCode == http.StatusOK, resp.StatusCode == http.StatusNotFound:
		return nil
	}
	return refused(resp, data)
}

// ReportCeiling tells the server the machine's ceiling and the executors it
// offers (PUT /api/machine/ceiling, #2615), for the Machines page to show
// and to say which runner fields fall outside it. A refusal (the key
// revoked, or the server finding the ceiling invalid) is a *Refused: asking
// again won't change the answer. Anything else (no answer, a 5xx) is worth
// another try.
func (c *Client) ReportCeiling(ctx context.Context, ceil machine.Ceiling) error {
	body, err := json.Marshal(map[string]any{"ceiling": ceil.Reported()})
	if err != nil {
		return err
	}
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	h := http.Header{"Content-Type": {"application/json"}, "Accept": {"application/json"}}
	resp, data, err := c.request(ctx, 0, http.MethodPut, "/api/machine/ceiling", body, h)
	switch {
	case err != nil:
		return err
	case resp.StatusCode == http.StatusOK:
		return nil
	case resp.StatusCode == http.StatusUnprocessableEntity:
		return &Refused{Status: resp.StatusCode, Text: strings.TrimSpace(string(data))}
	}
	return refused(resp, data)
}

func isHex(s string) bool {
	if s == "" || len(s) > 64 {
		return false
	}
	for _, r := range s {
		if !(r >= '0' && r <= '9' || r >= 'a' && r <= 'f' || r >= 'A' && r <= 'F') {
			return false
		}
	}
	return true
}

func firstLine(s string) string {
	s = strings.TrimSpace(s)
	if i := strings.IndexByte(s, '\n'); i >= 0 {
		s = s[:i]
	}
	if len(s) > 200 {
		s = s[:200]
	}
	return s
}

// clip cuts s to at most n bytes, never inside a character.
func clip(s string, n int) string {
	if len(s) <= n {
		return s
	}
	for n > 0 && !utf8.RuneStart(s[n]) {
		n--
	}
	return s[:n]
}

// Intent fetches the job's card text as its owner signed it, uncut, with
// the passkey's assertion (GET /api/runner/jobs/:id/intent, #3532). Every
// field is the server's word: intent.Verify checks it against the
// machine's pinned keys. ErrLost is a job no longer this runner's (404).
func (c *Client) Intent(ctx context.Context, runnerID, jobID int64) (intent.Signed, error) {
	var s intent.Signed
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	resp, data, err := c.request(ctx, runnerID, http.MethodGet, fmt.Sprintf("/api/runner/jobs/%d/intent", jobID), nil,
		http.Header{"Accept": {"application/json"}})
	switch {
	case err != nil:
		return s, err
	case resp.StatusCode == http.StatusNotFound:
		return s, ErrLost
	case resp.StatusCode != http.StatusOK:
		return s, refused(resp, data)
	}
	if err := json.Unmarshal(data, &s); err != nil {
		return s, fmt.Errorf("the signed text isn't JSON: %w", err)
	}
	return s, nil
}

// OwnerKeys is GET /api/runner/owner-keys's answer (#3532): the passkeys
// of the owner of a runner's board tree, with the origin and relying party
// id they sign for, for the person at the machine to compare and pin.
type OwnerKeys struct {
	Origin  string     `json:"origin"`
	RPID    string     `json:"rp_id"`
	OwnerID int64      `json:"owner_id"`
	Keys    []OwnerKey `json:"keys"`
}

// OwnerKey is one of the owner's passkeys as the server lists it: its
// credential id and SPKI in base64url, and the server's fingerprint.
type OwnerKey struct {
	Name         string `json:"name"`
	CredentialID string `json:"credential_id"`
	Algorithm    string `json:"algorithm"`
	SPKI         string `json:"spki"`
	Fingerprint  string `json:"fingerprint"`
}

// FetchOwnerKeys asks the server for the passkeys of the owner of
// runnerID's board tree.
func (c *Client) FetchOwnerKeys(ctx context.Context, runnerID int64) (OwnerKeys, error) {
	var k OwnerKeys
	ctx, cancel := context.WithTimeout(ctx, 30*time.Second)
	defer cancel()
	resp, data, err := c.request(ctx, runnerID, http.MethodGet, "/api/runner/owner-keys", nil,
		http.Header{"Accept": {"application/json"}})
	switch {
	case err != nil:
		return k, err
	case resp.StatusCode != http.StatusOK:
		return k, refused(resp, data)
	}
	if err := json.Unmarshal(data, &k); err != nil {
		return k, fmt.Errorf("the owner's keys aren't JSON: %w", err)
	}
	return k, nil
}
