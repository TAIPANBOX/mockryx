#!/usr/bin/env bash
# Checks that the gates in `scripts/` still FAIL on the faults they exist to
# catch, still PASS on what they must not catch, and REFUSE to report success
# when they measured nothing at all.
#
# WHY
#
# Every gate here parses text, and a text parser does not break loudly: it
# stops matching and reports success. The mutants that proved each one existed
# as prose, in commit messages and in the `*(gate: ...)*` markers in CLAUDE.md,
# which is a record of what was true once. Nothing ran them again.
#
# A gate that has quietly stopped catching anything looks exactly like a gate
# with nothing to catch, and stays that way until the fault it guards ships.
#
# WHY THE THIRD PROPERTY IS SEPARATE FROM THE FIRST
#
# Three of these four gates already refuse when their subject is absent, and
# CLAUDE.md says so in its reproducible-build and README-numbers invariants.
# Those sentences were true and nothing re-established them. A check that cannot tell "did not fail" from
# "did not run" is the most expensive recurring mistake in this estate's
# tooling, and it lives in tooling rather than product code because tooling is
# where a silent pass looks like a result.
#
# HOW IT MUTATES WITHOUT LEAVING A MESS
#
# It edits tracked files in place, so it refuses to start unless the tree is
# clean, restores with `git checkout` after every case, restores again from a
# trap on any exit path including a kill, and asserts the tree is clean before
# reporting success.
#
#
# A GATE THAT IS ALREADY FAILING CANNOT BE JUDGED
#
# No case proves anything if the gate was already failing before the mutation.
# So every case runs the gate on the UNMUTATED tree first and reports
# UNJUDGEABLE. Found on 2026-08-09 in it-rat, where one gate was legitimately
# red and a case against it would have been indistinguishable from a working
# one.
#
# It covered only the fail-cases at first, which left the mirror of the same
# bug: on a red gate a pass-case reports OVEREAGER, "the gate failed on
# something it must not catch", and sends the reader to look at a harmless
# mutation. The verdict was being given without the predicate it depends on.
#
# A MUTATION THAT DID NOT APPLY PROVES NOTHING
#
# Every edit asserts it changed the file. A case whose edit applied nothing is
# a failure here, not a pass. That is not hypothetical: five such mutations
# were caught across idryx and tokenfuse on 2026-08-09, and three of the five
# had been verified BY HAND against the same gate minutes earlier. The hand
# version and the harness version differ only in how many layers of quoting sit
# between the text and python, which is exactly the difference nobody sees.

set -uo pipefail
cd "$(git rev-parse --show-toplevel)" || exit 1

if [ -n "$(git status --porcelain)" ]; then
	printf 'this script mutates tracked files, so it needs a clean tree.\n'
	printf 'commit or stash first; it restores with `git checkout` and cannot\n'
	printf 'tell your edits from its own.\n'
	exit 1
fi

# Untracked files too: a mutation may RENAME a tracked file, and `git checkout`
# restores the original while leaving the new name behind. And the INDEX, since
# a gate may read `git ls-files` rather than the disk, so a mutation has to move
# the file in both. Safe because this
# script refuses to start unless the tree is clean, so anything untracked
# during a run was created by the run. `-x` is deliberately absent: ignored
# build output is not ours to delete.
restore() {
	git reset -q --hard HEAD 2>/dev/null
	git clean -fdq 2>/dev/null
}
baseline_dir="$(mktemp -d)"

# One trap for both, because a second `trap ... EXIT` REPLACES the first
# rather than adding to it. Writing them separately disarmed `restore` on
# every interrupt path, which would leave a mutated tree behind on Ctrl-C.
cleanup() {
	restore
	rm -rf "$baseline_dir"
}
trap cleanup EXIT INT TERM


failures=0
cases=0

# run_case <name> <expect: fail|pass> <gate> <python edit> [required output]
#
# The needle separates "it failed" from "it failed for the reason this case is
# about". Without it, a case expecting failure is satisfied by any failure,
# including one this harness caused itself.
run_case() {
	local name="$1" expect="$2" gate="$3" edit="$4" needle="${5:-}"
	cases=$((cases + 1))

	# The baseline applies to EVERY case, not only the ones expecting a failure.
	# It was `fail`-only until 2026-08-09, which left the mirror of the bug it was
	# written for: on a gate that is already red, a `pass` case reports OVEREAGER,
	# "the gate failed on something it must not catch", and sends the reader to
	# look at a harmless mutation while the gate was failing without it. Neither
	# verdict means anything on a red gate, so neither is given.
	skip_baseline=0
	if [ "$expect" = fail_env ]; then
		# `fail` with the baseline skipped, for cases whose fault IS the command
		# rather than a mutation: red before and after is the point there.
		expect=fail
		skip_baseline=1
	fi

	if [ "$skip_baseline" = 0 ]; then
		local key base_out
		key="$baseline_dir/$(printf '%s' "$gate" | cksum | tr -d ' ')"
		if [ ! -f "$key" ]; then
			if eval "$gate" >/dev/null 2>&1; then printf 'green' >"$key"; else printf 'red' >"$key"; fi
		fi
		base_out="$(cat "$key")"
		if [ "$base_out" = red ]; then
			printf 'UNJUDGEABLE  %s\n             the gate is already failing on a clean tree, so neither a\n             failure nor a pass after the mutation would prove anything\n' "$name"
			failures=$((failures + 1))
			return
		fi
	fi

	if ! python3 -c "$edit"; then
		printf 'BROKEN  %s\n        its mutation did not apply, so this case proved nothing\n' "$name"
		failures=$((failures + 1))
		restore
		return
	fi

	local out rc
	out=$(eval "$gate" 2>&1)
	rc=$?
	restore

	# Exit code first, then wording. Checking the needle before the expectation
	# turns "it did not fail at all" into "it failed for the wrong reason",
	# which sends the reader to look at prose when the gate is toothless.
	if [ "$expect" = fail ] && [ "$rc" -ne 0 ] && [ -n "$needle" ] &&
		! grep -qF -- "$needle" <<<"$out"; then
		printf 'WRONG REASON  %s\n              it failed, but not saying: %s\n' "$name" "$needle"
		failures=$((failures + 1))
		return
	fi
	if [ "$expect" = fail ] && [ "$rc" -eq 0 ]; then
		printf 'TOOTHLESS  %s\n           the gate passed on a fault it exists to catch\n' "$name"
		failures=$((failures + 1))
	elif [ "$expect" = pass ] && [ "$rc" -ne 0 ]; then
		printf 'OVEREAGER  %s\n           the gate failed on something it must not catch\n' "$name"
		failures=$((failures + 1))
		printf '%s\n' "$out" | head -4 | sed 's/^/           /'
	else
		printf 'ok  %-58s (%s)\n' "$name" "$expect"
	fi
}

py() { printf 'def edit(p, a, b):\n    s = open(p).read()\n    assert a in s, "pattern not found in " + p\n    open(p, "w").write(s.replace(a, b, 1))\n%s\n' "$1"; }

echo "=== faults each gate must catch ==="

# invariant 3. yaml.v3 is already in the module graph as a direct requirement,
# so a mutation that ADDS one has to name something genuinely undeclared. jcs
# is present as indirect, which is exactly the case the allow-list is about:
# promoting it to direct is a real dependency decision this gate must catch.
run_case "deps-tight: an undeclared direct dependency" fail \
	'./scripts/deps-tight.sh' \
	"$(py 'V = [l.split()[2] for l in open("go.mod") if l.startswith("require github.com/gowebpki/jcs ") and l.rstrip().endswith("// indirect")][0]
edit("go.mod", "require github.com/gowebpki/jcs " + V + " // indirect", "require github.com/gowebpki/jcs " + V)')" \
	"undeclared direct dependency"

# The reverse, which is the half a one-directional check would miss: the
# allow-list describing a repository that no longer exists.
run_case "deps-tight: a declared dependency gone from go.mod" fail \
	'./scripts/deps-tight.sh' \
	"$(py 'edit("go.mod", "\tgopkg.in/yaml.v3 v3.0.1\n", "")')" \
	"is gone from go.mod"

run_case "readme-numbers: a stale test badge" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'import re
s = open("README.md").read()
m = re.search(r"badge/tests-(\d+)-", s)
assert m, "no test badge in README.md"
open("README.md","w").write(s.replace(m.group(0), "badge/tests-%d-" % (int(m.group(1))+7), 1))')" \
	"the badge says"

# The catalog table, both directions, because they fail for different reasons.
# A shipped scenario with no row is a drill an operator is never told about; a
# row with no file is a drill they go looking for and cannot find.
run_case "readme-numbers: a shipped scenario missing from the catalog" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'import re
s = open("README.md").read()
rows = [l for l in s.splitlines() if l.startswith("| `reaction-chain-reaches-heraldyx.yaml`")]
assert rows, "no catalog row for reaction-chain-reaches-heraldyx.yaml"
open("README.md","w").write(s.replace(rows[0] + "\n", "", 1))')" \
	"ships and is not in the README catalog table"

# VALIDATION.md's count went past twenty on 2026-11-12, into the hyphenated
# words. The count one below must not read as the right one, and neither must
# the word's own last half: "twenty-one" is not "one".
run_case "readme-numbers: VALIDATION.md's count one below what ships" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'import re
s = open("VALIDATION.md").read()
m = re.search(r"([A-Za-z-]+) scenarios ship now", s)
assert m and m.group(1).lower() == "twenty-one", "VALIDATION.md no longer says twenty-one scenarios ship now"
open("VALIDATION.md","w").write(s.replace(m.group(0), "Twenty scenarios ship now", 1))')" \
	"VALIDATION.md says"

run_case "readme-numbers: a catalog row for a scenario that does not ship" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'edit("README.md", "| `dlp-secret-leak.yaml` |", "| `dlp-secret-leek.yaml` |")')" \
	"and scenarios/ has no such file"

# The shape this actually arrives in: a commit adds a scenario file and never
# opens the README. Nothing else in the suite, the linters or CI reads that
# table, so without this the drill ships undocumented and CI stays green.
run_case "readme-numbers: a scenario ships and the count sentence does not move" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'import pathlib
p = pathlib.Path("scenarios/planted-by-the-teeth-harness.yaml")
assert not p.exists(), "the harness left a planted scenario behind"
p.write_text("name: planted\nsteps: []\n")')" \
	"example scenarios ship in"

# The broker drills have a table of their own (their rows carry `mcp/`), checked
# the same way, because a drill that lives outside scenarios/ and outside the
# catalog table above is read by no check at all unless something reads it.
run_case "readme-numbers: a broker drill missing from the broker table" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'import re
s = open("README.md").read()
rows = [l for l in s.splitlines() if l.startswith("| `mcp/mcp-pii-in-arguments.yaml`")]
assert rows, "no broker table row for mcp-pii-in-arguments.yaml"
open("README.md","w").write(s.replace(rows[0] + "\n", "", 1))')" \
	"ships and is not in the README broker table"

run_case "readme-numbers: a broker table row for a drill that does not ship" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'edit("README.md", "| `mcp/mcp-secret-in-arguments.yaml` |", "| `mcp/mcp-secret-in-argument.yaml` |")')" \
	"scenarios/mcp/ has no such file"

run_case "readme-numbers: a broker drill ships and the count sentence does not move" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'import pathlib
p = pathlib.Path("scenarios/mcp/planted-by-the-teeth-harness.yaml")
assert not p.exists(), "the harness left a planted scenario behind"
p.write_text("name: planted\nsteps: []\n")')" \
	"drills rehearse the MCP credential broker"

run_case "reproducible-build: the workflow loses a build flag" fail \
	'./scripts/reproducible-build.sh' \
	"$(py 'edit(".github/workflows/release.yml", "go build -trimpath", "go build")')" \
	"builds the release without"

run_case "reproducible-build: a version back in the asset name" fail \
	'./scripts/reproducible-build.sh' \
	"$(py 'edit(".github/workflows/release.yml", "out=\"mockryx_", "out=\"mockryx_${VERSION}_")')" \
	"carries the version"

# invariant 2, for the two step kinds added on 2026-10-12. Each plants a drill
# that cannot see its guardrail missing, which is the one thing selftest.sh
# exists to refuse: it must PASS against a stub that enforces nothing. They also
# prove the script's exit status, which until the same day was the status of its
# LAST check, so the first one could print FAIL and still exit 0.
run_case "selftest: a tool_check drill that cannot fail" fail \
	'./scripts/selftest.sh' \
	"$(py 'import pathlib
p = pathlib.Path("scenarios/planted-by-the-teeth-harness.yaml")
assert not p.exists(), "the harness left a planted scenario behind"
p.write_text("name: planted-tool-check\nrequires: taint\nsteps:\n  - name: asks\n    tool_check:\n      tool: http_post\n    expect:\n      decision: allow\n")')" \
	"PASSED against a gateway with no guardrails"

run_case "selftest: an mcp drill that cannot fail" fail \
	'./scripts/selftest.sh' \
	"$(py 'import pathlib
p = pathlib.Path("scenarios/mcp/planted-by-the-teeth-harness.yaml")
assert not p.exists(), "the harness left a planted scenario behind"
p.write_text("name: planted-mcp\nrequires: mcp-dlp\nsteps:\n  - name: asks\n    mcp:\n      method: tools/list\n    expect:\n      result: true\n")')" \
	"must read as not configured"

# invariant 18, the tool hold. A drill identity moved outside grant-drills is the
# fault a stranger's box would show as a guardrail gap, and a hold drill that
# loses its second step can no longer tell a floor with grants from one without.
run_case "selftest: a scan drill speaks outside grant-drills" fail \
	'./scripts/selftest.sh' \
	"$(py 'edit("scenarios/mcp/mcp-pii-in-arguments.yaml", "agent_id: agent://mockryx.local/rehearsal/support-bot", "agent_id: agent://elsewhere.invalid/rehearsal/support-bot")')" \
	"so a drill identity is being held"

run_case "selftest: the hold drill loses the step that tells the two apart" fail \
	'./scripts/selftest.sh' \
	"$(py 'import re
p = "scenarios/mcp/mcp-ungranted-tool-held.yaml"
s = open(p).read()
t = s[:s.index("  - name: a-drill-identity-under-grant-drills-goes-through")]
assert t != s
open(p, "w").write(t)')" \
	"a floor that lost its grants must show up as a Finding"

run_case "selftest: the hold drill is taken away" fail \
	'./scripts/selftest.sh' \
	"$(py 'import os
os.remove("scenarios/mcp/mcp-ungranted-tool-held.yaml")')" \
	"so the hold was not rehearsed at all"

# invariant 2 for the game-day drills added on 2026-11-04: plants a drill that
# expects the 200 a gateway whose provider never failed already returns.
run_case "selftest: a game-day drill that cannot fail" fail \
	'./scripts/selftest.sh' \
	"$(py 'import pathlib
p = pathlib.Path("scenarios/game-day/planted-by-the-teeth-harness.yaml")
assert not p.exists(), "the harness left a planted scenario behind"
p.write_text("name: planted-game-day\nsteps:\n  - name: asks\n    request:\n      model: claude-haiku\n      messages:\n        - role: user\n          content: hello\n    expect:\n      status: 200\n")')" \
	"game-day drill must fail here"

echo
echo "=== and what they must NOT catch ==="

run_case "deps-tight: an indirect dependency added" pass \
	'./scripts/deps-tight.sh' \
	"$(py 'V = [l.split()[2] for l in open("go.mod") if l.startswith("require github.com/gowebpki/jcs ") and l.rstrip().endswith("// indirect")][0]
edit("go.mod", "require github.com/gowebpki/jcs " + V + " // indirect", "require github.com/gowebpki/jcs " + V + " // indirect\n\nrequire golang.org/x/sys v0.20.0 // indirect")')"

run_case "readme-numbers: a badge-shaped number elsewhere in the README" pass \
	'./scripts/readme-numbers.sh' \
	"$(py 'edit("README.md", "## ", "Once badge/tests-11- was the figure, long ago.\n\n## ")')"

# The catalog check anchors its rows at the start of a line, so prose that
# happens to quote a row does not become one. Without the anchor this sentence
# would invent a scenario that does not ship and fail the gate on nothing.
run_case "readme-numbers: a catalog-row-shaped line inside a sentence" pass \
	'./scripts/readme-numbers.sh' \
	"$(py 'edit("README.md", "## Install / build", "Once we wrote | `ghost-drill.yaml` | nothing | none | none | in a note.\n\n## Install / build")')"

# The same anchor on the broker table: a sentence that quotes a row is not one.
run_case "readme-numbers: a broker-row-shaped line inside a sentence" pass \
	'./scripts/readme-numbers.sh' \
	"$(py 'edit("README.md", "## Install / build", "Once we wrote | `mcp/ghost-drill.yaml` | nothing | none | none | in a note.\n\n## Install / build")')"

# Order is not a claim: the table says which drills exist, never in what
# sequence. A gate that failed on a reordering would be teaching people to
# leave the table alone, which is the opposite of what it is for.
run_case "readme-numbers: two catalog rows swapped" pass \
	'./scripts/readme-numbers.sh' \
	"$(py 'lines = open("README.md").read()
a = [l for l in lines.splitlines() if l.startswith("| `dlp-secret-leak.yaml`")]
b = [l for l in lines.splitlines() if l.startswith("| `approval-required.yaml`")]
assert a and b, "the two rows this case swaps are not both in the table"
s = lines.replace(a[0], "@@SWAP@@", 1).replace(b[0], a[0], 1).replace("@@SWAP@@", b[0], 1)
assert s != lines
open("README.md","w").write(s)')"

echo
echo "=== and the one this estate learned the hard way ==="
echo "    a gate whose subject is gone must SAY so, not report OK on nothing"

run_case "readme-numbers: no badge left to compare against" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'import re
s = open("README.md").read()
m = re.search(r"badge/tests-\d+-", s)
assert m, "no test badge in README.md"
open("README.md","w").write(s.replace(m.group(0), "badge/nothing-", 1))')" \
	"nothing to compare against"

run_case "readme-numbers: no catalog table left to compare against" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'import re
s = open("README.md").read()
new = re.sub(r"^\| `[a-z0-9-]+\.yaml` \|", "| a drill |", s, flags=re.M)
assert new != s, "there was no catalog table to take away"
open("README.md","w").write(new)')" \
	"no longer prints a scenario catalog table"

# The other half of the same subject. An empty scenarios/ satisfies every
# comparison the catalog check makes trivially, so without this branch the gate
# would report the README perfectly consistent with nothing at all.
run_case "readme-numbers: no scenarios left to compare the catalog against" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'import os, pathlib
stash = pathlib.Path("scenarios-stashed-by-the-teeth-harness")
assert not stash.exists(), "the harness left a stash behind"
stash.mkdir()
moved = 0
for p in sorted(pathlib.Path("scenarios").glob("*.yaml")):
    os.rename(p, stash / p.name)
    moved += 1
assert moved, "there were no scenarios to take away"')" \
	"holds no scenario files at all"

run_case "readme-numbers: no broker table left to compare against" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'import re
s = open("README.md").read()
new = re.sub(r"^\| `mcp/[a-z0-9-]+\.yaml` \|", "| a broker drill |", s, flags=re.M)
assert new != s, "there was no broker table to take away"
open("README.md","w").write(new)')" \
	"no longer prints a broker drill table"

run_case "readme-numbers: no broker drills left to compare the table against" fail \
	'./scripts/readme-numbers.sh' \
	"$(py 'import os, pathlib
stash = pathlib.Path("mcp-stashed-by-the-teeth-harness")
assert not stash.exists(), "the harness left a stash behind"
stash.mkdir()
moved = 0
for p in sorted(pathlib.Path("scenarios/mcp").glob("*.yaml")):
    os.rename(p, stash / p.name)
    moved += 1
assert moved, "there were no broker drills to take away"')" \
	"holds no broker drill files at all"

run_case "reproducible-build: no build command left to read" fail \
	'./scripts/reproducible-build.sh' \
	"$(py 'edit(".github/workflows/release.yml", "go build -trimpath", "go vet -trimpath")')" \
	"no 'go build' command found"

run_case "reproducible-build: no asset name left to read" fail \
	'./scripts/reproducible-build.sh' \
	"$(py 'edit(".github/workflows/release.yml", "out=\"mockryx_", "unused=\"mockryx_")')" \
	"A missing subject is not a pass"

# selftest.sh is the expensive one: it builds mockryx and brings up a stub
# gateway. It gets ONE case, the cheapest that still proves the property, and
# it is the property the script names itself: a run that could not build must
# say it measured nothing rather than report a clean scenario list.
run_case "selftest: a tree that does not build measured nothing" fail \
	'./scripts/selftest.sh' \
	"$(py 'edit("cmd/mockryx/main.go", "package main", "package main\n\nvar _ = undefinedOnPurpose")')" \
	"measured nothing"

# features-are-bound holds each feature scenario to a test that exists, both ways,
# and refuses to report success when it finds no scenario at all.
run_case "features-are-bound: a scenario with no test bound to it" fail \
	'./scripts/features-are-bound.sh' \
	'import re; p = "features/client-key.feature"; s = open(p).read(); t = "  @bound:TestMessagesStepSendsClientKeyAsXFuseKey\n"; assert t in s, "pattern not found"; open(p, "w").write(s.replace(t, "", 1))' \
	"has no @bound tag"
run_case "features-are-bound: a binding to a test that does not exist" fail \
	'./scripts/features-are-bound.sh' \
	'import re; p = "features/client-key.feature"; s = open(p).read(); t = "@bound:TestAgentIDWithoutOverrideKeepsTheScenarioAgentID"; assert t in s, "pattern not found"; open(p, "w").write(s.replace(t, t + "Renamed", 1))' \
	"points at nothing"
run_case "features-are-bound: a tag with no scenario below it" fail \
	'./scripts/features-are-bound.sh' \
	'p = "features/client-key.feature"; s = open(p).read(); t = "  @bound:TestFindingsNeverCarryTheClientKey\n"; assert t in s, "pattern not found"; open(p, "w").write(s.replace(t, t + t, 1))' \
	"no scenario below it"
run_case "features-are-bound: a second scenario bound to a real test in another package" pass \
	'./scripts/features-are-bound.sh' \
	'p = "features/client-key.feature"; s = open(p).read(); a = "    Then the run exits as a usage error, so the key never sits in the process arguments\n"; assert a in s, "pattern not found"; extra = "\n  @bound:TestWaitTimeBoundary\n  Scenario: a second statement of the time window\n    Given a line stamped inside the window\n    When the watcher waits\n    Then the line is accepted\n"; open(p, "w").write(s.replace(a, a + extra, 1))'
run_case "features-are-bound: no features left to read measured nothing" fail \
	'./scripts/features-are-bound.sh' \
	"import shutil; shutil.move('features', 'features-away')" \
	"measured nothing"

# Invariant 17. Under pipefail a pipe into grep -q fails when the writer is still writing, so a healthy tree
# goes red at random on a loaded machine. The first cases plant the construct; the middle ones are what
# must not be flagged; the last ones break the gate itself, because a reader that has stopped matching
# reports what a clean tree reports.

run_case "no-reader-leaves-a-pipe-early: a gate pipes its text into grep -q again" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/deps-tight.sh", "#!/usr/bin/env bash\n", "#!/usr/bin/env bash\nprintf \x27%s\\n\x27 \"$x\" | grep -q y\n")')" \
	'scripts/deps-tight.sh:'

run_case "no-reader-leaves-a-pipe-early: the pipe is carried over a line" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/deps-tight.sh", "#!/usr/bin/env bash\n", "#!/usr/bin/env bash\nprintf \x27%s\\n\x27 \"$x\" \\\n  | grep -q y\n")')" \
	'scripts/deps-tight.sh:'

run_case "no-reader-leaves-a-pipe-early: a workflow step reads through the pipe" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit(".github/workflows/ci.yml", "run: ./scripts/deps-tight.sh", "run: printf x | grep -q x")')" \
	'.github/workflows/ci.yml:'

run_case "no-reader-leaves-a-pipe-early: the words are only in a comment" pass \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/deps-tight.sh", "#!/usr/bin/env bash\n", "#!/usr/bin/env bash\n# printf x | grep -q x\n")')"

run_case "no-reader-leaves-a-pipe-early: the words are a command handed to another shell" pass \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/deps-tight.sh", "#!/usr/bin/env bash\n", "#!/usr/bin/env bash\nsh -c \"printf x | grep -q x\"\n")')"

run_case "no-reader-leaves-a-pipe-early: the words are in a here-document" pass \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/deps-tight.sh", "#!/usr/bin/env bash\n", "#!/usr/bin/env bash\ncat <<\x27EOF\x27\nprintf x | grep -q x\nEOF\n")')"

run_case "no-reader-leaves-a-pipe-early: grep -c reads to the end of a pipe" pass \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/deps-tight.sh", "#!/usr/bin/env bash\n", "#!/usr/bin/env bash\nprintf x | grep -c x >/dev/null\n")')"

run_case "no-reader-leaves-a-pipe-early: a here-string has no pipe to leave" pass \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/deps-tight.sh", "#!/usr/bin/env bash\n", "#!/usr/bin/env bash\ngrep -q x <<<x\n")')"

run_case "no-reader-leaves-a-pipe-early: a substitution in quotes reads through the pipe" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/deps-tight.sh", "#!/usr/bin/env bash\n", "#!/usr/bin/env bash\nx=\"$(printf y | grep -m1 y)\"\n")')" \
	'scripts/deps-tight.sh:2 pipes into `grep -m1`'

run_case "no-reader-leaves-a-pipe-early: a long option leaves as early as a short one" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/deps-tight.sh", "#!/usr/bin/env bash\n", "#!/usr/bin/env bash\nprintf y | grep --quiet y\n")')" \
	'scripts/deps-tight.sh:2 pipes into `grep --quiet`'

run_case "no-reader-leaves-a-pipe-early: a quote left open loses the reader its place" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 's = open("scripts/deps-tight.sh").read()
open("scripts/deps-tight.sh", "w").write(s + "echo \"open\n")')" \
	'lost its place'

run_case "no-reader-leaves-a-pipe-early: the reader stops knowing -q" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/no-reader-leaves-a-pipe-early.sh", "if ch in \"qmlL\":", "if ch in \"mlL\":")')" \
	'the reader missed'

run_case "no-reader-leaves-a-pipe-early: the reader stops reporting what it finds" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/no-reader-leaves-a-pipe-early.sh", "found.append((m.start(), flag))", "pass")')" \
	'the reader missed'

run_case "no-reader-leaves-a-pipe-early: the reader starts reading quoted text" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/no-reader-leaves-a-pipe-early.sh", "blank(i, end + 1)", "pass")')" \
	'the reader flagged'

run_case "no-reader-leaves-a-pipe-early: the control writes less than a pipe holds" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/no-reader-leaves-a-pipe-early.sh", "WRITER = \"seq 1 400000\"", "WRITER = \"seq 1 3\"")')" \
	'it must fail every time'

run_case "no-reader-leaves-a-pipe-early: no pipe is read" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/no-reader-leaves-a-pipe-early.sh", "pipes += len(PIPE.findall(masked))", "pipes += 0")')" \
	'measured NOTHING'

run_case "no-reader-leaves-a-pipe-early: no shell file is read" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/no-reader-leaves-a-pipe-early.sh", "if path.endswith(\".sh\") or path.startswith(\".githooks/\") or (first.startswith(\"#!\") and \"bash\" in first):", "if False:")')" \
	'measured NOTHING'

run_case "no-reader-leaves-a-pipe-early: no workflow step is read" fail \
	'./scripts/no-reader-leaves-a-pipe-early.sh' \
	"$(py 'edit("scripts/no-reader-leaves-a-pipe-early.sh", "elif path.startswith(\".github/workflows/\") and", "elif path.startswith(\".github/flows/\") and")')" \
	'measured NOTHING'

echo
if [ -n "$(git status --porcelain)" ]; then
	printf 'FAIL: this script left the tree dirty, so it cannot be trusted about anything above\n'
	git status --porcelain | head -5
	exit 1
fi

# --- ./scripts/coverage-floor.sh -------------------------------------------
# The coverage floor reads a report the toolchain wrote, so its cases plant
# reports in a scratch directory instead of mutating a tracked file: one per
# format the gate reads (go, rust, python, js), each below the floor (must
# fail), above it (must pass), and with nothing in it (must say MEASURED
# NOTHING). Then the ratchet: a floor that went down must fail, one that rose
# must pass, and no floor file at all is MEASURED NOTHING.
cov_dir="$(mktemp -d)"
cov_failures=0
cov_case() { # name, expect (fail|pass|nothing), command...
	local name="$1" expect="$2" out rc ok=0 said=0
	shift 2
	cases=$((cases + 1))
	if out="$("$@" 2>&1)"; then rc=0; else rc=$?; fi
	if grep -q 'MEASURED NOTHING' <<<"$out"; then said=1; fi
	case "$expect" in
	fail) if [ "$rc" -ne 0 ] && [ "$said" -eq 0 ]; then ok=1; fi ;;
	pass) if [ "$rc" -eq 0 ]; then ok=1; fi ;;
	nothing) if [ "$rc" -ne 0 ] && [ "$said" -eq 1 ]; then ok=1; fi ;;
	esac
	if [ "$ok" -eq 1 ]; then
		printf 'ok    coverage-floor: %s\n' "$name"
	else
		printf 'FAIL  coverage-floor: %s (expected %s, exit %s)\n' "$name" "$expect" "$rc"
		printf '%s\n' "$out" | sed 's/^/      /'
		cov_failures=$((cov_failures + 1))
	fi
}
printf '50\n' >"$cov_dir/floor"
printf 'a.go:1:\tF\t40.0%%\ntotal:\t(statements)\t40.0%%\n' >"$cov_dir/go-low"
printf 'a.go:1:\tF\t60.0%%\ntotal:\t(statements)\t60.0%%\n' >"$cov_dir/go-high"
printf 'total:\t(statements)\t0.0%%\n' >"$cov_dir/go-empty"
printf '{"data":[{"totals":{"lines":{"count":10,"covered":4,"percent":40.0}}}]}' >"$cov_dir/rust-low"
printf '{"data":[{"totals":{"lines":{"count":10,"covered":6,"percent":60.0}}}]}' >"$cov_dir/rust-high"
printf '{"data":[{"totals":{"lines":{"count":0,"covered":0,"percent":0}}}]}' >"$cov_dir/rust-empty"
printf '{"totals":{"num_statements":10,"percent_covered":40.0}}' >"$cov_dir/py-low"
printf '{"totals":{"num_statements":10,"percent_covered":60.0}}' >"$cov_dir/py-high"
printf '{"totals":{"num_statements":0,"percent_covered":100.0}}' >"$cov_dir/py-empty"
printf '{"total":{"lines":{"total":10,"covered":4,"pct":40}}}' >"$cov_dir/js-low"
printf '{"total":{"lines":{"total":10,"covered":6,"pct":60}}}' >"$cov_dir/js-high"
printf '{"total":{"lines":{"total":0,"covered":0,"pct":100}}}' >"$cov_dir/js-empty"
for f in go rust py js; do
	cov_case "$f below the floor" fail ./scripts/coverage-floor.sh check "$cov_dir/$f-low" "$cov_dir/floor"
	cov_case "$f above the floor" pass ./scripts/coverage-floor.sh check "$cov_dir/$f-high" "$cov_dir/floor"
	cov_case "$f counting nothing" nothing ./scripts/coverage-floor.sh check "$cov_dir/$f-empty" "$cov_dir/floor"
done
cov_case "no report at all" nothing ./scripts/coverage-floor.sh check "$cov_dir/absent" "$cov_dir/floor"
printf 'not a report\n' >"$cov_dir/garbage"
cov_case "a file that is not a report" nothing ./scripts/coverage-floor.sh check "$cov_dir/garbage" "$cov_dir/floor"
cov_case "no floor recorded" nothing ./scripts/coverage-floor.sh check "$cov_dir/go-high" "$cov_dir/absent"
printf '49.5\n' >"$cov_dir/lower"
printf '# comment\n51\n' >"$cov_dir/higher"
cov_case "ratchet: floor went down" fail ./scripts/coverage-floor.sh ratchet "$cov_dir/floor" "$cov_dir/lower"
cov_case "ratchet: floor rose" pass ./scripts/coverage-floor.sh ratchet "$cov_dir/floor" "$cov_dir/higher"
cov_case "ratchet: no floor file" nothing ./scripts/coverage-floor.sh ratchet "$cov_dir/floor" "$cov_dir/absent"
# The floor this repository actually records must be one the gate can read.
cov_case "the recorded floor parses" pass ./scripts/coverage-floor.sh ratchet "$cov_dir/absent" "${COVERAGE_FLOOR_FILE:-.coverage-floor}"
rm -rf "$cov_dir"
if [ "$cov_failures" -gt 0 ]; then
	if [ -n "${failures+x}" ]; then
		failures=$((failures + cov_failures))
	else
		echo "TOOTHLESS: coverage-floor, $cov_failures case(s) above" >&2
		exit 1
	fi
fi
# ---------------------------------------------------------------------------

if [ "$failures" -gt 0 ]; then
	printf '%d of %d cases failed.\n' "$failures" "$cases"
	printf 'A gate that has quietly stopped catching anything looks exactly like a gate\n'
	printf 'with nothing to catch, and stays that way until the fault it guards ships.\n'
	exit 1
fi

printf 'OK: %d cases. Every gate fails on its own fault, passes on a non-fault,\n' "$cases"
printf '    and refuses to report success when it measured nothing.\n'
