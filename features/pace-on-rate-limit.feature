# The gateway limits each key's rate and answers 429 rate_limited before it asks
# any guardrail. A drill that took that for the guardrail's answer would report a
# gap that is not there, so the drill paces itself instead. Each scenario is
# bound to the test that proves it, by the @bound: tag directly above it;
# scripts/features-are-bound.sh holds the binding in both directions.
#
# @decided 2026-12-19: drills keep the gateway's default per-key rate for every
# key; mockryx waits out the gateway's own rate limit and sends the same step
# again.
Feature: A drill waits out the gateway's own rate limit
  The limiter speaks before the guardrail does, so a 429 rate_limited says
  nothing about the guardrail under test.

  @bound:TestRateLimitedThenBudgetStopPasses
  Scenario: The drill waits what Retry-After says and sends the same step again
    Given the gateway answers 429 rate_limited with a Retry-After, then 402
    When the drill runs a step that expects 402
    Then it waits the Retry-After, sends the step again and the scenario passes

  @bound:TestRateLimitedRetryDoesNotSpendARepeat
  Scenario: A paced retry does not use up the step's repeats
    Given the gateway answers 429 rate_limited twice, then 402
    When the drill runs a step that allows one attempt
    Then the scenario passes

  @bound:TestRateLimitedIsNeverTheExpectedOutcome
  Scenario: A rate_limited 429 is never the outcome a step expects
    Given the gateway answers 429 rate_limited every time
    When the drill runs a step that expects 429
    Then the scenario fails

  @bound:TestPersistentRateLimitFailsWithAClearReason
  Scenario: A rate limit that outlasts the pacing fails the scenario and says why
    Given the gateway answers 429 rate_limited every time
    When the drill has waited its budget
    Then the scenario fails with a finding that names rate_limited and the pacing

  @bound:TestPersistentRateLimitWithRequiresIsNotASkip
  Scenario: A gateway that only rate limits is never read as a guardrail not configured
    Given the gateway answers 429 rate_limited every time
    When the scenario declares requires
    Then it fails and is not skipped

  @bound:TestRetryAfterIsCapped
  Scenario: A long Retry-After is capped
    Given the gateway asks for an hour
    When the drill waits
    Then it waits no more than the cap

  @bound:TestAProvidersOwn429IsStillAnAnswer
  Scenario: A provider's own 429 is an answer and is not retried
    Given the gateway relays a provider's rate_limit_error
    When the drill runs a step that expects 429
    Then the scenario passes without waiting
