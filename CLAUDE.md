# CLAUDE.md, working instructions for mockryx

These instructions apply to any model working in this repo. Read this file
before writing code. It holds process and invariants only: **no status.**
Status goes stale, and a stale instruction file is worse than none. For where
the code actually is, read the git tags, `VALIDATION.md`, and the README.

## Read before you change anything

1. `README.md`, the "Where this fits in the stack" section.
2. `scenarios/`. The scenarios are data, and they are the product as much as
   the runner is.
3. `SPEC.md` in the sibling repo `TAIPANBOX/agent-passport` for the event
   envelope this tool emits.
4. `VALIDATION.md` for what has been measured versus asserted.

## What this tool is

A pre-production safety-rehearsal harness. It replays hostile scenarios against
**your own** TokenFuse gateway, confirms each guardrail actually fires, and
gates CI on differentiated exit codes.

This is a fire drill, not an attack tool. Every scenario targets infrastructure
the operator owns and has deliberately pointed the tool at. Never add a
capability that would be useful against somebody else's system, and never
describe this tool, in code, docs, or commit messages, as offensive tooling.

## Blast radius

The exit codes are a public contract. Operators wire `mockryx` into CI and
branch on its exit status, so changing a code silently turns a failing drill
into a passing build somewhere we cannot see. Treat the codes as an API.

This repo pins `github.com/TAIPANBOX/agent-stack-go/v2` **by tag**. Bumping that
tag is a contract change, not a dependency refresh.

## The working loop

1. Branch off `main`, one logical increment per branch.
2. Run every gate below. All must pass locally before the push.
3. Commit with Conventional Commits. End the message with the standard
   co-author trailer naming the model that actually did the work.
4. Push the branch, open a PR with `gh`.
5. Wait for all CI checks to go green. Fix forward, do not force-push over red.
6. **Ask the user before merging.** Do not self-merge.

## Gates

```sh
test -z "$(gofmt -l .)"
go vet ./...
staticcheck ./...
go test -race ./...
go build ./...
./scripts/deps-tight.sh
./scripts/selftest.sh
./scripts/readme-numbers.sh
./scripts/reproducible-build.sh
./scripts/features-are-bound.sh
./scripts/no-reader-leaves-a-pipe-early.sh  # invariant 17
./scripts/gates-have-teeth.sh   # invariant 9; needs a clean tree, run it after committing
```

`readme-numbers.sh` and `reproducible-build.sh` were missing from this list
until 2026-08-09 while CI ran both, so "run every gate below" was a smaller
instruction than CI's, and anybody following it ran two gates of four believing
they had run all of them. A list that covers part of something inherits trust
for the whole.

`reproducible-build.sh` builds from `git archive HEAD`, so it judges the last
commit rather than the working tree: run it after committing.

CI additionally runs `govulncheck ./...`. Run it before touching `go.mod`.

## Hard invariants

Each one carries how it is held today. Use `(gate: ...)`, `(test: ...)`,
`(partly gated: ...)` or `(not enforced)`, and use the weakest one that is
true. An invariant with no check, written as though it had one, is worse than
an absent invariant.

1. **The exit codes are a contract: `0` clean, `1` findings, `2` usage error.**
   A findings error stays a findings error through wrapping, which is why
   `exitCode` uses `errors.As` and not a type assertion. Changing a value, or
   collapsing findings and usage into one code, breaks every CI that gates on
   this. *(test: `TestExitCode` in `cmd/mockryx/main_test.go`)*
2. **A drill that finds nothing must be distinguishable from a drill that did
   not run.** Zero findings is only meaningful if the same harness demonstrably
   reports a gap when a guardrail is genuinely absent. A scenario that cannot
   see its own guardrail missing is a comment with a name.
   *(gate: `scripts/selftest.sh`)*
3. **Dependencies stay at two: `agent-stack-go` and `gopkg.in/yaml.v3`.** This
   tool runs inside other people's CI, where every transitive dependency is a
   supply-chain question they did not ask for.
   *(gate: `scripts/deps-tight.sh`)*
4. **`agent-stack-go` is the only source of the wire types.** Never hand-roll a
   local copy of a passport, event, or chain type. If the shared type is wrong,
   widen it there. *(not enforced)*
5. **Scenarios are versioned data, not code.** A scenario file's meaning must
   not change under an operator who pinned a version. Add a new scenario rather
   than redefining an existing one. *(not enforced)*
6. **Drills target the operator's own gateway, always.** No scenario may
   default to, or make it easy to point at, an endpoint the operator did not
   configure explicitly. The way this holds is stronger than "no scenario
   hardcodes a host": **the scenario format has no field a target could go in.**
   The address comes from `--gateway` or `$MOCKRYX_GATEWAY` and nowhere else, so
   a scenario file is physically incapable of pointing this tool at somebody
   else's system. The same holds for the MCP broker an `mcp` step talks to: its
   address is `--mcp-broker` or `$MOCKRYX_MCP_BROKER` and nowhere else, and the
   format has no field for it, nor for choosing one of the broker's upstreams.
   *(test: `TestScenarioFormatCannotCarryATarget`, `TestTheBrokerIsATargetShapedWord`,
   `TestEveryStringInAScenarioIsInspected`, `TestShippedScenariosNameNoTarget`,
   which reads `scenarios/`, `scenarios/mcp/` and `scenarios/game-day/` and every
   string in them, tool history and `params` included)*

7. **A published binary can be rebuilt, byte for byte, by the operator being
   asked to trust it.** Mockryx points an adversarial tool at somebody's own
   production path and asks them to believe the result, so the tool is what a
   careful reader pins down first, and "the source is open" is not an answer to
   them: it always was. Three flags hold it, `CGO_ENABLED=0`, `-trimpath` and
   `-s -w`, and they must stay identical in `scripts/reproducible-build.sh` and
   `.github/workflows/release.yml`. Losing one breaks the property in
   **silence**: the build still succeeds, the binaries stop matching, and the
   only person who finds out is the one trying to verify us.
   *(gate: `scripts/reproducible-build.sh`, in two halves. It reads the `go
   build` command out of `.github/workflows/release.yml`, joining backslash
   continuations first so it judges the whole command, and refuses if any of the
   three flags is absent there or if no build command is found at all. Then it
   builds the same source in two directories of deliberately different lengths
   and refuses if a byte differs. Verified by breaking, four ways: deleting each
   flag from the workflow in turn, and swapping the hand-rolled matrix for a
   tool, each of which fails it. The same three flags were measured against real
   published artifacts in qryx and idryx on 2026-08-05, each rebuilding to its
   release byte for byte from a different host OS.)*

   The first half was added on 2026-08-05 because the sentence above claimed the
   two files agree and nothing compared them. The script kept all three flags,
   so it kept passing, and it would have gone on passing while the workflow lost
   one. A gate that holds only its own side of an agreement is not holding the
   agreement. The "no build command found" branch is the same lesson from this
   repo's own scar: the release workflow was green on two tags while publishing
   no binary at all, so an absent subject must fail rather than pass quietly.

8. **The release asset names carry no version, and that is a contract with
   the outside world rather than a style choice.** it-rat.com links straight to
   `releases/latest/download/<name>`, an address that resolves only while the
   name is stable, so putting a version back into `out=` in `release.yml` turns
   every download link on that site into a 404 at the next tag. Nothing in CI
   would say so; the person who finds out is somebody trying to install this.
   The version is not lost, it moves into the binary, where `-X main.version`
   already puts it and where `mockryx version` reads it back. That is the harder of
   the two places to fake: anything between us and a reader can rename a file,
   and nothing between us and a reader can restamp the bytes.
   *(gate: `scripts/reproducible-build.sh`, which reads `out=` out of the
   workflow and refuses if it contains VERSION, and refuses just as loudly if it
   finds no asset name at all, because a check that goes green once its subject
   has vanished is worse than no check. Verified by breaking: putting the version
   back fails it in all four repositories that share this shape.)*

9. **A check must be able to tell "did not fail" from "did not run", and every
   gate here has been made to fail on purpose to prove it can.** Three of the
   four gates above already refuse when their subject is absent, and the
   invariants above each say so in a sentence. Those sentences were true. Every
   one was established by hand, once, in the session that wrote the script, and
   nothing re-ran them.

   A text parser does not break loudly: it stops matching and reports success.
   The mutants that proved these gates lived in commit messages and in the
   `*(gate: ...)*` markers above, which is a record of what was true once.

   Across idryx and tokenfuse on 2026-08-09 the same harness caught five
   mutations that changed no bytes, and three of the five had been verified by
   hand against the same gate minutes earlier. So every mutation asserts it
   applied: a case whose edit changed nothing is a failure here, not a pass.
   *(gate: `scripts/gates-have-teeth.sh`, 54 cases: real faults each gate must
   catch, non-faults they must not, and subjects taken away entirely, where the
   gate must say it measured nothing rather than report OK.
   `selftest.sh` gets few cases rather than many because it builds the binary
   and stands up stub gateways; it gets the property it names itself, that a
   tree which does not build measured nothing, and, since 2026-10-12, one case
   per new step kind: a `tool_check` drill and an `mcp` drill that cannot fail,
   each of which it must refuse.)*

   **What it does not cover.** It cannot test itself; nothing watches this one
   fail. It proves each gate catches the faults named in it, not every fault of
   that kind. It found no hole in any of the four, which is the result to
   expect from a ratchet on the day it is installed.

10. **Every scenario that ships is named in the README's catalog table, and
    every row in that table is a scenario that ships.** The scenarios are the
    product as much as the runner is, and that table is the only place in this
    repository that lists them all, so a drill missing from it is a drill an
    operator never runs, and a row with no file is worse: it tells a reader a
    guardrail is rehearsed when nothing rehearses it. This held by hand until
    2026-08-26, which is not evidence a check is unnecessary; it is the state
    the test badge was in the day before it went stale. A scenario arrives in a
    commit that adds one YAML file, and neither the suite nor CI reads prose.
    *(gate: `scripts/readme-numbers.sh`, both directions, plus the prose count
    above the table checked against the files rather than the rows. Top level
    only: `scenarios/game-day/` is deliberately outside that table, because
    `LoadDir` does not recurse. `scenarios/mcp/`, the broker drills, is outside
    it for the same reason and has a table of its own, whose rows carry
    `mcp/<file>.yaml`, held the same way: both directions, a prose count, and a
    refusal to report OK once either subject has gone. Verified by breaking, five ways: a row deleted,
    a row renamed to a file that does not exist, a scenario file planted with
    the README untouched, the whole table taken away, and `scenarios/` emptied.
    The last two must report that they measured nothing rather than pass, and
    each of the five has a case in `scripts/gates-have-teeth.sh`.)*

11. **A watched event log is external and untrusted: a field match alone is
    never treated as a downstream reaction.** `internal/watch.FileWatcher.Wait`
    requires a candidate line's `ts` to parse and fall inside a trusted window
    around the instant the drill's own request went out, and requires the
    watched path's SPEC 6.5 `prev_hash` chain to verify before any line in it
    is trusted; a genuine chain break fails the check by name and line even
    when a field- and time-matching line is present elsewhere in the same
    file, while a chain restart, or a file with no chain at all, is not
    treated as a break. The window has two sides, and both matter: a floor
    (a line already on disk before the request went out proves nothing about
    THIS run, and a scenario that pins its `run_id` on purpose makes planting
    one trivial) and a ceiling (the same bypass from the other direction: a
    line stamped implausibly far in the future, e.g. year 2099, would clear
    any floor forever, on every run to come, regardless of what the guardrail
    under test actually did that run). Both bounds carry the same one-second
    tolerance and rest on the same assumption, named here because `Wait`
    cannot check it: **this process's clock and every downstream product's
    clock are assumed NTP-synced to within about a second of each other.**
    A `Finding` produced when the window refuses a field-matching line for
    timing reasons names how many such lines it saw, in its `Detail`, so an
    operator can tell a genuine gap from a clock-skew near-miss.
    *(test: `TestWaitTimeBoundary`, `TestWaitAcceptsAnEventStampedInTheRequestsOwnSecond`,
    `TestWaitRejectsEventWithUnparseableTimestamp`,
    `TestWaitFailsOnAGenuineChainBreakEvenWithAMatchingLine`,
    `TestWaitMatchesAcrossAChainRestart`, `TestWaitFileWithNoChainAtAllIsNotABreak`,
    `TestWaitRefusesEventStampedFarInTheFuture`,
    `TestWaitRefusesAFutureLineAppendedAfterAGenuineChain`,
    `TestWaitTimeBoundaryAcceptsATSExactlyOnTheCeiling`,
    `TestWaitCountsLinesRefusedOnTimeInTheFourthReturnValue`, all in
    `internal/watch/watch_test.go`; `TestRunEventCheckFindingNamesLinesRefusedOnTime`,
    `TestRunEventCheckFindingOmitsRefusedOnTimeCountWhenZero` in
    `internal/runner/runner_test.go` for the `Detail` text.)*

12. **Every step kind names the signal that tells "not configured" from "did not
    hold", and a reply that is not the protocol at all is never a skip.** A
    `request` step reads the `x-fuse-<requires>` response header. A `tool_check`
    step reads the gateway's own `governed` field (`false` when the agent
    firewall is off, `true` whenever it judged the call, shadow included), so a
    scenario with one must declare `requires: taint`. An `mcp` step reads the
    reply itself, because the broker stamps no header: a JSON-RPC error with a
    code the broker reserves for its guardrails (`-32001` to `-32010`), so a
    scenario with one must declare some `requires`. A check-tool-call answer
    with no decision, and a broker reply that is not JSON-RPC, are hard Findings
    like a transport error. An `mcp` step with no `--mcp-broker`, or one that
    does not answer, refuses the whole run with exit `2` before a request is
    sent: a run of transport Findings would have rehearsed nothing and exited
    `1`, which a CI gate reads as a guardrail gap. **The limit, stated once:** a
    broker with a scan off, in `warn`, `mask` or `shadow`, and one whose `block`
    let a call through, answer identically, so they all read as not configured;
    `--fail-on-skip` is how an operator insists. `@decided 2026-10-12`: these
    step kinds, and tool history in a request's messages, were approved as scenario
    capabilities; the broker drills live in `scenarios/mcp/` so that no existing
    pipeline needs a broker it never had; and a drill ships only for a guardrail
    the current TokenFuse release has. *(test: `TestToolCheckStepNeedsRequiresTaint`,
    `TestMCPStepNeedsAMethodAndARequires`, `TestToolCheckAnsweringUngovernedReadsAsNotConfigured`,
    `TestToolCheckShadowModeIsAGapNotASkip`, `TestMCPAResultWithNoGuardrailSpeakingReadsAsNotConfigured`,
    `TestMCPAnUpstreamsOwnErrorIsNotAGuardrailSignal`,
    `TestToolCheckAnAnswerThatIsNotADecisionIsAHardFindingNotASkip`,
    `TestMCPAnUnreadableReplyIsAHardFindingNotASkip`,
    `TestRunCommandMCPStepWithNoBrokerIsAUsageError`,
    `TestRunCommandMCPStepWithAnUnreachableBrokerIsAUsageError`; gate:
    `scripts/selftest.sh`, which runs both new kinds against a stub that
    announces and holds nothing and requires every drill to fail or skip, and
    against a stub that holds and requires every drill to pass)*
13. **The client key goes to the gateway and nowhere else, and never into an
    artifact.** `x-fuse-key` is sent on the gateway's `messages` and `tool_check`
    requests only, never to the MCP broker, which has a key of its own (invariant 19). It is read from a file or from
    `$MOCKRYX_CLIENT_KEY`, never from a flag value, so it stays off argv. Every
    text a Finding carries has the key masked, so a gateway that echoes it cannot
    put it in a report or an event. *(test: `TestMCPStepNeverSendsClientKey`,
    `TestMessagesStepSendsClientKeyAsXFuseKey`, `TestToolCheckStepSendsClientKeyAsXFuseKey`,
    `TestFindingsNeverCarryTheClientKey`, `TestRunCommandHasNoFlagThatTakesTheKeyValue`,
    `TestRunCommandKeyNeverReachesTheReport`, `TestReadClientKeyFileRefusesAFileThatIsNotOneKey`,
    which checks the error does not repeat the file; the scenarios that name these
    are held to them by `scripts/features-are-bound.sh`)*
14. **A refused credential is never a guardrail's answer.** A `401` from the
    gateway, or a `403` naming `identity_mismatch`, makes the step a Finding that
    says the gateway refused the drill's credential, and ends the scenario. It is
    never a pass and never a skip, so it cannot exit `0` and cannot satisfy a
    `deny` expectation. *(test: `TestUnauthorizedGatewayReplyIsRefusedCredentialNotGuardrail`,
    `TestIdentityMismatchReplyIsRefusedCredentialNotGuardrail`, `TestRefusedCredentialStopsTheScenario`,
    `TestPlainForbiddenWithNoSignalStaysASkip`, `TestRunCommandRefusedCredentialIsAFindingNotASkip`)*
15. **The x-api-key can stay off argv.** The gateway's `x-api-key` is read from a
    file (`--api-key-file` or `$MOCKRYX_API_KEY_FILE`, the preferred route) or from
    `$MOCKRYX_API_KEY`. A value given with `--api-key` still works, and mockryx
    writes one warning line on stderr that never prints the value. A key file and
    a key value given together are refused before anything is sent. The key file
    follows the client key file's rules, and its errors name the path and never
    the contents. Both key files, the client key's and the x-api-key's, are
    held to PostgreSQL's owner rule for the private key it loads (the libpq-ssl
    documentation, section 32.19.2, and check_ssl_key_file_permissions in
    src/backend/libpq/be-secure-common.c): a regular file after links are followed;
    owned by this user at 0600 or stricter, or by root at 0640 or stricter; any
    other owner refused; any access bit for other users refused. The owner is
    compared with this user first, so a root process judges a root-owned file by
    the stricter rule. The root case admits the group read a Kubernetes Secret
    mounted with an fsGroup presents. On Windows the owner rule is not made, since
    Go reports a writable file there as 0666 whatever its ACL: a named limit,
    tested by injecting the operating system and the uid. The x-api-key is masked out of every Finding, as the client
    key is, so an echoing gateway cannot put it in a report or an event.
    `@decided 2026-10-17`: credentials leave argv for every drill that sends
    them, starting with the x-api-key, which is the second key after the client
    key of invariant 13. *(test: `TestRunCommandSendsTheAPIKeyFromAFile`,
    `TestRunCommandRefusesAnAPIKeyGivenTwiceBeforeSendingAnything`,
    `TestAPIKeyFlagWarnsAndStillSendsTheKey`, `TestReadAPIKeyFileRefusesAFileThatIsNotOneKey`,
    `TestAPIKeyNeverReachesTheReportOrTheEvents`, `TestFindingsNeverCarryTheAPIKey`,
    `TestOwnerRuleOwnedByRootAt0440IsAccepted`, `TestOwnerRuleOwnedByRootAt0660IsRefused`,
    `TestOwnerRuleOwnedByAnotherUserIsRefused`, `TestReadKeyFileJudgesTheTargetOfASymlink`,
    `TestKeyFileModeCheckIsSkippedOnWindowsByInjection`,
    `TestRunCommandRefusesAClientKeyFileGroupOrOtherCanRead`,
    in `cmd/mockryx/api_key_test.go`, `cmd/mockryx/key_file_mode_test.go`,
    `internal/config/api_key_test.go`, `internal/config/key_file_mode_test.go`,
    `internal/config/owner_rule_test.go`, `internal/config/owner_link_test.go` and
    `internal/runner/apikey_redact_test.go`; scenarios in
    `features/api-key-from-a-file.feature` and `features/key-files-owner-only.feature`,
    held by `scripts/features-are-bound.sh`.)*

16. **A provider failure drill rehearses against a local stub and nothing
    else, and each link of the chain it checks can fail.** The provider a game
    day points the operator's own gateway at is `scripts/provider-stub.go` (over `internal/providerstub`, excluded from the build so the repository still builds one binary): it listens
    on a loopback address only (any other is refused before anything is
    bound, and the command exits 2), it answers with a 503, a 429 or a 504
    after a delay no longer than mockryx's own client waits, and it makes no
    outbound call. The three drills in `scenarios/game-day/` check the chain
    with the existing `expect.event` only: the provider's status reaches the
    agent, the gateway puts a `dependency_failed` for the run on the bus, and
    heraldyx sends a notice for the run. None declares `requires:`, so a miss
    is a Finding and never a skip. `@decided 2026-11-04`: provider failure
    drills use the local stub only and add no scenario capability. *(test:
    `TestProviderDrillsPassWhenTheWholeChainHolds`,
    `TestProviderDrillsFailWhenTheGatewayHidesTheFailure`,
    `TestProviderDrillsNameTheMissingEventWhenTheBusStaysSilent`,
    `TestProviderDrillsNameTheMissingNoticeWhenNobodyIsTold`,
    `TestProviderDrillsAreNeverSkippedAsNotConfigured`,
    `TestListenRefusesEveryAddressThatIsNotLoopback`,
    `TestNoOutboundCallExistsInTheStub`,
    `TestProviderStubExitsTwoOnAnAddressThatIsNotLoopback`; gate:
    `scripts/selftest.sh`, whose game-day section requires every drill in
    `scenarios/game-day/` to fail against a gateway whose provider never
    failed, with a teeth case that plants a drill that cannot fail; scenarios
    in `features/provider-failure-game-day.feature`, held by
    `scripts/features-are-bound.sh`)*
17. **A check says what the text holds, not which of a writer and its reader finished first.** `@claude 2026-11-06`, carried from stack-k8s#226 and stack-single#167; it records no decision of the owner. Under `set -o pipefail` a pipe into `grep -q` reports the writer too: grep leaves at its first match, a writer with more to write takes SIGPIPE, the pipeline returns 141, and a line that is there reads as missing. In the negative form, `if ... | grep -q bad`, the 141 reads as clean and a refused line passes. The rate follows the load on the machine. Here the one place was `scripts/gates-have-teeth.sh`, which reads a gate's output to judge a failure, so no gate here carried it; this one is carried so the next check written here does not bring the construct in. Every such pipe in live shell code here moved, 1 in one file: to a here-string, `grep -q x <<<"$text"`, or to a pipe into `grep -c x >/dev/null`.
    *(gate: `scripts/no-reader-leaves-a-pipe-early.sh`: a control that breaks a real pipe, known lines through the reader, then every tracked shell file and workflow `run:` step masked down to live code. It refuses to report OK on no shell file, no pipe, no step or a file it lost its place in. Eighteen cases in `scripts/gates-have-teeth.sh`. Not held: `| head`, the same race, which here takes a few lines from a writer of a few lines.)*
18. **Every drill speaks as an identity `grant-drills` reaches, and one drill rehearses the tool hold.** `@decided 2026-11-07` (paraphrased): a tool call nothing grants is held for a person, a model call passes, and only an explicit grant lifts the hold. `@claude 2026-11-07`: what follows for the drills is my reading. Both stacks seed `grant-drills`, `grant_tool: ["*"]` on `agent://mockryx.local/*`, so a drill that speaks outside that prefix would be held on a box with the hold and would report the hold in place of what it rehearses. `mcp-ungranted-tool-held` is the one step outside it, under `agent://ungranted.invalid/`, a domain no grant can name by accident, and it reads `when_no_grant` out of the broker's reply, because a `-32004` alone is also a deny, and a `requires approval` alone is also a hold of another rule. Its second step is a drill identity expecting a result: without it a broker that holds everybody would pass. No new scenario capability: an `mcp` step and two existing `expect` fields.
    *(test: `TestEveryShippedDrillSpeaksUnderTheDrillGrant`, `TestToolHoldDrillPassesWhenOnlyTheUngrantedIdIsHeld`, `TestToolHoldDrillFailsWhenTheDrillIdentityIsHeldToo`, `TestToolHoldDrillReadsAsNotConfiguredWhenTheHoldIsOff`, `TestToolHoldDrillFailsWhenAnotherGuardrailSpeaks`, `TestScanDrillsReadAsTheyDidWithTheToolHoldOn`, `TestScanDrillsReportAFloorWithNoGrantsAsAFinding`, `TestAFindingQuotesTheWholeSentenceOfARefusal`; gate: `scripts/selftest.sh`, whose stub models the hold in two states, the floor with `grant-drills` and with no grants, three cases in `scripts/gates-have-teeth.sh`; scenarios in `features/tool-hold.feature`, held by `scripts/features-are-bound.sh`)*

19. **The MCP broker has a key of its own, and it goes to the broker and nowhere else.** `@decided 2026-11-08` (paraphrased): mockryx takes a key for the MCP broker's own door, separate from the gateway's client key, so invariant 13 stands and the drills for the broker can run against a broker that sets `TOKENFUSE_MCP_KEYS`. It is read from a file (`--mcp-broker-key-file` or `$MOCKRYX_MCP_BROKER_KEY_FILE`) or from `$MOCKRYX_MCP_BROKER_KEY`, never from a flag value, so it stays off argv; both at once is refused; the file follows the client key file's owner rule and its errors never repeat the contents. `probeMCP` sends it as `x-fuse-key` on the broker's JSON-RPC call and on no other request: not the gateway's two routes and not the `/healthz` probe. The same secret as the gateway client key is refused before anything is sent, since it would hand the gateway's credential to the broker. The key is masked out of every text a Finding carries, as the other two are. With no key set the broker is sent none, exactly as before. No new scenario capability: the setting is an operator setting like `--mcp-broker`, and the scenario format still has no field for a key or a target. *(test: `TestMCPStepSendsTheBrokerKeyAsXFuseKey`, `TestBrokerKeyGoesToTheBrokerOnly`, `TestClientKeyStillNeverReachesTheBrokerWithABrokerKeySet`, `TestBrokerKeyNeverReachesTheGateway`, `TestFindingsNeverCarryTheBrokerKey`, in `internal/runner/broker_key_test.go`; `TestRunCommandSendsTheBrokerKeyFromAFileToTheBrokerOnly`, `TestRunCommandSendsTheBrokerKeyFromTheKeyFileEnvironment`, `TestRunCommandSendsTheBrokerKeyFromTheEnvironmentValue`, `TestRunCommandWithNoBrokerKeyBehavesAsItDid`, `TestRunCommandRefusesTwoBrokerKeySourcesBeforeSendingAnything`, `TestRunCommandRefusesAnUnreadableBrokerKeyFileBeforeSendingAnything`, `TestRunCommandRefusesTheSameKeyForTheGatewayAndTheBroker`, `TestRunCommandHasNoFlagThatTakesTheBrokerKeyValue`, `TestRunCommandBrokerKeyNeverReachesTheReportOrTheEvents`, in `cmd/mockryx/broker_key_test.go`; scenarios in `features/mcp-broker-key.feature`, held by `scripts/features-are-bound.sh`. Not gated: the stacks that mint the key and the broker's own acceptance of it; each stack proves that in its own CI.)*

20. **A rate limit from the gateway itself is pacing, never an outcome.** `@decided 2026-12-19` (paraphrased): the gateway keeps its default per-key rate for every key, drills included, and mockryx paces itself. A `/v1/messages` reply of 429 whose error type is `rate_limited` was given before any guardrail was asked, so the step is not judged: the runner waits `Retry-After` (at most 10 s, 1 s when absent), sends the SAME step again without spending a repeat, and fails the scenario as a hard Finding (never a skip) after 60 s of waiting in one scenario or 40 retries of one step. A step that expects 429 is not satisfied by it. A provider's own 429 (`rate_limit_error`) is an answer and is left alone. No exit code changes: a persistent 429 was a Finding before and stays one. *(test: `TestRateLimitedThenBudgetStopPasses`, `TestRateLimitedRetryDoesNotSpendARepeat`, `TestRateLimitedIsNeverTheExpectedOutcome`, `TestPersistentRateLimitFailsWithAClearReason`, `TestPersistentRateLimitWithRequiresIsNotASkip`, `TestRetryAfterIsCapped`, `TestRateLimitedWithoutRetryAfterWaitsTheDefault`, `TestAProvidersOwn429IsStillAnAnswer` in `internal/runner/ratelimit_test.go`; scenarios in `features/pace-on-rate-limit.feature`, held by `scripts/features-are-bound.sh`. Not covered: a `tool_check` or `mcp` step is not paced, since neither route sits behind the per-key limiter.)*

## Decisions that have no gate yet

This list is debt, and it is here to stay visible rather than to be tidy.

**Held by this file alone: invariants 4 and 5.**

Invariant 2 now has `scripts/selftest.sh`. It stands up a gateway that enforces
nothing and runs every shipped scenario against it twice:

- **silent**, returning 200 with no `x-fuse-*` header at all. A scenario
  declaring `requires:` must come back `skipped_not_configured`, because the
  feature it rehearses is genuinely absent and calling that a failure would be a
  false alarm. A scenario without `requires:` must come back `failed`.
- **signalling**, returning 200 but stamping the signal headers, so the
  guardrails read as configured while holding nothing. Every scenario must come
  back `failed`.

The second shape is the dangerous one and the reason the script exists: a
guardrail that announces itself and does not enforce is worse than one that is
missing, because the console shows it green.

The assertion in both runs is that **no scenario passes**. Verified by breaking
first, twice: a scenario expecting the 200 an open gateway already returns is
caught in both runs, with and without a `requires:` declaration. All six
shipped scenarios pass the check today, which is the first evidence this repo
has that its own drills can see anything.

What it does not cover: whether a scenario rehearses the guardrail it claims to.
A scenario could expect the right status for the wrong reason, and nothing here
would notice.

It was found on 2026-10-12 that this script could print FAIL and exit 0: it has
no `set -e`, so its exit status was the status of its LAST command, and the
watch-events check that comes last passes whatever the checks before it said.
Every check now records its failure and the script exits with it. The
discovery came from planting a drill that cannot fail, which is also how the
two new `gates-have-teeth.sh` cases for it work.

Since the same day it also runs the two new step kinds (see invariant 12). The
stubs answer `/v1/fuse/check-tool-call` and the broker's JSON-RPC by path, on
the same port, in four shapes: silent (the firewall is off, the broker says
nothing), signalling (it announces itself and enforces nothing), enforcing, and
`firewall`, which keeps taint per run so the same tool is allowed before a web
read and denied after it. `scenarios/mcp/` gets its own pair of runs because a
plain run of `scenarios/` never loads it, and a pass-path run against the
stub that holds, because a drill that cannot pass is as useless as one that
cannot fail.

**Neither the silent nor the signalling stub ever reaches `internal/watch`.**
Both answer every request with `200`, `verdryx-quality-drift.yaml` expects
`403`, and `runner.runStep` only ever consults the watcher after the
synchronous status/header assertion has already matched. So a third section
of `scripts/selftest.sh` runs that one scenario against a stub that genuinely
enforces (`403` + `x-fuse-wardryx: deny`), which is the only mode where the
watcher is ever consulted at all, and checks both directions: a matching
synthetic `verdryx` event already on disk is found (the scenario passes), and
its absence is reported as a `Finding` naming the exact `source`/`type` it
waited for, not a generic mismatch. Without this, `--watch-events` could
regress into a silent no-op and neither the silent nor the signalling section
would notice, since neither ever calls it.

Invariant 6 is now two tests, and the first is the interesting one. Rather than
grepping scenario files for hosts, it walks the scenario struct with reflection
and fails if any field name or yaml tag looks like it could carry a target.
That defends the property at the level it actually holds: the format cannot
express a target, so no scenario can carry one.

The way that property would be lost is a convenience, which is why it needs a
test rather than a note. Somebody adds `base_url:` so the examples are
self-contained, and mockryx quietly becomes a tool that carries its own targets
around. Verified by breaking: adding `BaseURL` to the format is caught and
named. The second test parses the shipped scenarios and looks for an outbound
endpoint in any VALUE, so comments discussing the gateway do not false-positive,
and it is there in case a field is ever added for a legitimate reason and then
misused.

## Standing rule

An approved architecture decision is **not finished** until it is two things: a
numbered invariant in this file, and a gate in a script if it can be checked
structurally. Until then it is a document, and documents do not stop code.

## Escalate, do not push through

Stop and tell the user, then wait, when a task hits any of these:

- Any change to an exit code, or to what counts as a finding.
- Any new scenario capability, because the defensive boundary is a product
  decision, not an implementation detail. Two exist, `@decided 2026-10-12`:
  structured tool history in a request's messages together with the
  `tool_check` step, and the `mcp` step with its `--mcp-broker` setting. Each
  came with its limits (the broker's address is never a scenario field; a drill
  ships only for a guardrail the current TokenFuse release has), and a third
  capability is a new decision, not an extension of these.
- Bumping the `agent-stack-go` tag, or adding anything to `go.mod`.
- Cutting a tag or release.

Routine work: tests, doc comments, report formatting, refactors that leave exit
codes and every exported signature identical.

## Conventions

- **No long dashes** anywhere: not in code comments, docs, commit messages, or
  PR bodies. Use a comma, a colon, parentheses, or a short hyphen.
- Nothing paid or metered gets enabled without telling the user first and
  getting agreement.
- Do not delete or revoke keys, tokens, or certificates on your own initiative.

## Coverage floor

Total test coverage measured in CI may not fall below the number in `.coverage-floor`, and that number may only rise: it was set to the first CI measurement minus one point, and is raised when coverage rises. The goal is 90% (the `# target:` line in that file); the floor is raised towards it, and the job summary prints the total, the slack above the floor and the gap to the target. *(gate: `scripts/coverage-floor.sh check` and `ratchet` in CI; teeth cases in `scripts/gates-have-teeth.sh`)*
