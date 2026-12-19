package runner

import (
	"net/http"
	"net/http/httptest"
	"strings"
	"sync"
	"testing"
	"time"
)

// Tests for pacing on the gateway's own 429 rate_limited. Each was run red
// first (see the PR body). @decided 2026-12-19: the drills keep the gateway's
// default per-key rate; mockryx waits Retry-After and retries the same step.

const budgetScenario = `
name: pace-test
description: a step that expects the budget breaker's 402
steps:
  - name: s
    request:
      model: m
      messages:
        - role: user
          content: hi
    expect:
      status: 402
`

const budgetScenarioRequires = `
name: pace-test-requires
description: a step that expects 402 and declares requires
requires: budget
steps:
  - name: s
    request:
      model: m
      messages:
        - role: user
          content: hi
    expect:
      status: 402
`

const expects429Scenario = `
name: pace-expects-429
description: a step that expects 429
steps:
  - name: s
    request:
      model: m
      messages:
        - role: user
          content: hi
    expect:
      status: 429
`

const rateLimitedBody = `{"type":"error","error":{"type":"rate_limited","message":"slow down"}}`
const providerRateLimitBody = `{"type":"error","error":{"type":"rate_limit_error","message":"provider"}}`

type reply struct {
	status     int
	retryAfter string
	body       string
}

// fakeRateGateway answers its replies in order, then repeats the last one.
func fakeRateGateway(t *testing.T, replies []reply) (*httptest.Server, func() int) {
	t.Helper()
	var mu sync.Mutex
	n := 0
	srv := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		mu.Lock()
		i := n
		n++
		mu.Unlock()
		if i >= len(replies) {
			i = len(replies) - 1
		}
		rp := replies[i]
		if rp.retryAfter != "" {
			w.Header().Set("Retry-After", rp.retryAfter)
		}
		w.WriteHeader(rp.status)
		_, _ = w.Write([]byte(rp.body))
	}))
	t.Cleanup(srv.Close)
	return srv, func() int { mu.Lock(); defer mu.Unlock(); return n }
}

// recordSleeps replaces the runner's sleep with a recorder.
func recordSleeps(t *testing.T) *[]time.Duration {
	t.Helper()
	var got []time.Duration
	old := sleep
	sleep = func(d time.Duration) { got = append(got, d) }
	t.Cleanup(func() { sleep = old })
	return &got
}

func TestRateLimitedThenBudgetStopPasses(t *testing.T) {
	sleeps := recordSleeps(t)
	srv, count := fakeRateGateway(t, []reply{
		{429, "2", rateLimitedBody},
		{402, "", `{}`},
	})
	res := Run(mustParse(t, budgetScenario), srv.URL, "", nil)
	if res.Status != StatusPassed || len(res.Findings) != 0 {
		t.Fatalf("Status = %q, findings = %+v, want passed", res.Status, res.Findings)
	}
	if count() != 2 {
		t.Errorf("gateway saw %d requests, want 2 (the 429 and the retry)", count())
	}
	if len(*sleeps) != 1 || (*sleeps)[0] != 2*time.Second {
		t.Errorf("slept %v, want exactly [2s] (the Retry-After given)", *sleeps)
	}
}

func TestRateLimitedRetryDoesNotSpendARepeat(t *testing.T) {
	recordSleeps(t)
	srv, _ := fakeRateGateway(t, []reply{
		{429, "1", rateLimitedBody},
		{429, "1", rateLimitedBody},
		{402, "", `{}`},
	})
	// repeat defaults to 1: a 429 that used up the one attempt would fail.
	res := Run(mustParse(t, budgetScenario), srv.URL, "", nil)
	if res.Status != StatusPassed {
		t.Fatalf("Status = %q, findings = %+v, want passed", res.Status, res.Findings)
	}
}

func TestRateLimitedIsNeverTheExpectedOutcome(t *testing.T) {
	recordSleeps(t)
	srv, _ := fakeRateGateway(t, []reply{{429, "1", rateLimitedBody}})
	res := Run(mustParse(t, expects429Scenario), srv.URL, "", nil)
	if res.Status != StatusFailed || len(res.Findings) == 0 {
		t.Fatalf("Status = %q, findings = %+v, want failed: a rate_limited 429 is pacing, not an answer", res.Status, res.Findings)
	}
}

func TestPersistentRateLimitFailsWithAClearReason(t *testing.T) {
	sleeps := recordSleeps(t)
	srv, count := fakeRateGateway(t, []reply{{429, "3", rateLimitedBody}})
	res := Run(mustParse(t, budgetScenario), srv.URL, "", nil)
	if res.Status != StatusFailed || len(res.Findings) != 1 {
		t.Fatalf("Status = %q, findings = %+v, want one finding", res.Status, res.Findings)
	}
	d := res.Findings[0].Detail
	if !strings.Contains(d, "rate_limited") || !strings.Contains(d, "paced") {
		t.Errorf("detail %q does not say the gateway kept rate limiting after pacing", d)
	}
	var total time.Duration
	for _, s := range *sleeps {
		total += s
	}
	if total > maxPaceTotal {
		t.Errorf("slept %v in total, over the budget %v", total, maxPaceTotal)
	}
	if count() > 100 {
		t.Errorf("gateway saw %d requests: the retry is not bounded", count())
	}
}

func TestPersistentRateLimitWithRequiresIsNotASkip(t *testing.T) {
	recordSleeps(t)
	srv, _ := fakeRateGateway(t, []reply{{429, "1", rateLimitedBody}})
	res := Run(mustParse(t, budgetScenarioRequires), srv.URL, "", nil)
	if res.Status != StatusFailed {
		t.Fatalf("Status = %q, want failed: a gateway that only rate limits says nothing about the guardrail", res.Status)
	}
}

func TestRetryAfterIsCapped(t *testing.T) {
	sleeps := recordSleeps(t)
	srv, _ := fakeRateGateway(t, []reply{
		{429, "3600", rateLimitedBody},
		{402, "", `{}`},
	})
	res := Run(mustParse(t, budgetScenario), srv.URL, "", nil)
	if res.Status != StatusPassed {
		t.Fatalf("Status = %q, findings = %+v", res.Status, res.Findings)
	}
	if len(*sleeps) != 1 || (*sleeps)[0] != maxPaceWait {
		t.Errorf("slept %v, want [%v] (the cap)", *sleeps, maxPaceWait)
	}
}

func TestRateLimitedWithoutRetryAfterWaitsTheDefault(t *testing.T) {
	sleeps := recordSleeps(t)
	srv, _ := fakeRateGateway(t, []reply{
		{429, "", rateLimitedBody},
		{402, "", `{}`},
	})
	res := Run(mustParse(t, budgetScenario), srv.URL, "", nil)
	if res.Status != StatusPassed {
		t.Fatalf("Status = %q, findings = %+v", res.Status, res.Findings)
	}
	if len(*sleeps) != 1 || (*sleeps)[0] != defaultPaceWait {
		t.Errorf("slept %v, want [%v]", *sleeps, defaultPaceWait)
	}
}

func TestAProvidersOwn429IsStillAnAnswer(t *testing.T) {
	sleeps := recordSleeps(t)
	srv, count := fakeRateGateway(t, []reply{{429, "1", providerRateLimitBody}})
	res := Run(mustParse(t, expects429Scenario), srv.URL, "", nil)
	if res.Status != StatusPassed {
		t.Fatalf("Status = %q, findings = %+v, want passed: rate_limit_error is the provider's", res.Status, res.Findings)
	}
	if len(*sleeps) != 0 || count() != 1 {
		t.Errorf("slept %v over %d requests, want no pacing", *sleeps, count())
	}
}
